import { env, runInDurableObject } from "cloudflare:test";
import { expect, it, vi } from "vitest";
import { AUTH_USER_HEADER, type Env } from "../../src/env";
import { RoomActor } from "../../src/room-actor";
import type { LedgerBatch, MemberRow, RoomRow } from "../../src/room-core";
import { LedgerRoomStore } from "../../src/room-ledger";
import type { PgRoomStore } from "../../src/room-store-pg";

const room: RoomRow = {
  id: "fixture", orgId: "org", createdBy: "owner", kind: "persistent", name: "Room",
  projectRef: null, parentChat: null, idleTtlS: null, archivedAt: null, createdAt: 1, lastActivityAt: 1, lastSeq: 0
};
const owner: MemberRow = {
  member: "writer", deviceId: "sender", userId: "owner", role: "owner", memberKind: "graff",
  memberRef: null, joinedAt: 1, readSeq: 0
};
const guest: MemberRow = { ...owner, member: "reader", deviceId: "receiver", userId: "guest", role: "member" };
const stub = () => env.TEST_LOG.get(env.TEST_LOG.idFromName(crypto.randomUUID()));

it("orders an in-flight membership write before removal, including the next queued flush", async () => {
  await runInDurableObject(stub(), async (_instance, state) => {
    let enter!: () => void, resume!: () => void;
    const entered = new Promise<void>((resolve) => { enter = resolve; });
    const gate = new Promise<void>((resolve) => { resume = resolve; });
    const events: string[] = [];
    const pg = {
      createRoom: async () => {}, removePerson: async () => { events.push("removed"); },
      applyLedger: async (_id: string, batch: LedgerBatch) => {
        if (batch.members.some((m) => m.userId === guest.userId)) {
          enter(); await gate; events.push("member written");
        }
        return "ok";
      }
    } as unknown as PgRoomStore;
    const ledger = new LedgerRoomStore(state.storage, pg);
    await ledger.createRoom(room, owner);
    await ledger.upsertMember(room.id, guest);
    const flush = ledger.flush(room.id);
    await entered;
    const removal = ledger.removePerson(room.id, guest.userId);
    const next = ledger.flush(room.id);
    resume();
    await Promise.all([flush, removal, next]);
    expect(events).toEqual(["member written", "removed"]);
  });
});

it.each(["store", "transport", "503"])("delivers a pending wake on a cold alarm after a %s failure", async (failure) => {
  await runInDurableObject(stub(), async (_instance, state) => {
    const events: string[] = [];
    let lastSeq = 0;
    const apply = vi.fn(async (_id: string, batch: LedgerBatch) => {
      lastSeq = batch.lastSeq;
      events.push("committed");
      return "ok";
    });
    const deliver = vi.fn(async () => { events.push("accepted"); return new Response(null, { status: 204 }); });
    if (failure === "store") apply.mockRejectedValueOnce(Error("fixture store unavailable"));
    if (failure === "transport") deliver.mockRejectedValueOnce(Error("fixture transport unavailable"));
    if (failure === "503") deliver.mockResolvedValueOnce(new Response(null, { status: 503 }));
    const pg = {
      createRoom: async () => {}, session: (fn: () => Promise<unknown>) => fn(), applyLedger: apply,
      wakeCheckMany: async () => ["allowed"],
      loadAccess: async () => ({ room: { ...room, lastSeq }, access: [{ userId: owner.userId, acceptedAt: 1 }] })
    } as unknown as PgRoomStore;
    const device = { idFromName: (id: string) => id, get: () => ({ fetch: deliver }) };
    const work: Promise<unknown>[] = [];
    const ctx = { storage: state.storage, waitUntil: (p: Promise<unknown>) => work.push(p), getWebSockets: () => [] };
    const fresh = () => Object.assign(new RoomActor(ctx as unknown as DurableObjectState, { DEVICE_ROOMS: device } as unknown as Env), {
      // Real actor, post validation, SQLite and alarms; only the remote services are fixtures.
      storeInstance: new LedgerRoomStore(state.storage, pg)
    }) as unknown as RoomActor;

    await state.storage.put("room", room.id);
    const seed = new LedgerRoomStore(state.storage, pg);
    await seed.createRoom(room, owner);
    await seed.upsertMember(room.id, guest);
    const actor = fresh();
    try {
      const post = await actor.fetch(new Request("https://room/post?room=fixture", {
        method: "POST", headers: { [AUTH_USER_HEADER]: owner.userId },
        body: JSON.stringify({ member: owner.member, device: owner.deviceId, body: "@reader hello", clientId: "once" })
      }));
      expect(post.status).toBe(200);
      await Promise.all(work);
      expect(deliver).toHaveBeenCalledTimes(failure === "store" ? 0 : 1);
      expect(await state.storage.getAlarm()).not.toBeNull();
    } finally {
      // Eviction also discards the old instance's in-memory retry timer.
      const { flushTimer } = actor as unknown as { flushTimer: ReturnType<typeof setTimeout> | null };
      if (flushTimer !== null) clearTimeout(flushTimer);
    }
    await fresh().alarm();
    expect(events).toEqual(["committed", "accepted"]);
    const attempts = failure === "store" ? 1 : 2;
    expect(deliver).toHaveBeenCalledTimes(attempts);
    await fresh().alarm();
    expect(deliver).toHaveBeenCalledTimes(attempts);
  });
});

it("does not acknowledge a newer wake with an old receipt", async () => {
  await runInDurableObject(stub(), (_instance, state) => {
    const ledger = new LedgerRoomStore(state.storage, {} as PgRoomStore);
    const devices = new Map([[guest.deviceId, guest.userId]]);
    ledger.queueNudges(devices);
    const [old] = ledger.pendingNudges(1);
    ledger.queueNudges(devices);
    ledger.finishNudge(old.id, true);
    const fresh = new LedgerRoomStore(state.storage, {} as PgRoomStore);
    const [current] = fresh.pendingNudges(1);
    expect(current.deviceId).toBe(guest.deviceId);
    expect(current.id).not.toBe(old.id);
    fresh.finishNudge(current.id, true);
    expect(fresh.hasPendingNudges()).toBe(false);
  });
});
