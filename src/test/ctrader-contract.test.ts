import { describe, expect, it } from "vitest";
import { exactBrokerVolume, reverseSide, validateDemoTarget } from "@/lib/ctrader-contract";

describe("Dow reverse-copy safety", () => {
  it("reverses a source buy to sell", () => {
    expect(reverseSide("buy")).toBe("sell");
  });
  it("reverses a source sell to buy", () => {
    expect(reverseSide("sell")).toBe("buy");
  });
  it("keeps 2 source lots as exactly 200 API volume for the verified lotSize 100", () => {
    expect(
      exactBrokerVolume(2, { lotSize: 100, minVolume: 10, maxVolume: 25000, stepVolume: 10 }),
    ).toBe(200);
  });
  it("rejects rounding away from the source volume", () => {
    expect(() =>
      exactBrokerVolume(0.15, { lotSize: 100, minVolume: 10, maxVolume: 25000, stepVolume: 10 }),
    ).toThrow();
  });
  it("accepts only the selected demo account 10147665", () => {
    expect(
      validateDemoTarget({ ctidTraderAccountId: 49894403, traderLogin: 10147665, isLive: false })
        .traderLogin,
    ).toBe(10147665);
  });
  it("rejects a live account even with matching account identifiers", () => {
    expect(() =>
      validateDemoTarget({ ctidTraderAccountId: 49894403, traderLogin: 10147665, isLive: true }),
    ).toThrow();
  });
  it("rejects another demo account", () => {
    expect(() =>
      validateDemoTarget({ ctidTraderAccountId: 49894404, traderLogin: 10147666, isLive: false }),
    ).toThrow();
  });
});
