import { and, eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { buildFastify } from '../src/app.js';
import { STATUTORY_KEYS } from '../src/days/catalog.js';
import { db } from '../src/db/index.js';
import { days, notificationOutbox } from '../src/db/schema.js';
import { resetDb } from './helpers/db.js';
import { injectJson } from './helpers/http.js';
import { registerUser } from './helpers/session.js';

let app: FastifyInstance;

beforeAll(async () => {
  app = await buildFastify();
});
beforeEach(resetDb);
afterAll(async () => {
  await app.close();
});

async function assertSingleSeed(userId: string, keys: readonly string[] = STATUTORY_KEYS) {
  const seeded = await db.select().from(days).where(eq(days.userId, userId));
  expect(seeded.map((item) => item.catalogKey).sort()).toEqual([...keys].sort());
  const reminders = await db
    .select({ dayId: notificationOutbox.entityId })
    .from(notificationOutbox)
    .where(
      and(eq(notificationOutbox.userId, userId), eq(notificationOutbox.eventType, 'day.remind')),
    );
  expect(reminders.map((item) => item.dayId).sort()).toEqual(seeded.map((item) => item.id).sort());
}

describe('concurrent day initialization', () => {
  it('serves both Today panes on first login and schedules each statutory reminder once', async () => {
    const user = await registerUser(app);
    const today = () => injectJson(app, { method: 'GET', url: '/api/v1/today', token: user.token });
    const panes = await Promise.all([today(), today()]);
    expect(panes.map((response) => response.statusCode)).toEqual([200, 200]);
    expect(panes[0]?.json().pulse.upcomingDay).toEqual(panes[1]?.json().pulse.upcomingDay);
    await assertSingleSeed(user.id);
  });

  it('also initializes once when days, catalog and Today open concurrently', async () => {
    const user = await registerUser(app);
    const paths = ['days', 'days/catalog', 'today', 'today'];
    const responses = await Promise.all(
      paths.map((path) =>
        injectJson(app, { method: 'GET', url: '/api/v1/' + path, token: user.token }),
      ),
    );
    expect(responses.map((response) => response.statusCode)).toEqual([200, 200, 200, 200]);
    await assertSingleSeed(user.id);
  });

  it('returns the same catalog day for overlapping add requests', async () => {
    const user = await registerUser(app);
    const add = (coverPreset: string, pinned: boolean) =>
      injectJson(app, {
        method: 'POST',
        url: '/api/v1/days',
        token: user.token,
        payload: { catalogKey: 'cn.qixi', reminderOffsets: [0], coverPreset, pinned },
      });
    const added = await Promise.all([add('tea', false), add('moon', true), add('silk', true)]);
    expect(added.map((response) => response.statusCode)).toEqual([201, 201, 201]);
    await assertSingleSeed(user.id, ['cn.qixi']);
    const [item] = await db.select().from(days).where(eq(days.userId, user.id));
    for (const response of added) {
      expect(response.json()).toMatchObject({
        id: item?.id,
        coverPreset: item?.coverPreset,
        pinned: item?.pinned,
      });
    }
  });
});
