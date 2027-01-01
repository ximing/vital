import { randomUUID } from 'node:crypto';
import { deviceCalendarWindow } from '@vital/dto';
import { eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { buildFastify } from '../src/app.js';
import { db } from '../src/db/index.js';
import { notificationOutbox, tasks } from '../src/db/schema.js';
import { resetDb } from './helpers/db.js';
import { injectJson } from './helpers/http.js';
import { registerUser } from './helpers/session.js';

const NOW = new Date('2026-10-13T04:00:00.000Z');
const SPAN = deviceCalendarWindow('Asia/Shanghai', NOW);
const START = '2026-10-13T01:30:00.000Z';
const MOVED = '2026-10-13T06:00:00.000Z';

let app: FastifyInstance;

beforeAll(async () => {
  app = await buildFastify();
});

beforeEach(resetDb);

afterAll(async () => {
  await app.close();
});

function event(overrides: Record<string, unknown> = {}) {
  return {
    key: 'mac:week-sync',
    title: '周会',
    start: START,
    end: null,
    allDay: false,
    ...overrides,
  };
}

async function sync(
  token: string,
  source: 'mac' | 'mac-native' | 'ios' | 'android' | 'harmony',
  items: ReturnType<typeof event>[],
  installationId?: string,
  span = SPAN,
) {
  return injectJson(app, {
    method: 'POST',
    url: '/api/v1/tasks/device-calendar',
    token,
    payload: { source, installationId, ...span, events: items },
  });
}

async function owned(userId: string) {
  return db.select().from(tasks).where(eq(tasks.userId, userId));
}

describe('device calendar tasks', () => {
  it('keeps one shared Mac event until its last native installation withdraws it', async () => {
    const user = await registerUser(app);
    const a = randomUUID();
    const b = randomUUID();
    const send = async (id: string, items: ReturnType<typeof event>[]) => {
      const response = await sync(user.token, 'mac-native', items, id);
      expect(response.statusCode).toBe(200);
      return response.json();
    };
    expect((await sync(user.token, 'mac-native', [])).statusCode).toBe(400);
    expect((await sync(user.token, 'mac', [event()])).json().created).toBe(1);
    const [legacy] = await owned(user.id);
    expect((await send(b, [])).removed).toBe(0);
    await Promise.all([send(a, [event()]), send(b, [event()])]);
    const [shared] = await owned(user.id);
    expect(shared?.calendarInstallationIds?.sort()).toEqual([a, b].sort());
    expect((await sync(user.token, 'mac', [])).json().removed).toBe(0);
    expect((await send(a, [])).removed).toBe(0);
    expect(await owned(user.id)).toMatchObject([
      { id: legacy?.id, deletedAt: null, calendarInstallationIds: [b] },
    ]);
    expect((await send(b, [])).removed).toBe(1);
    expect(await owned(user.id)).toMatchObject([
      { id: legacy?.id, deletedAt: expect.any(Date), calendarKey: null, calendarInstallationIds: null },
    ]);
    expect((await send(a, [event()])).created).toBe(1);
    expect((await send(b, [event({ key: 'mac:other', title: '私人' })])).removed).toBe(0);
    expect((await owned(user.id)).filter((row) => !row.deletedAt)).toHaveLength(2);
  });

  it('protects an unclaimed legacy mirror during a mixed-client upgrade', async () => {
    const user = await registerUser(app);
    const installation = randomUUID();
    await sync(user.token, 'mac', [event()]);
    await sync(user.token, 'mac-native', [], installation);
    expect(await owned(user.id)).toMatchObject([{ calendarInstallationIds: [], deletedAt: null }]);
    const other = event({ key: 'mac:private', title: '私人' });
    expect((await sync(user.token, 'mac', [other])).json().removed).toBe(0);
    expect((await sync(user.token, 'mac-native', [event()], installation)).json().created).toBe(0);
    const original = (await owned(user.id)).find((row) => row.calendarKey === event().key);
    expect(original?.calendarInstallationIds).toEqual([installation]);
    expect(original?.deletedAt).toBeNull();
  });

  it('serializes repeated HarmonyOS snapshots with one effective create, update and removal', async () => {
    const user = await registerUser(app);
    const installationId = randomUUID();
    const key = `harmony:${installationId}:meeting`;
    const item = event({ key });
    const repeat = async (
      items: ReturnType<typeof event>[],
      change: 'created' | 'updated' | 'removed',
    ) => {
      const send = () => sync(user.token, 'harmony', items, installationId);
      const results = await Promise.all([send(), send(), send()]);
      expect(results.map((res) => res.statusCode)).toEqual([200, 200, 200]);
      const unchanged = { created: 0, updated: 0, removed: 0 };
      const counts = results.map((res) => res.json());
      expect(counts.filter((count) => count[change] === 1)).toEqual([
        { ...unchanged, [change]: 1 },
      ]);
      expect(counts.filter((count) => count[change] === 0)).toEqual([unchanged, unchanged]);
    };

    await repeat([item], 'created');
    const [first] = await owned(user.id);
    if (!first) throw new Error('Expected a synced calendar task');
    expect(first.calendarKey).toBe(key);
    await repeat([{ ...item, start: MOVED }], 'updated');
    expect(await owned(user.id)).toMatchObject([
      { id: first.id, calendarKey: key, startAt: new Date(MOVED), deletedAt: null },
    ]);
    await repeat([], 'removed');
    expect(await owned(user.id)).toMatchObject([
      { id: first.id, calendarKey: null, deletedAt: expect.any(Date) },
    ]);
  });

  it('moves a synced event across windows and keeps only the new reminder active', async () => {
    const user = await registerUser(app);
    const installationId = randomUUID();
    const key = `harmony:${installationId}:rescheduled`;
    const first = new Date(Date.now() + 2 * 86_400_000);
    const later = new Date(first.getTime() + 10 * 86_400_000);
    const send = (at: Date, clear = false) =>
      sync(
        user.token,
        'harmony',
        clear ? [] : [event({ key, start: at.toISOString() })],
        installationId,
        deviceCalendarWindow('Asia/Shanghai', at),
      );
    expect((await send(first)).json().created).toBe(1);
    const [original] = await owned(user.id);
    if (!original) throw new Error('Expected the original event');
    const changes = await Promise.all([send(later), send(later)]);
    expect(changes.map((response) => response.json().updated).sort()).toEqual([0, 1]);
    expect(await owned(user.id)).toMatchObject([{ id: original.id, startAt: later }]);
    const receipts = () =>
      db
        .select({ date: notificationOutbox.occurrenceAt, status: notificationOutbox.status })
        .from(notificationOutbox)
        .where(eq(notificationOutbox.entityId, original.id))
        .orderBy(notificationOutbox.occurrenceAt);
    expect(await receipts()).toEqual([
      { date: first, status: 'cancelled' },
      { date: later, status: 'pending' },
    ]);
    expect((await send(later, true)).json().removed).toBe(1);
    expect((await receipts()).map((row) => row.status)).toEqual(['cancelled', 'cancelled']);
  });

  it('isolates simultaneous tablet and foldable calendars and prunes only the sending installation', async () => {
    const user = await registerUser(app);
    const tablet = randomUUID();
    const foldable = randomUUID();
    const a = event({ key: `harmony:${tablet}:1`, title: '平板会议' });
    const b = event({ key: `harmony:${foldable}:1`, title: '手机会议' });
    const responses = await Promise.all([
      sync(user.token, 'harmony', [a], tablet),
      sync(user.token, 'harmony', [b], foldable),
    ]);
    for (const res of responses) {
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual({ created: 1, updated: 0, removed: 0 });
    }
    const clear = await sync(user.token, 'harmony', [], tablet);
    expect(clear.json()).toEqual({ created: 0, updated: 0, removed: 1 });
    expect((await owned(user.id)).filter((row) => !row.deletedAt)).toMatchObject([
      { calendarKey: b.key, title: b.title },
    ]);
  });

  it('adds, updates, and removes a calendar task without touching notes or priority', async () => {
    const alice = await registerUser(app);
    const created = await sync(alice.token, 'mac', [event()]);
    expect(created.statusCode).toBe(200);
    expect(created.json()).toEqual({ created: 1, updated: 0, removed: 0 });

    const [row] = await owned(alice.id);
    expect(row?.title).toBe('周会');
    expect(row?.calendarKey).toBe('mac:week-sync');
    expect(row?.priority).toBe(3);
    expect(row?.status).toBe('todo');
    expect(row?.isAllDay).toBe(false);
    expect(row?.startAt?.toISOString()).toBe(START);
    expect(row?.dueAt?.toISOString()).toBe(START);
    if (!row) throw new Error('missing task');

    const patched = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/tasks/${row.id}`,
      token: alice.token,
      payload: { priority: 1, notes: '带上材料' },
    });
    expect(patched.statusCode).toBe(200);

    const updated = await sync(alice.token, 'mac', [event({ title: '改期', start: MOVED })]);
    expect(updated.statusCode).toBe(200);
    expect(updated.json()).toEqual({ created: 0, updated: 1, removed: 0 });
    const [saved] = await owned(alice.id);
    expect(saved?.id).toBe(row.id);
    expect(saved?.title).toBe('改期');
    expect(saved?.startAt?.toISOString()).toBe(MOVED);
    expect(saved?.dueAt?.toISOString()).toBe(MOVED);
    expect(saved?.priority).toBe(1);
    expect(saved?.notesMd).toBe('带上材料');
    expect(saved?.calendarKey).toBe('mac:week-sync');

    const removed = await sync(alice.token, 'mac', []);
    expect(removed.json()).toEqual({ created: 0, updated: 0, removed: 1 });
    const [gone] = await owned(alice.id);
    expect(gone?.deletedAt).toBeInstanceOf(Date);
    expect(gone?.calendarKey).toBeNull();

    const again = await sync(alice.token, 'mac', [event()]);
    expect(again.json()).toEqual({ created: 1, updated: 0, removed: 0 });
    const rows = await owned(alice.id);
    expect(rows.filter((item) => item.deletedAt === null)).toHaveLength(1);
  });

  it('keeps a dismissed calendar key so the same event is not added again', async () => {
    const alice = await registerUser(app);
    await sync(alice.token, 'mac', [event()]);
    const [row] = await owned(alice.id);
    if (!row) throw new Error('missing task');
    const deleted = await injectJson(app, {
      method: 'DELETE',
      url: `/api/v1/tasks/${row.id}`,
      token: alice.token,
    });
    expect(deleted.statusCode).toBe(204);

    const again = await sync(alice.token, 'mac', [event()]);
    expect(again.json()).toEqual({ created: 0, updated: 0, removed: 0 });
    const [kept] = await owned(alice.id);
    expect(kept?.id).toBe(row.id);
    expect(kept?.deletedAt).toBeInstanceOf(Date);
    expect(kept?.calendarKey).toBe('mac:week-sync');
  });

  it('leaves a completed task and another device alone when this calendar is empty', async () => {
    const alice = await registerUser(app);
    await sync(alice.token, 'mac', [event()]);
    const [row] = await owned(alice.id);
    if (!row) throw new Error('missing task');
    const done = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${row.id}/complete`,
      token: alice.token,
    });
    expect(done.statusCode).toBe(200);

    const cleared = await sync(alice.token, 'mac', []);
    expect(cleared.json()).toEqual({ created: 0, updated: 0, removed: 0 });
    const phone = await sync(alice.token, 'ios', []);
    expect(phone.json()).toEqual({ created: 0, updated: 0, removed: 0 });
    const [kept] = await owned(alice.id);
    expect(kept?.status).toBe('done');
    expect(kept?.deletedAt).toBeNull();
    expect(kept?.calendarKey).toBe('mac:week-sync');
  });

  it('rejects an event key from another source and ignores a start outside the window', async () => {
    const alice = await registerUser(app);
    const foreign = await sync(alice.token, 'mac', [event({ key: 'ios:other' })]);
    expect(foreign.statusCode).toBe(400);

    const outside = await sync(alice.token, 'mac', [event({ start: '2026-10-01T01:00:00.000Z' })]);
    expect(outside.statusCode).toBe(200);
    expect(outside.json()).toEqual({ created: 0, updated: 0, removed: 0 });
    expect(await owned(alice.id)).toHaveLength(0);
  });
});
