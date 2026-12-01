import { setImmediate as nextTurn } from "node:timers/promises";
import { expect, it } from "vitest";
import type { Env } from "./env";
import { handleScheduled } from "./router";

it("limits the expiry query and outstanding wipes without losing the next tick's rooms", async () => {
  const ids = Array.from({ length: 63 }, (_, i) => `fixture-${i}`);
  const remaining = [...ids];
  const seen: string[] = [];
  const limits: number[] = [];
  let active = 0, peak = 0;
  const env = {
    HYPERDRIVE: {},
    pgClientFactory: () => ({
      connect: async () => {}, end: async () => {},
      query: async (_sql: string, [, limit]: [number, number]) => {
        limits.push(limit);
        return { rows: remaining.splice(0, limit).map((id) => ({ id })) };
      }
    }),
    ROOM_ACTORS: {
      idFromName: (id: string) => id,
      get: () => ({ fetch: async (url: string) => {
        seen.push(new URL(url).searchParams.get("room")!);
        peak = Math.max(peak, ++active);
        await nextTurn();
        active--;
        return new Response(null, { status: 204 });
      } })
    }
  } as unknown as Env;

  await handleScheduled(env);
  expect(seen).toHaveLength(25);
  await handleScheduled(env);
  await handleScheduled(env);
  expect(limits).toEqual([25, 25, 25]);
  expect(peak).toBeLessThanOrEqual(5);
  expect(seen).toEqual(ids);
});
