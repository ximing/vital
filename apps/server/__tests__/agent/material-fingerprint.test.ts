import { eq } from 'drizzle-orm';
import { afterEach, expect, it } from 'vitest';
import { claimFreshMaterial, materialFingerprint } from '../../src/agent/material-fingerprint.js';
import { todayLayoutMaterial } from '../../src/agent/today-layout.js';
import { getDb } from '../../src/db/index.js';
import { agentMaterialFingerprints } from '../../src/db/schema.js';
import type { TodayLayoutFacts } from '@vital/dto';

const userId = '11111111-1111-4111-8111-111111111111';

function facts(title: string): TodayLayoutFacts {
  return {
    timezone: 'Asia/Shanghai',
    localNow: '2026-12-26 21:00 星期五',
    openTasks: [{ title, due: null, overdue: false, priority: 1 }],
    upcoming: [],
    holidayName: '元旦',
    holidayDate: '2027-01-01',
    weather: '北京 晴 5°C',
    recommendations: [title],
    quiet: false,
    habits: [],
    memory: [],
  };
}

afterEach(async () => {
  await getDb().delete(agentMaterialFingerprints).where(eq(agentMaterialFingerprints.userId, userId));
});

it('ignores the clock when hashing a today layout', () => {
  const morning = materialFingerprint(todayLayoutMaterial(facts('写信'), [], ''));
  const evening = materialFingerprint(
    todayLayoutMaterial({ ...facts('写信'), localNow: '2026-12-26 23:40 星期五', quiet: true }, [], ''),
  );
  const edited = materialFingerprint(todayLayoutMaterial(facts('回信'), [], ''));
  expect(morning).toBe(evening);
  expect(edited).not.toBe(morning);
});

it('records a material fingerprint once, then again only after it changes', async () => {
  const now = new Date('2026-12-26T12:00:00Z');
  const first = materialFingerprint({ tasks: ['a'] });
  const second = materialFingerprint({ tasks: ['b'] });
  expect(await claimFreshMaterial(userId, 'rhythm', first, now)).toBe(true);
  expect(await claimFreshMaterial(userId, 'rhythm', first, new Date(now.getTime() + 60_000))).toBe(false);
  expect(await claimFreshMaterial(userId, 'rhythm', second, new Date(now.getTime() + 120_000))).toBe(true);
  expect(await claimFreshMaterial(userId, 'outcome.headline', first, now, 'outcome-1')).toBe(true);
  expect(await claimFreshMaterial(userId, 'outcome.headline', first, now, 'outcome-2')).toBe(true);
});
