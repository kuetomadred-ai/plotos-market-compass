import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const page = readFileSync("public/plotos/index.html", "utf8");
const config = readFileSync("public/plotos/engine-config.js", "utf8");
const source = page.match(/function selectDefaultAccount\(ids,current\)\{([^\n]+)\}/)?.[1];
if (!source) throw new Error("Default account selector missing");
const windowConfig: Record<string, unknown> = {};
new Function("window", config)(Object.assign(windowConfig, { location: { origin: "http://localhost:8080" } }));
const select = new Function("window", "ids", "current", source);

describe("private default account", () => {
  it("selects account 9477717 when it belongs to the signed-in user", () => {
    expect(select(windowConfig, ["50001", "9477717"], null)).toBe("9477717");
  });
  it("does not select another user's account", () => {
    expect(select(windowConfig, ["50001"], null)).toBe("50001");
    expect(select(windowConfig, [], null)).toBeNull();
  });
  it("preserves a deliberate switch during the session", () => {
    expect(select(windowConfig, ["50001", "9477717"], "50001")).toBe("50001");
  });
});