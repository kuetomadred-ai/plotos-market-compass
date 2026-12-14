import { z } from "zod";
import {
  copierSymbolId,
  copierTargetAccount,
  copierTargetNumber,
  validateDemoTarget,
} from "./ctrader-contract";

type BrokerSocket = Pick<
  WebSocket,
  "addEventListener" | "removeEventListener" | "send" | "close"
> & { accept?: () => void };
type Credentials = { clientId: string; clientSecret: string; accessToken: string };
type Message = { payloadType: number; payload?: Record<string, unknown> };

export async function openBrokerSocket(): Promise<BrokerSocket> {
  // Workers use fetch upgrades for outbound sockets; the constructor is dev-only.
  const runtime = globalThis as typeof globalThis & { WebSocketPair?: unknown };
  if (runtime.WebSocketPair) {
    const response = await fetch("https://demo.ctraderapi.com:5036/", {
      headers: { Upgrade: "websocket" },
      signal: AbortSignal.timeout(8000),
    });
    const upgraded = response as Response & { webSocket?: BrokerSocket };
    if (response.status !== 101 || !upgraded.webSocket)
      throw new Error("Broker connection unavailable");
    upgraded.webSocket.accept?.();
    return upgraded.webSocket;
  }
  return new Promise((resolve, reject) => {
    const socket = new WebSocket("wss://demo.ctraderapi.com:5036/");
    const timeout = setTimeout(() => {
      socket.close();
      reject(new Error("Broker connection unavailable"));
    }, 8000);
    socket.addEventListener(
      "open",
      () => {
        clearTimeout(timeout);
        resolve(socket);
      },
      { once: true },
    );
    socket.addEventListener(
      "error",
      () => {
        clearTimeout(timeout);
        socket.close();
        reject(new Error("Broker connection unavailable"));
      },
      { once: true },
    );
  });
}

function exchange(socket: BrokerSocket, request: Message, expected: number): Promise<Message> {
  return new Promise((resolve, reject) => {
    const finish = () => {
      clearTimeout(timeout);
      socket.removeEventListener("message", onMessage);
      socket.removeEventListener("close", onClose);
      socket.removeEventListener("error", onClose);
    };
    const onClose = () => {
      finish();
      reject(new Error("Broker connection interrupted"));
    };
    const onMessage = (event: Event) => {
      try {
        const message = JSON.parse(String((event as MessageEvent).data)) as Message;
        if (message.payloadType === 51) {
          socket.send(JSON.stringify({ payloadType: 51 }));
          return;
        }
        if (message.payloadType === 2142) {
          finish();
          reject(new Error("Broker rejected authentication"));
          return;
        }
        if (message.payloadType === expected) {
          finish();
          resolve(message);
        }
      } catch {
        finish();
        reject(new Error("Invalid broker response"));
      }
    };
    const timeout = setTimeout(() => {
      finish();
      reject(new Error("Broker response timeout"));
    }, 8000);
    socket.addEventListener("message", onMessage);
    socket.addEventListener("close", onClose);
    socket.addEventListener("error", onClose);
    try {
      socket.send(JSON.stringify(request));
    } catch {
      finish();
      reject(new Error("Broker connection interrupted"));
    }
  });
}

const specificationSchema = z.object({
  symbolId: z.literal(copierSymbolId),
  lotSize: z.coerce.number().positive(),
  minVolume: z.coerce.number().positive(),
  maxVolume: z.coerce.number().positive(),
  stepVolume: z.coerce.number().positive(),
  commission: z.coerce.number().nonnegative(),
});

/** Read-only handshake: deliberately never sends place/modify/close order messages. */
export async function inspectCTraderConnection(
  credentials: Credentials,
  connect = openBrokerSocket,
) {
  const socket = await connect();
  try {
    await exchange(
      socket,
      {
        payloadType: 2100,
        payload: { clientId: credentials.clientId, clientSecret: credentials.clientSecret },
      },
      2101,
    );
    const list = await exchange(
      socket,
      { payloadType: 2149, payload: { accessToken: credentials.accessToken } },
      2150,
    );
    const accounts = z.array(z.unknown()).parse(list.payload?.["ctidTraderAccount"]);
    const target = accounts.find(
      (value) =>
        typeof value === "object" &&
        value !== null &&
        Number((value as Record<string, unknown>)["ctidTraderAccountId"]) === copierTargetAccount,
    );
    validateDemoTarget(target);
    await exchange(
      socket,
      {
        payloadType: 2102,
        payload: { ctidTraderAccountId: copierTargetAccount, accessToken: credentials.accessToken },
      },
      2103,
    );
    const result = await exchange(
      socket,
      {
        payloadType: 2116,
        payload: { ctidTraderAccountId: copierTargetAccount, symbolId: [copierSymbolId] },
      },
      2117,
    );
    const symbols = z.array(specificationSchema).parse(result.payload?.["symbol"]);
    const specification = symbols.find((symbol) => symbol.symbolId === copierSymbolId);
    if (!specification) throw new Error("Dow symbol unavailable");
    return {
      connected: true,
      copyingActive: false,
      sourceAccount: "7388181",
      targetAccount: copierTargetNumber,
      demo: true,
      symbol: "US30",
      specification,
      blockers: [
        "durable_event_delivery",
        "persistent_order_locks",
        "token_renewal",
        "live_session_verification",
      ],
    };
  } finally {
    socket.close();
  }
}
