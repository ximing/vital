import { afterEach, expect, it, vi } from 'vitest';
import { readPhoneCalendar } from '../../../src/features/today/phone-calendar';

const mock = vi.hoisted(() => ({
  platform: { OS: 'android' },
  events: vi.fn(),
}));
vi.mock('react-native', () => ({ Platform: mock.platform, Linking: {} }));
vi.mock('expo-calendar', () => ({
  isAvailableAsync: async () => true,
  getCalendarPermissionsAsync: async () => ({ status: 'granted' }),
  EntityTypes: { EVENT: 'event' },
  getCalendarsAsync: async () => [{ id: 'work' }],
  getEventsAsync: mock.events,
}));

afterEach(() => { vi.useRealTimers(); });
it.each(['android', 'ios'])('retains the %s overnight meeting but excludes a midnight end', async (os) => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date('2026-12-29T10:00:00+08:00'));
  mock.platform.OS = os;
  const meeting = { id: 'work', title: '会', startDate: '2026-12-28T23:30:00+08:00',
    endDate: '2026-12-29T01:00:00+08:00', allDay: false };
  mock.events.mockResolvedValue([meeting, { ...meeting, id: 'other', endDate: '2026-12-29T00:00:00+08:00' }]);
  const result = await readPhoneCalendar('Asia/Shanghai', false);
  expect(result.status).toBe('events');
  if (result.status === 'events') expect(result.syncEvents?.map((e) => e.key)).toEqual([os + ':work']);
});
