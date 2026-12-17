// @vitest-environment node
import { beforeEach, describe, expect, it, vi } from "vitest";

const mocks = vi.hoisted(() => ({
  getUser: vi.fn(),
  maybeSingle: vi.fn(),
  eq: vi.fn(),
  inspect: vi.fn(),
}));
vi.mock("@supabase/supabase-js", () => ({
  createClient: () => ({
    auth: { getUser: mocks.getUser },
    from: () => ({ select: () => ({ eq: mocks.eq }) }),
  }),
}));
vi.mock("@/lib/ctrader.server", () => ({ inspectCTraderConnection: mocks.inspect }));
vi.mock("@/integrations/supabase/client.server", () => ({
  supabaseAdmin: {
    from: (table: string) => {
      const chain = {
        select: () => chain,
        eq: () => chain,
        in: () => chain,
        maybeSingle: async () => ({ data: null, error: null }),
        single: async () => ({ data: { enabled: true, activated_at: null }, error: null }),
        then: (resolve: (value: unknown) => void) => resolve({ count: 0, error: null }),
      };
      return chain;
    },
  },
}));

describe("private copier endpoint", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });
  it("rejects signed-out requests before making any broker request", async () => {
    const { handleTerminalRequest } = await import("@/lib/terminal-engine.server");
    const response = await handleTerminalRequest(
      new Request("https://example.test/api/public/engine/v1/copier/status"),
      "v1/copier/status",
    );
    expect(response.status).toBe(401);
    expect(mocks.inspect).not.toHaveBeenCalled();
  });
  it("rejects a signed-in caller who does not own source account 7388181", async () => {
    vi.stubEnv("SUPABASE_URL", "https://example.test");
    vi.stubEnv("SUPABASE_PUBLISHABLE_KEY", "test-public-key");
    mocks.getUser.mockResolvedValue({ data: { user: { id: "other-user" } }, error: null });
    mocks.maybeSingle.mockResolvedValue({ data: null, error: null });
    mocks.eq.mockImplementation(() => ({ eq: mocks.eq, maybeSingle: mocks.maybeSingle }));
    try {
      const { handleTerminalRequest } = await import("@/lib/terminal-engine.server");
      const response = await handleTerminalRequest(
        new Request("https://example.test/api/public/engine/v1/copier/status", {
          headers: { Authorization: "Bearer test-session" },
        }),
        "v1/copier/status",
      );
      expect(response.status).toBe(404);
      expect(mocks.eq).toHaveBeenCalledWith("id", "7388181");
      expect(mocks.eq).toHaveBeenCalledWith("user_id", "other-user");
      expect(mocks.inspect).not.toHaveBeenCalled();
    } finally {
      vi.unstubAllEnvs();
    }
  });
  it("returns inactive copying to the verified source owner without exposing credentials", async () => {
    for (const [name, value] of Object.entries({
      SUPABASE_URL: "https://example.test",
      SUPABASE_PUBLISHABLE_KEY: "public",
      CTRADER_CLIENT_ID: "app",
      CTRADER_CLIENT_SECRET: "secret-fixture",
      CTRADER_ACCESS_TOKEN: "token-fixture",
    }))
      vi.stubEnv(name, value);
    mocks.getUser.mockResolvedValue({ data: { user: { id: "source-owner" } }, error: null });
    mocks.maybeSingle.mockResolvedValue({ data: { id: "7388181" }, error: null });
    mocks.eq.mockImplementation(() => ({ eq: mocks.eq, maybeSingle: mocks.maybeSingle }));
    mocks.inspect.mockResolvedValue({
      connected: true,
      copyingActive: false,
      targetAccount: 10147665,
    });
    try {
      const { handleTerminalRequest } = await import("@/lib/terminal-engine.server");
      const response = await handleTerminalRequest(
        new Request("https://example.test/api/public/engine/v1/copier/status", {
          headers: { Authorization: "Bearer test-session" },
        }),
        "v1/copier/status",
      );
      expect(response.status).toBe(200);
      expect(response.headers.get("cache-control")).toBe("no-store");
      const body = await response.text();
      expect(JSON.parse(body)).toMatchObject({
        connected: true,
        copyingActive: false,
        targetAccount: 10147665,
        dispatchEnabled: false,
        latencyGuaranteed: false,
      });
      expect(body).not.toContain("secret-fixture");
      expect(body).not.toContain("token-fixture");
    } finally {
      vi.unstubAllEnvs();
    }
  });
});
