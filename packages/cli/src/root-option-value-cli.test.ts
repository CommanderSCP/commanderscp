import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * A subcommand option VALUE that begins with a root option (`-V`) is that value, not the root flag.
 *
 * Before `enablePositionalOptions()`, commander scanned every argument for root options, so
 * `scp login --password -Vx…` printed "0.0.0" and exited 0 without logging in. A base64url random
 * password starts with `-V` about once in 4096; this was the cli-runner.ts "credentials never
 * appeared" integration flake (#428).
 */

const loginCalls: Array<{ username: string; password: string }> = [];

vi.mock("@scp/sdk", () => {
  class ScpApiError extends Error {}
  class ScpClient {
    async login(username: string, password: string) {
      loginCalls.push({ username, password });
      return { token: "t", expiresAt: "2099-01-01T00:00:00.000Z" };
    }
  }
  return { ScpClient, ScpApiError };
});

let configDir: string;
const savedEnv = { ...process.env };

beforeEach(async () => {
  loginCalls.length = 0;
  configDir = await mkdtemp(path.join(tmpdir(), "scp-root-opt-"));
  process.env.SCP_CONFIG_DIR = configDir;
  process.env.SCP_API_URL = "http://127.0.0.1:9";
});

afterEach(async () => {
  process.env = { ...savedEnv };
  vi.restoreAllMocks();
  await rm(configDir, { recursive: true, force: true });
});

describe("root options are positional", () => {
  it.each(["-Vabc123", "-V", "--version"])(
    "`login --password %s` logs in with that password and never prints the version",
    async (password) => {
      const out = vi.spyOn(process.stdout, "write").mockImplementation(() => true);
      vi.spyOn(console, "log").mockImplementation(() => undefined);
      const { buildProgram } = await import("./cli.js");
      const program = buildProgram().exitOverride();
      await program.parseAsync(["login", "--username", "admin", "--password", password], {
        from: "user"
      });
      expect(loginCalls).toEqual([{ username: "admin", password }]);
      expect(out.mock.calls.map((c) => String(c[0])).join("")).not.toContain("0.0.0");
    }
  );

  it("`--version` before the subcommand still prints the version", async () => {
    const out = vi.spyOn(process.stdout, "write").mockImplementation(() => true);
    const { buildProgram } = await import("./cli.js");
    const program = buildProgram().exitOverride();
    await expect(program.parseAsync(["--version"], { from: "user" })).rejects.toMatchObject({
      code: "commander.version"
    });
    expect(out.mock.calls.map((c) => String(c[0])).join("")).toContain("0.0.0");
  });
});
