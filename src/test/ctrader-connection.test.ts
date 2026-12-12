// @vitest-environment node
import { describe, expect, it } from "vitest";
import { inspectCTraderConnection } from "@/lib/ctrader.server";

class ReadOnlyBroker extends EventTarget {
  sent: number[] = [];
  closed = false;
  fail = false;
  send(value: string) {
    const request = JSON.parse(value) as { payloadType: number };
    this.sent.push(request.payloadType);
    const replies: Record<number, unknown> = {
      2100: { payloadType: 2101 },
      2149: {
        payloadType: 2150,
        payload: {
          ctidTraderAccount: [
            { ctidTraderAccountId: 49894403, traderLogin: 10147665, isLive: false },
          ],
        },
      },
      2102: { payloadType: 2103 },
      2116: {
        payloadType: 2117,
        payload: {
          symbol: [
            {
              symbolId: 10015,
              lotSize: 100,
              minVolume: 10,
              maxVolume: 25000,
              stepVolume: 10,
              commission: 0,
            },
          ],
        },
      },
    };
    queueMicrotask(() =>
      this.dispatchEvent(
        new MessageEvent("message", {
          data: JSON.stringify(
            this.fail
              ? { payloadType: 2142, payload: { description: "sensitive provider response" } }
              : replies[request.payloadType],
          ),
        }),
      ),
    );
  }
  close() {
    this.closed = true;
  }
}

const credentials = {
  clientId: "test-app",
  clientSecret: "test-secret",
  accessToken: "test-token",
};

describe("read-only cTrader handshake", () => {
  it("authenticates demo 10147665 without enabling copying or sending order commands", async () => {
    const socket = new ReadOnlyBroker();
    const status = await inspectCTraderConnection(credentials, async () => socket);
    expect(status).toMatchObject({
      connected: true,
      copyingActive: false,
      sourceAccount: "7388181",
      targetAccount: 10147665,
      demo: true,
    });
    expect(socket.sent).toEqual([2100, 2149, 2102, 2116]);
    expect(socket.closed).toBe(true);
    expect(JSON.stringify(status)).not.toContain("test-secret");
    expect(JSON.stringify(status)).not.toContain("test-token");
  });
  it("stops at rejected application authentication without revealing the provider response", async () => {
    const socket = new ReadOnlyBroker();
    socket.fail = true;
    await expect(inspectCTraderConnection(credentials, async () => socket)).rejects.toThrow(
      "Broker rejected authentication",
    );
    expect(socket.sent).toEqual([2100]);
    expect(socket.closed).toBe(true);
  });
});
