import { z } from "zod";
import {
  copierSymbolId,
  copierTargetAccount,
  exactBrokerVolume,
  reverseSide,
  validateDemoTarget,
} from "./ctrader-contract";
import { openBrokerSocket } from "./ctrader.server";

type Socket = Awaited<ReturnType<typeof openBrokerSocket>>;
type Message = { payloadType: number; clientMsgId?: string; payload?: Record<string, unknown> };
export type CopierCredentials = { clientId: string; clientSecret: string; accessToken: string };
export const copierLabel = "PLUTUS-REV";

/** One authenticated broker session; requests are correlated by clientMsgId. */
export class CTraderSession {
  private counter = 0;
  private waiters = new Map<string, { resolve: (m: Message) => void; reject: (e: Error) => void; accept: number[] }>();
  private constructor(private socket: Socket) {
    socket.addEventListener("message", (event: Event) => {
      let message: Message;
      try { message = JSON.parse(String((event as MessageEvent).data)) as Message; } catch { return; }
      if (message.payloadType === 51) { socket.send(JSON.stringify({ payloadType: 51 })); return; }
      const waiter = message.clientMsgId ? this.waiters.get(message.clientMsgId) : undefined;
      if (!waiter || !message.clientMsgId) return;
      if (message.payloadType === 2142 || message.payloadType === 2132) {
        this.waiters.delete(message.clientMsgId);
        const p = message.payload ?? {};
        waiter.reject(new Error(String(p["errorCode"] ?? "BROKER_ERROR") + (p["description"] ? `: ${String(p["description"])}` : "")));
        return;
      }
      if (message.payloadType === 2126 && waiter.accept.includes(2126)) {
        const execution = Number(message.payload?.["executionType"]);
        if (execution === 2) return; // ORDER_ACCEPTED is not a fill.
        if (execution !== 3) {
          this.waiters.delete(message.clientMsgId);
          waiter.reject(new Error("Incomplete broker execution; reconcile before retry"));
          return;
        }
      }
      if (waiter.accept.includes(message.payloadType)) {
        this.waiters.delete(message.clientMsgId);
        waiter.resolve(message);
      }
    });
    const fail = () => { for (const w of this.waiters.values()) w.reject(new Error("Broker connection interrupted")); this.waiters.clear(); };
    socket.addEventListener("close", fail);
    socket.addEventListener("error", fail);
  }

  static async open(credentials: CopierCredentials, connect = openBrokerSocket) {
    const session = new CTraderSession(await connect());
    try {
      await session.request(2100, { clientId: credentials.clientId, clientSecret: credentials.clientSecret }, [2101]);
      const accounts = await session.request(2149, { accessToken: credentials.accessToken }, [2150]);
      const targets = z.array(z.unknown()).parse(accounts.payload?.["ctidTraderAccount"]);
      validateDemoTarget(targets.find((value) => typeof value === "object" && value !== null && Number((value as Record<string, unknown>)["ctidTraderAccountId"]) === copierTargetAccount));
      await session.request(2102, { ctidTraderAccountId: copierTargetAccount, accessToken: credentials.accessToken }, [2103]);
    } catch (error) { session.close(); throw error; }
    return session;
  }

  request(payloadType: number, payload: Record<string, unknown>, accept: number[], timeoutMs = 10000): Promise<Message> {
    const clientMsgId = `m${++this.counter}`;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => { this.waiters.delete(clientMsgId); reject(new Error("Broker response timeout")); }, timeoutMs);
      this.waiters.set(clientMsgId, {
        accept,
        resolve: (m) => { clearTimeout(timer); resolve(m); },
        reject: (e) => { clearTimeout(timer); reject(e); },
      });
      try { this.socket.send(JSON.stringify({ payloadType, clientMsgId, payload })); }
      catch { clearTimeout(timer); this.waiters.delete(clientMsgId); reject(new Error("Broker connection interrupted")); }
    });
  }

  async specification() {
    const res = await this.request(2116, { ctidTraderAccountId: copierTargetAccount, symbolId: [copierSymbolId] }, [2117]);
    const list = z.array(z.object({
      symbolId: z.coerce.number(), lotSize: z.coerce.number(), minVolume: z.coerce.number(),
      maxVolume: z.coerce.number(), stepVolume: z.coerce.number(),
    })).parse(res.payload?.["symbol"]);
    const spec = list.find((s) => s.symbolId === copierSymbolId);
    if (!spec) throw new Error("Dow symbol unavailable");
    return spec;
  }

  /** Open positions on the target carrying our label, keyed by source position id (comment). */
  async reconcile() {
    const res = await this.request(2124, { ctidTraderAccountId: copierTargetAccount }, [2125]);
    const positions = z.array(z.unknown()).parse(res.payload?.["position"] ?? []);
    const map = new Map<string, { positionId: number; volume: number }>();
    for (const raw of positions) {
      const p = raw as Record<string, unknown>;
      const td = (p["tradeData"] ?? {}) as Record<string, unknown>;
      if (td["label"] !== copierLabel || typeof td["comment"] !== "string") continue;
      if (Number(td["symbolId"]) !== copierSymbolId) throw new Error("Unexpected mapped symbol");
      if (map.has(td["comment"])) throw new Error("Duplicate target positions; manual reconciliation required");
      const positionId = Number(p["positionId"]), volume = Number(td["volume"]);
      if (!Number.isSafeInteger(positionId) || positionId <= 0 || !Number.isSafeInteger(volume) || volume <= 0) throw new Error("Invalid mapped position");
      map.set(td["comment"], { positionId, volume });
    }
    return map;
  }

  async openMarket(sourceId: string, sourceSide: "buy" | "sell", volume: number) {
    const side = reverseSide(sourceSide);
    const res = await this.request(2106, {
      ctidTraderAccountId: copierTargetAccount, symbolId: copierSymbolId, orderType: 1,
      tradeSide: side === "buy" ? 1 : 2, volume, label: copierLabel, comment: sourceId,
    }, [2126]);
    const position = (res.payload?.["position"] ?? {}) as Record<string, unknown>;
    const positionId = Number(position["positionId"]);
    if (!Number.isSafeInteger(positionId) || positionId <= 0) throw new Error("Broker did not report a position");
    const td = (position["tradeData"] ?? {}) as Record<string, unknown>;
    if (Number(td["volume"]) !== volume || Number(td["symbolId"]) !== copierSymbolId) throw new Error("Incomplete or unexpected fill; reconcile before retry");
    return positionId;
  }

  async closePosition(positionId: number, volume: number) {
    const res = await this.request(2111, { ctidTraderAccountId: copierTargetAccount, positionId, volume }, [2126]);
    const position = (res.payload?.["position"] ?? {}) as Record<string, unknown>;
    if (Number(position["positionId"]) !== positionId || Number(position["positionStatus"]) !== 2) throw new Error("Close not confirmed; reconcile before retry");
  }

  close() { try { this.socket.close(); } catch { /* already closed */ } }
}

export function credentialsFromEnv(): CopierCredentials | null {
  const clientId = process.env["CTRADER_CLIENT_ID"], clientSecret = process.env["CTRADER_CLIENT_SECRET"], accessToken = process.env["CTRADER_ACCESS_TOKEN"];
  return clientId && clientSecret && accessToken ? { clientId, clientSecret, accessToken } : null;
}

export { exactBrokerVolume };
