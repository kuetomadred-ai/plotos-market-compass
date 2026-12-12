import { z } from "zod";

export const copierSourceAccount = "7388181";
export const copierTargetAccount = 49894403;
export const copierTargetNumber = 10147665;
export const copierSymbolId = 10015;

export const brokerAccountSchema = z.object({
  ctidTraderAccountId: z.coerce.number().int().positive(),
  isLive: z.boolean(),
  traderLogin: z.coerce.number().int().positive(),
});

export function validateDemoTarget(value: unknown) {
  const account = brokerAccountSchema.parse(value);
  if (
    account.isLive ||
    account.ctidTraderAccountId !== copierTargetAccount ||
    account.traderLogin !== copierTargetNumber
  ) {
    throw new Error("Unexpected target account");
  }
  return account;
}

export function reverseSide(side: "buy" | "sell"): "buy" | "sell" {
  return side === "buy" ? "sell" : "buy";
}

export function exactBrokerVolume(
  lots: number,
  specification: {
    lotSize: number;
    minVolume: number;
    maxVolume: number;
    stepVolume: number;
  },
) {
  const { lotSize, minVolume, maxVolume, stepVolume } = specification;
  if (
    ![lots, lotSize, minVolume, maxVolume, stepVolume].every(Number.isFinite) ||
    lots <= 0 ||
    lotSize <= 0 ||
    stepVolume <= 0 ||
    minVolume <= 0 ||
    maxVolume < minVolume
  ) {
    throw new Error("Invalid volume");
  }
  // Open API volumes and lotSize are both expressed in hundredths of a unit.
  const volume = lots * lotSize;
  if (
    !Number.isSafeInteger(volume) ||
    volume < minVolume ||
    volume > maxVolume ||
    volume % stepVolume !== 0
  ) {
    throw new Error("Exact source volume is not supported");
  }
  return volume;
}
