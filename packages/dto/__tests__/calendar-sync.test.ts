import { describe, expect, it } from 'vitest';
import {
  calendarSyncPayloadReady,
  deviceCalendarSyncSchema,
  deviceCalendarWindow,
  planDeviceCalendarSync,
  type CalendarSyncTask,
  type DeviceCalendarSyncInput,
} from '../src/calendar-sync.js';

const NOW = new Date('2026-10-13T04:00:00.000Z');
const SPAN = deviceCalendarWindow('Asia/Shanghai', NOW);
const START = '2026-10-13T01:30:00.000Z';
const MOVED = '2026-10-13T06:00:00.000Z';

function input(events: DeviceCalendarSyncInput['events'], source: DeviceCalendarSyncInput['source'] = 'mac'): DeviceCalendarSyncInput {
  return { source, windowStart: SPAN.windowStart, windowEnd: SPAN.windowEnd, events };
}

function task(overrides: Partial<CalendarSyncTask> = {}): CalendarSyncTask {
  return {
    id: 'task-1',
    calendarKey: 'mac:week',
    title: '周会',
    startAt: START,
    dueAt: START,
    isAllDay: false,
    status: 'todo',
    deletedAt: null,
    ...overrides,
  };
}

describe('device calendar sync plan', () => {
  it('scopes native Mac removals and adopts exact legacy keys without duplicating shared events', () => {
    const a = '5a4e6203-67fb-49b1-a4e4-13e11d672634';
    const b = '1120e0c6-14d3-4283-acd1-3e1decd945e7';
    const event = { key: 'mac:week', title: '周会', start: START, allDay: false };
    const native = { ...input([event], 'mac-native'), installationId: a };
    expect(deviceCalendarSyncSchema.parse(native)).toEqual(native);
    expect(deviceCalendarSyncSchema.safeParse(input([], 'mac-native')).success).toBe(false);
    expect(deviceCalendarSyncSchema.safeParse({ ...native, events: [event, event] }).success).toBe(false);
    expect(calendarSyncPayloadReady([event], 'mac-native', true)).toBe(true);
    const snapshot = { ...native, events: [] };
    const owned = task({ calendarInstallationIds: [a] });
    const shared = task({ calendarInstallationIds: [a, b] });
    expect(planDeviceCalendarSync(native, [task()])).toEqual({
      create: [], update: [], remove: [], bindings: [{ id: owned.id, installationIds: [a] }],
    });
    expect(planDeviceCalendarSync(native, [task({ deletedAt: START })]).create).toEqual([]);
    expect(planDeviceCalendarSync({ ...native, installationId: b }, [owned])).toEqual({
      create: [], update: [], remove: [], bindings: [{ id: owned.id, installationIds: [a, b] }],
    });
    expect(planDeviceCalendarSync(snapshot, [shared])).toEqual({
      create: [], update: [], remove: [], bindings: [{ id: owned.id, installationIds: [b] }],
    });
    expect(planDeviceCalendarSync(snapshot, [owned]).remove).toEqual([owned.id]);
    expect(planDeviceCalendarSync(snapshot, [task()]).remove).toEqual([]);
    expect(planDeviceCalendarSync(input([]), [owned]).remove).toEqual([]);
    expect(planDeviceCalendarSync({ ...snapshot, installationId: b }, [owned]).remove).toEqual([]);
    const other = { ...event, key: 'mac:other' };
    const plan = planDeviceCalendarSync({ ...native, installationId: b, events: [other] }, [owned]);
    expect(plan.create).toEqual([other]);
    expect(plan.remove).toEqual([]);
  });

  it('protects unclaimed migrated keys from an older Mac sending only unrelated events', () => {
    const a = '5a4e6203-67fb-49b1-a4e4-13e11d672634';
    const snapshot = { ...input([], 'mac-native'), installationId: a };
    expect(planDeviceCalendarSync(snapshot, [task()]).bindings).toEqual([
      { id: 'task-1', installationIds: [] },
    ]);
    const protectedRow = task({ calendarInstallationIds: [] });
    const legacy = input([{ key: 'mac:home', title: '周末', start: START, allDay: false }]);
    expect(planDeviceCalendarSync(legacy, [protectedRow]).remove).toEqual([]);
    expect(planDeviceCalendarSync(snapshot, [protectedRow]).bindings).toBeUndefined();
    expect(planDeviceCalendarSync(input([]), [task()]).remove).toEqual(['task-1']);
  });

  it('isolates HarmonyOS snapshots by installation and leaves Android tasks alone', () => {
    const installationId = '5a4e6203-67fb-49b1-a4e4-13e11d672634';
    const key = `harmony:${installationId}:work:12`;
    const event = { key, title: '周会', start: START, allDay: false };
    const snapshot = { ...input([event], 'harmony'), installationId };
    expect(deviceCalendarSyncSchema.parse(snapshot)).toEqual(snapshot);
    expect(deviceCalendarSyncSchema.safeParse(input([event], 'android')).success).toBe(false);
    expect(deviceCalendarSyncSchema.safeParse(input([], 'harmony')).success).toBe(false);
    expect(planDeviceCalendarSync(input([], 'harmony'), [
      task({ calendarKey: 'harmony:undefined:work:12' }),
    ])).toEqual({ create: [], update: [], remove: [] });
    const existing = [
      task({ id: 'android', calendarKey: 'android:work:12' }),
      task({ id: 'tablet', calendarKey: key }),
      task({ id: 'phone', calendarKey: 'harmony:1120e0c6-14d3-4283-acd1-3e1decd945e7:work:12' }),
    ];
    expect(planDeviceCalendarSync({ ...snapshot, events: [] }, existing).remove).toEqual(['tablet']);
    expect(planDeviceCalendarSync(snapshot, existing.slice(0, 1)).create).toEqual([]);
  });

  it('claims Harmony instances crossing midnight without widening deletion', () => {
    const installationId = '5a4e6203-67fb-49b1-a4e4-13e11d672634';
    const key = 'harmony:' + installationId + ':work:12';
    const start = '2026-10-12T23:30:00+08:00';
    const end = '2026-10-13T01:00:00+08:00';
    const event = { key, title: '周会', start, end, allDay: false };
    const snapshot = { ...input([event], 'harmony'), installationId };
    const original = task({ calendarKey: key });
    const moved = task({ calendarKey: key, startAt: start, dueAt: start, calendarEndAt: end });
    expect(planDeviceCalendarSync(snapshot, [original])).toEqual({
      create: [], update: [{ id: original.id, event }], remove: [],
    });
    expect(planDeviceCalendarSync(snapshot, [])).toEqual({ create: [event], update: [], remove: [] });
    expect(planDeviceCalendarSync(snapshot, [moved])).toEqual({ create: [], update: [], remove: [] });
    expect(planDeviceCalendarSync({ ...snapshot, events: [] }, [moved]).remove).toEqual([]);
    for (const outside of [{ ...event, end: SPAN.windowStart }, { ...event, start: SPAN.windowEnd }]) {
      expect(planDeviceCalendarSync({ ...snapshot, events: [outside] }, [original])).toEqual({
        create: [], update: [], remove: [original.id],
      });
    }
  });

  it.each(['mac', 'ios', 'android'] as const)('keeps %s tasks moved across midnight', (source) => {
    const key = source + ':week';
    const event = { key, title: '周会', start: '2026-10-12T23:30:00+08:00', end: '2026-10-13T01:00:00+08:00', allDay: false };
    const original = task({ calendarKey: key });
    const payload = input([event], source);
    expect(planDeviceCalendarSync(payload, [original])).toEqual({
      create: [], update: [{ id: original.id, event }], remove: [],
    });
    expect(planDeviceCalendarSync(payload, []).create).toEqual([event]);
    expect(planDeviceCalendarSync(input([{ ...event, end: SPAN.windowStart }], source), []).create).toEqual([]);
    expect(planDeviceCalendarSync(input([], source), [task({calendarKey:key, startAt:event.start})]).remove).toEqual([]);
  });

  it('adds an event, then updates the same task when the clock or title changes', () => {
    const created = planDeviceCalendarSync(input([{ key: 'mac:week', title: '周会', start: START, allDay: false }]), []);
    expect(created.create.map((event) => event.key)).toEqual(['mac:week']);
    expect(created.update).toEqual([]);
    expect(created.remove).toEqual([]);

    const moved = planDeviceCalendarSync(
      input([{ key: 'mac:week', title: ' 改期 ', start: MOVED, allDay: false }]),
      [task()],
    );
    expect(moved.create).toEqual([]);
    expect(moved.remove).toEqual([]);
    expect(moved.update).toEqual([{ id: 'task-1', event: { key: 'mac:week', title: '改期', start: MOVED, allDay: false } }]);
  });

  it('removes an open task whose event left the window and leaves done, deleted, and other devices', () => {
    const plan = planDeviceCalendarSync(input([]), [
      task(),
      task({ id: 'done', status: 'done' }),
      task({ id: 'dismissed', deletedAt: '2026-10-01T00:00:00.000Z' }),
      task({ id: 'phone', calendarKey: 'ios:same-day' }),
      task({ id: 'later', startAt: '2026-10-21T01:00:00.000Z', dueAt: '2026-10-21T01:00:00.000Z' }),
    ]);
    expect(plan.create).toEqual([]);
    expect(plan.update).toEqual([]);
    expect(plan.remove).toEqual(['task-1']);
  });

  it('does not recreate a task the user already deleted', () => {
    const plan = planDeviceCalendarSync(input([{ key: 'mac:week', title: '周会', start: START, allDay: false }]), [
      task({ deletedAt: '2026-10-12T00:00:00.000Z' }),
    ]);
    expect(plan.create).toEqual([]);
    expect(plan.update).toEqual([]);
    expect(plan.remove).toEqual([]);
  });

  it('skips a second device when a live task already has the same title and start', () => {
    const plan = planDeviceCalendarSync(
      input([{ key: 'ios:icloud', title: '周会', start: START, allDay: false }], 'ios'),
      [task()],
    );
    expect(plan.create).toEqual([]);
    expect(plan.remove).toEqual([]);
  });

  it('ignores an event that starts outside the window', () => {
    const plan = planDeviceCalendarSync(
      input([{ key: 'mac:old', title: '上周', start: '2026-10-01T01:00:00.000Z', allDay: false }]),
      [],
    );
    expect(plan.create).toEqual([]);
  });

  it('accepts an offset instant and rejects a foreign key or a long window', () => {
    const parsed = deviceCalendarSyncSchema.safeParse({
      source: 'mac',
      windowStart: '2026-10-13T00:00:00+08:00',
      windowEnd: '2026-10-21T00:00:00+08:00',
      events: [{ key: 'mac:abc', title: '周会', start: '2026-10-13T09:30:00+08:00', allDay: false }],
    });
    expect(parsed.success).toBe(true);

    expect(
      deviceCalendarSyncSchema.safeParse({
        source: 'mac',
        windowStart: SPAN.windowStart,
        windowEnd: SPAN.windowEnd,
        events: [{ key: 'ios:abc', title: '周会', start: START, allDay: false }],
      }).success,
    ).toBe(false);

    expect(
      deviceCalendarSyncSchema.safeParse({
        source: 'mac',
        windowStart: '2026-10-01T00:00:00.000Z',
        windowEnd: '2026-10-20T00:00:00.000Z',
        events: [],
      }).success,
    ).toBe(false);
  });

  it('treats an empty read as a delete only when the host sends keys', () => {
    expect(calendarSyncPayloadReady([], 'mac', false)).toBe(false);
    expect(calendarSyncPayloadReady([], 'mac', true)).toBe(true);
    expect(calendarSyncPayloadReady([{ key: 'mac:week' }], 'mac', true)).toBe(true);
    expect(calendarSyncPayloadReady([{ key: undefined }], 'mac', true)).toBe(false);
  });

  it('covers local today through eight midnights, and a point event still lands on that day', () => {
    expect(SPAN).toEqual({
      windowStart: '2026-10-12T16:00:00.000Z',
      windowEnd: '2026-10-20T16:00:00.000Z',
    });
  });
});
