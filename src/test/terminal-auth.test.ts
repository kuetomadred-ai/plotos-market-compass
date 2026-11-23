import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";

const page = readFileSync("public/plotos/index.html", "utf8");
const source = page.match(/function cloudInit\(\)\{([\s\S]*?)\n\}\nfunction publicUser/)?.[1];
if (!source) throw new Error("Terminal authentication initializer missing");
const init = new Function("window", "DB", "CLOUD", "cloudLoadSdk", source);

describe("independent terminal authentication", () => {
  it("creates the terminal client from explicit configuration without touching parent authentication", async () => {
    const halt = new Error("session-check-marker");
    const getSession = vi.fn(() => { throw halt; });
    const client = { auth: { getSession } };
    const createClient = vi.fn(() => client);
    const windowStub = {
      supabase: { createClient },
      get parent() { throw new Error("Parent authentication must not be accessed"); },
    };
    const cloud: Record<string, unknown> = {};
    const settings = { sbUrl: "https://configured.example", sbKey: "public-test-key" };
    await expect(init(windowStub, { settings }, cloud, (cb: (ok: boolean) => void) => cb(true))).rejects.toThrow(halt);
    expect(createClient).toHaveBeenCalledWith(settings.sbUrl, settings.sbKey, {
      auth: { persistSession: true, autoRefreshToken: true },
    });
    expect(cloud['sb']).toBe(client);
    expect(getSession).toHaveBeenCalledOnce();
  });
});