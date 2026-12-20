import {
  DEFAULT_LLM_SETTINGS,
  DEFAULT_NOTIFICATION_PREFS,
  type List,
  type Tag,
  type Task,
  type UserProfile,
} from '@vital/dto';
import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { MemoryRouter, Route, Routes } from 'react-router';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { client } from '@/api/client';
import { t } from '@/copy';
import { setAuthForTest } from '@/services/auth.service';
import { TodayWorkspace } from '../../../src/features/today/TodayWorkspace';
import { SimilarOpenToast } from '../../../src/features/todos/SimilarOpenToast';
import { TodosWorkspace } from '../../../src/features/todos/TodosWorkspace';
import { zonedLocalMidnightIso } from '../../../src/features/todos/model';
import { resetTodosUi } from '../../../src/features/todos/todos-ui.service';
import { RabRoot } from '../../helpers/rab-root';

const TZ = 'Asia/Shanghai';

vi.mock('@/api/client', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/api/client')>();
  return {
    ...actual,
    client: {
      listLists: vi.fn(),
      listTasks: vi.fn(),
      listTags: vi.fn(),
      calendar: vi.fn(),
      createTask: vi.fn(),
      createTaskFromText: vi.fn(),
      patchTask: vi.fn(),
      completeTask: vi.fn(),
      uncompleteTask: vi.fn(),
      deleteTask: vi.fn(),
      restoreTask: vi.fn(),
      reorderTasks: vi.fn(),
      getTask: vi.fn(),
      createList: vi.fn(),
      patchList: vi.fn(),
      createTag: vi.fn(),
      listOutcomes: vi.fn(),
      getToday: vi.fn(),
      putTodayLayoutContext: vi.fn(() => Promise.resolve({ ok: true as const })),
      listHabits: vi.fn(),
      listAgentActions: vi.fn(),
      listAgentExecutions: vi.fn(),
      listContinuityInterventions: vi.fn(),
      markContinuityInterventionSeen: vi.fn(),
      listExplorationWindows: vi.fn(),
      listInbox: vi.fn(),
      createOutcome: vi.fn(),
      patchOutcome: vi.fn(),
      undoOutcome: vi.fn(),
      refreshOutcome: vi.fn(),
      updateOnboarding: vi.fn(),
    },
  };
});

const mockUser: UserProfile = {
  id: 'u1',
  email: 'a@b.c',
  displayName: '测试',
  timezone: TZ,
  locale: 'zh-CN',
  themePreference: 'system',
  weekStartsOn: 1,
  dailyModelCallLimit: 100,
  convertArchiveOnComplete: false,
  notifications: DEFAULT_NOTIFICATION_PREFS,
  onboarding: {},
  llm: DEFAULT_LLM_SETTINGS,
  createdAt: '2026-01-01T00:00:00.000Z',
  updatedAt: '2026-01-01T00:00:00.000Z',
};

const inbox: List = {
  id: 'inbox-1',
  kind: 'inbox',
  name: '收集箱',
  color: null,
  icon: null,
  iconAttachmentId: null,
  iconUrl: null,
  parentId: null,
  sortOrder: 0,
  pinned: false,
  isArchived: false,
  createdAt: '2026-01-01T00:00:00.000Z',
  updatedAt: '2026-01-01T00:00:00.000Z',
};

const smartToday: List = {
  ...inbox,
  id: 'smart:today',
  kind: 'smart',
  name: '今天',
  sortOrder: -5,
};

const project: List = {
  ...inbox,
  id: 'project-1',
  kind: 'user',
  name: '产品重构',
  sortOrder: 1,
};

const focusTag: Tag = {
  id: 'tag-1',
  name: '深度工作',
  color: null,
  createdAt: '2026-01-01T00:00:00.000Z',
};

function makeTask(over: Partial<Task> & Pick<Task, 'id' | 'title'>): Task {
  return {
    listId: 'inbox-1',
    parentId: null,
    outcomeId: null,
    estimateMinutes: null,
    deferCount: 0,
    delegable: false,
    habitId: null,
    habitSeq: null,
    notes: '',
    status: 'todo',
    priority: 3,
    pinned: false,
    dueAt: null,
    startAt: null,
    reminderMode: null,
    reminderOffsetMinutes: null,
    reminderAt: null,
    isAllDay: true,
    timezone: TZ,
    recurrence: null,
    recurrenceKind: null,
    recurrenceDtstart: null,
    completedAt: null,
    sortOrder: 1024,
    tagIds: [],
    deletedAt: null,
    createdAt: '2026-09-01T00:00:00.000Z',
    updatedAt: '2026-09-01T00:00:00.000Z',
    ...over,
  };
}

function renderAt(path: string) {
  const qc = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  });
  return render(
    <RabRoot>
      <QueryClientProvider client={qc}>
        <MemoryRouter initialEntries={[path]}>
          <Routes>
            <Route path="/today" element={<TodayWorkspace />} />
            <Route path="/todos/lists/:listId" element={<TodosWorkspace view="list" />} />
            <Route path="/todos/board" element={<TodosWorkspace view="board" />} />
            <Route path="/todos/calendar" element={<TodosWorkspace view="week" />} />
          </Routes>
          <SimilarOpenToast />
        </MemoryRouter>
      </QueryClientProvider>
    </RabRoot>,
  );
}

describe('todos workspace', () => {
  beforeEach(() => {
    resetTodosUi();
    setAuthForTest(mockUser);
    vi.useFakeTimers({ shouldAdvanceTime: true });
    vi.setSystemTime(new Date('2026-09-06T00:00:00.000Z'));
    vi.mocked(client.listLists).mockResolvedValue({ items: [smartToday, inbox] });
    vi.mocked(client.listTags).mockResolvedValue({ items: [] });
    vi.mocked(client.listOutcomes).mockResolvedValue([]);
    vi.mocked(client.getToday).mockResolvedValue({
      outcomes: [],
      tasks: [],
      pulse: { inboxPending: 0, reportStreak: 0, todayReportId: null, upcomingDay: null },
      now: {
        continuousMinutes: 120,
        quiet: false,
        recommendations: [],
        reason: '今天没有待办，留一点时间给自己。',
      },
      layout: null,
      generatedAt: '2026-09-06T00:00:00.000Z',
    });
    vi.mocked(client.listHabits).mockResolvedValue([]);
    vi.mocked(client.listAgentActions).mockResolvedValue([]);
    vi.mocked(client.listAgentExecutions).mockResolvedValue([]);
    vi.mocked(client.listContinuityInterventions).mockResolvedValue({ items: [] });
    vi.mocked(client.listExplorationWindows).mockResolvedValue({ items: [] });
    vi.mocked(client.listInbox).mockResolvedValue({ items: [], nextCursor: null });
    vi.mocked(client.listTasks).mockResolvedValue({ items: [], nextCursor: null });
    vi.mocked(client.getTask).mockImplementation(async (id) =>
      makeTask({ id, title: `task-${id}` }),
    );
    vi.mocked(client.calendar).mockResolvedValue({ instances: [] });
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.clearAllMocks();
    resetTodosUi();
  });

  it('keeps list as the third column with a reserved detail slot, not a centered pane', async () => {
    renderAt('/todos/lists/smart:today');
    const main = await screen.findByRole('main');
    expect(main).toHaveAttribute('data-region', 'focus-canvas');
    expect(main.className).not.toMatch(/mx-auto/);
    expect(document.querySelector('[data-region="detail-slot"]')).not.toBeNull();
    expect(screen.queryByLabelText(t.todos.pickTask)).not.toBeInTheDocument();
    const quickAdd = screen.getByLabelText(t.todos.quickAddPlaceholder);
    expect(quickAdd.closest('.field-shell')).not.toBeNull();
  });

  it('shows spec empty copy on today', async () => {
    renderAt('/todos/lists/smart:today');
    expect(await screen.findByText(t.empty.today)).toBeInTheDocument();
    expect(screen.getByRole('button', { name: t.empty.actionNew })).toBeInTheDocument();
  });

  it('shows inbox / upcoming / done / user-list empty copy', async () => {
    const { unmount: u1 } = renderAt('/todos/lists/smart:inbox');
    expect(await screen.findByText(t.empty.inboxList)).toBeInTheDocument();
    u1();
    const { unmount: u2 } = renderAt('/todos/lists/smart:someday');
    expect(await screen.findByText(t.empty.upcoming)).toBeInTheDocument();
    u2();
    const { unmount: u3 } = renderAt('/todos/lists/smart:done');
    expect(await screen.findByText(t.empty.done)).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: t.empty.actionNew })).not.toBeInTheDocument();
    u3();
    const { unmount: u4 } = renderAt('/todos/lists/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee');
    expect(await screen.findByText(t.empty.userList)).toBeInTheDocument();
    u4();
  });

  it('groups overdue above today', async () => {
    vi.mocked(client.listTasks).mockResolvedValue({
      items: [
        makeTask({
          id: 'over',
          title: '昨天没做完',
          dueAt: zonedLocalMidnightIso('2026-09-05', TZ),
          sortOrder: 1,
        }),
        makeTask({
          id: 'now',
          title: '今天要做',
          dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
          sortOrder: 2,
        }),
      ],
      nextCursor: null,
    });
    renderAt('/todos/lists/smart:today');
    expect(await screen.findByText('昨天没做完')).toBeInTheDocument();
    expect(screen.getByRole('option', { name: '昨天没做完' })).toHaveAttribute(
      'data-density',
      'task-row',
    );
    expect(screen.getByText(t.todos.overdue)).toBeInTheDocument();
    const overdueHead = screen.getByText(t.todos.overdue);
    const todayHeads = screen.getAllByText(t.lists.today);
    expect(
      overdueHead.compareDocumentPosition(screen.getByText('昨天没做完')) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(todayHeads.length).toBeGreaterThan(0);
  });

  it('lists tasks completed today under 已完成', async () => {
    const open = makeTask({
      id: 'open-1',
      title: '还没做',
      dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
    });
    const doneToday = makeTask({
      id: 'done-1',
      title: '今天做完了',
      status: 'done',
      completedAt: '2026-09-06T01:00:00.000Z',
      dueAt: zonedLocalMidnightIso('2026-09-04', TZ),
    });
    const doneYesterday = makeTask({
      id: 'done-0',
      title: '昨天做完了',
      status: 'done',
      completedAt: '2026-09-05T10:00:00.000Z',
    });
    vi.mocked(client.listTasks).mockImplementation(async ({ listId }) => {
      if (listId === 'smart:done') return { items: [doneToday, doneYesterday], nextCursor: null };
      return { items: [open], nextCursor: null };
    });
    renderAt('/todos/lists/smart:today');
    expect(await screen.findByRole('option', { name: '今天做完了' })).toBeInTheDocument();
    expect(screen.queryByText('昨天做完了')).not.toBeInTheDocument();
    expect(screen.getByText(t.lists.done)).toBeInTheDocument();
    const doneHead = screen.getByText(t.lists.done);
    expect(
      screen.getByText('还没做').compareDocumentPosition(doneHead) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
  });

  it('uncompletes a task completed today from its checkbox', async () => {
    const open = makeTask({
      id: 'open-1',
      title: '还没做',
      dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
    });
    const doneToday = makeTask({
      id: 'done-1',
      title: '今天做完了',
      status: 'done',
      completedAt: '2026-09-06T01:00:00.000Z',
      completionId: 'comp-done-1',
      dueAt: zonedLocalMidnightIso('2026-09-04', TZ),
    });
    vi.mocked(client.listTasks).mockImplementation(async ({ listId }) => {
      if (listId === 'smart:done') return { items: [doneToday], nextCursor: null };
      return { items: [open], nextCursor: null };
    });
    vi.mocked(client.uncompleteTask).mockResolvedValue({
      ...doneToday,
      status: 'todo',
      completedAt: null,
      completionId: null,
    });
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/smart:today');
    const row = await screen.findByRole('option', { name: '今天做完了' });
    await user.click(within(row).getByRole('checkbox', { name: t.todos.uncomplete }));
    await waitFor(() => {
      expect(client.uncompleteTask).toHaveBeenCalledWith('done-1', { completionId: 'comp-done-1' });
    });
    expect(client.completeTask).not.toHaveBeenCalled();
  });

  it('shows a task context line with project, note, schedule, and tags', async () => {
    const task = makeTask({
      id: 'context-task',
      title: '整理复盘结论',
      listId: project.id,
      notes: '同步到下周行动计划',
      dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
      reminderMode: 'offset',
      reminderOffsetMinutes: 15,
      recurrenceKind: 'weekdays',
      tagIds: [focusTag.id],
    });
    vi.mocked(client.listLists).mockResolvedValue({ items: [smartToday, inbox, project] });
    vi.mocked(client.listTags).mockResolvedValue({ items: [focusTag] });
    vi.mocked(client.listTasks).mockResolvedValue({ items: [task], nextCursor: null });

    renderAt('/todos/lists/smart:today');

    const row = await screen.findByRole('option', { name: task.title });
    expect(within(row).getByText(project.name)).toBeInTheDocument();
    expect(within(row).getByText(task.notes)).toBeInTheDocument();
    expect(within(row).getByText(focusTag.name)).toBeInTheDocument();
    expect(within(row).getByText('今天')).toBeInTheDocument();
    expect(within(row).getByText(t.todos.reminder15m)).toBeInTheDocument();
    expect(within(row).getByText(t.todos.recurrenceWeekdays)).toBeInTheDocument();
    expect(within(row).getByRole('button', { name: t.todos.openDetail })).toBeInTheDocument();
  });

  it('j selects the overdue row when it is painted above today', async () => {
    vi.mocked(client.listTasks).mockResolvedValue({
      items: [
        makeTask({
          id: 'now',
          title: '今天要做',
          dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
          sortOrder: 1,
        }),
        makeTask({
          id: 'over',
          title: '昨天没做完',
          dueAt: zonedLocalMidnightIso('2026-09-05', TZ),
          sortOrder: 2,
        }),
      ],
      nextCursor: null,
    });
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/smart:today');
    expect(await screen.findByText('昨天没做完')).toBeInTheDocument();
    await user.keyboard('j');
    expect(screen.getByRole('option', { name: '昨天没做完' })).toHaveAttribute(
      'aria-selected',
      'true',
    );
    expect(screen.getByRole('option', { name: '今天要做' })).toHaveAttribute(
      'aria-selected',
      'false',
    );
    await user.keyboard('j');
    expect(screen.getByRole('option', { name: '今天要做' })).toHaveAttribute(
      'aria-selected',
      'true',
    );
  });

  it('rolls back only the failed row and leaves another task’s undo usable', async () => {
    const first = makeTask({ id: 'first', title: '第一件' });
    const second = makeTask({ id: 'second', title: '第二件' });
    vi.mocked(client.listTasks).mockResolvedValue({ items: [first, second], nextCursor: null });
    let rejectFirst!: (err: Error) => void;
    let finishSecond!: (value: Awaited<ReturnType<typeof client.completeTask>>) => void;
    vi.mocked(client.completeTask)
      .mockImplementationOnce(
        () =>
          new Promise((_, reject) => {
            rejectFirst = reject;
          }),
      )
      .mockImplementationOnce(
        () =>
          new Promise((resolve) => {
            finishSecond = resolve;
          }),
      );
    vi.mocked(client.uncompleteTask).mockResolvedValueOnce(second);
    renderAt('/todos/lists/inbox-1');
    for (const title of ['第一件', '第二件']) {
      const row = await screen.findByRole('option', { name: new RegExp(title) });
      fireEvent.click(within(row).getByRole('checkbox'));
      await waitFor(() => expect(row).not.toBeInTheDocument());
    }
    rejectFirst(new Error('未能完成任务'));
    expect(await screen.findByRole('alert')).toHaveTextContent('未能完成任务');
    expect(await screen.findByRole('option', { name: /第一件/ })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: /第二件/ })).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: t.todos.undo }));
    expect(await screen.findByRole('option', { name: /第二件/ })).toBeInTheDocument();
    expect(client.uncompleteTask).not.toHaveBeenCalled();
    finishSecond({ task: { ...second, status: 'done' }, undo: { completionId: 'second-id' } });
    await waitFor(() =>
      expect(client.uncompleteTask).toHaveBeenCalledWith('second', { completionId: 'second-id' }),
    );
  });

  it('removes the undo prompt and restores the checkbox if the write fails', async () => {
    const task = makeTask({ id: 'failed', title: '恢复任务' });
    vi.mocked(client.listTasks).mockResolvedValue({ items: [task], nextCursor: null });
    let reject!: (err: Error) => void;
    vi.mocked(client.completeTask).mockImplementationOnce(
      () =>
        new Promise((_, fail) => {
          reject = fail;
        }),
    );
    renderAt('/todos/lists/inbox-1');
    fireEvent.click(await screen.findByRole('checkbox', { name: t.todos.complete }));
    expect(await screen.findByRole('button', { name: t.todos.undo })).toBeInTheDocument();
    reject(new Error('保存失败'));
    expect(await screen.findByRole('alert')).toHaveTextContent('保存失败');
    expect(screen.queryByRole('button', { name: t.todos.undo })).toBeNull();
    expect(await screen.findByRole('checkbox', { name: t.todos.complete })).toBeInTheDocument();
  });

  it('completes optimistically and undoes from the 5s toast', async () => {
    const open = makeTask({
      id: 'task-1',
      title: '写纪要',
      dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
    });
    vi.mocked(client.listTasks).mockResolvedValue({ items: [open], nextCursor: null });
    vi.mocked(client.completeTask).mockResolvedValue({
      task: { ...open, status: 'done', completedAt: '2026-09-06T00:01:00.000Z' },
      undo: { completionId: 'comp-1' },
    });
    vi.mocked(client.uncompleteTask).mockResolvedValue(open);
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/smart:today');
    expect(await screen.findByText('写纪要')).toBeInTheDocument();
    await user.click(screen.getByRole('checkbox', { name: t.todos.complete }));
    expect(await screen.findByText(/已完成/)).toBeInTheDocument();
    expect(client.completeTask).toHaveBeenCalledWith('task-1');
    await user.click(screen.getByRole('button', { name: t.todos.undo }));
    await waitFor(() => {
      expect(client.uncompleteTask).toHaveBeenCalledWith('task-1', { completionId: 'comp-1' });
    });
  });

  it('handles n j k Enter e / t 1-4 when not in an input', async () => {
    const first = makeTask({
      id: 'a',
      title: '第一件',
      dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
      sortOrder: 1,
    });
    const second = makeTask({
      id: 'b',
      title: '第二件',
      dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
      sortOrder: 2,
    });
    vi.mocked(client.listTasks).mockResolvedValue({ items: [first, second], nextCursor: null });
    vi.mocked(client.completeTask).mockResolvedValue({
      task: { ...first, status: 'done', completedAt: '2026-09-06T00:01:00.000Z' },
      undo: { completionId: 'c1' },
    });
    vi.mocked(client.uncompleteTask).mockResolvedValue(first);
    vi.mocked(client.patchTask).mockResolvedValue({ ...second, priority: 0 });
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/smart:today');
    expect(await screen.findByText('第一件')).toBeInTheDocument();

    await user.keyboard('j');
    expect(screen.getByRole('option', { name: /第一件/ })).toHaveAttribute('aria-selected', 'true');
    await user.keyboard('j');
    expect(screen.getByRole('option', { name: /第二件/ })).toHaveAttribute('aria-selected', 'true');
    await user.keyboard('k');
    expect(screen.getByRole('option', { name: /第一件/ })).toHaveAttribute('aria-selected', 'true');

    await user.keyboard('{Enter}');
    expect(await screen.findByLabelText(t.todos.closeDetail)).toBeInTheDocument();

    await user.keyboard('1');
    await waitFor(() => {
      expect(client.patchTask).toHaveBeenCalledWith('a', { priority: 0 });
    });

    await user.keyboard('e');
    expect(await screen.findByText(/已完成/)).toBeInTheDocument();
    await user.keyboard('e');
    await waitFor(() => {
      expect(client.uncompleteTask).toHaveBeenCalled();
    });

    await user.keyboard('/');
    expect(document.activeElement).toHaveAttribute('id', 'todo-list-filter');
    (document.activeElement as HTMLElement).blur();

    await user.keyboard('n');
    expect(document.activeElement).toHaveAttribute('id', 'todo-quick-add');
    (document.activeElement as HTMLElement).blur();

    await user.keyboard('t');
    await waitFor(() => {
      expect(screen.getByRole('main')).toHaveAttribute('data-region', 'today-canvas');
    });
    expect(screen.getByRole('heading', { level: 1, name: t.lists.today })).toBeInTheDocument();
  });

  it('renders week chips for all-day and dots for timed instances', async () => {
    vi.mocked(client.calendar).mockResolvedValue({
      instances: [
        {
          taskId: 'all',
          listId: 'inbox-1',
          title: '全天会议',
          occurrenceAt: zonedLocalMidnightIso('2026-09-06', TZ),
          endsAt: null,
          habitId: null,
          calendarKey: null,
          isAllDay: true,
          status: 'todo',
          priority: 2,
          pinned: false,
        },
        {
          taskId: 'timed',
          listId: 'inbox-1',
          title: '下午电话',
          occurrenceAt: '2026-09-06T06:00:00.000Z',
          endsAt: null,
          habitId: null,
          calendarKey: null,
          isAllDay: false,
          status: 'todo',
          priority: 1,
          pinned: false,
        },
      ],
    });
    renderAt('/todos/calendar?list=smart:today');
    expect(await screen.findByText('全天会议')).toBeInTheDocument();
    expect(screen.getByText('下午电话')).toBeInTheDocument();
    const chip = screen.getByRole('button', { name: '全天会议' });
    expect(chip.className).toContain('rounded-lg');
    expect(chip).toHaveAttribute('data-priority', '2');
    const timed = screen.getByRole('button', { name: /下午电话/ });
    expect(timed).toHaveAttribute('data-priority', '1');
    expect(within(timed).getByText('14:00')).toBeInTheDocument();
  });

  it('board empty shows column composers instead of a dead empty state', async () => {
    renderAt('/todos/board?list=smart:today');
    expect(
      await screen.findByRole('heading', { name: new RegExp(t.todos.status.todo) }),
    ).toBeInTheDocument();
    expect(
      screen.getByRole('heading', { name: new RegExp(t.todos.status.doing) }),
    ).toBeInTheDocument();
    expect(screen.getAllByPlaceholderText(t.todos.composeWhat).length).toBeGreaterThan(0);
    expect(screen.queryByText(t.empty.board)).not.toBeInTheDocument();
  });

  it('opens a task context menu on right-click and applies quick actions', async () => {
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    const task = makeTask({ id: 't1', title: '写周报' });
    vi.mocked(client.listTasks).mockResolvedValue({ items: [task], nextCursor: null });
    vi.mocked(client.patchTask).mockResolvedValue(task);
    renderAt('/todos/lists/smart:inbox');
    const row = await screen.findByRole('option', { name: '写周报' });
    fireEvent.contextMenu(row);
    const menu = await screen.findByRole('menu', { name: '写周报' });
    expect(within(menu).getByText(t.todos.pin)).toBeInTheDocument();
    expect(within(menu).getByText(t.todos.scheduleTomorrow)).toBeInTheDocument();
    expect(within(menu).getByText(t.todos.deleteTask)).toBeInTheDocument();
    await user.click(within(menu).getByText(t.todos.pin));
    expect(client.patchTask).toHaveBeenCalledWith('t1', { pinned: true });
    fireEvent.contextMenu(row);
    await user.click(
      within(screen.getByRole('menu', { name: '写周报' })).getByText(t.todos.scheduleToday),
    );
    expect(client.patchTask).toHaveBeenCalledWith(
      't1',
      expect.objectContaining({ startAt: null, isAllDay: true, dueAt: expect.any(String) }),
    );
    expect(screen.queryByRole('menu', { name: '写周报' })).not.toBeInTheDocument();
  });

  it('shows another list name for an undated task inside the inbox smart list', async () => {
    vi.mocked(client.listLists).mockResolvedValue({ items: [smartToday, inbox, project] });
    vi.mocked(client.listTasks).mockResolvedValue({
      items: [
        makeTask({ id: 'home', title: '收集箱任务', listId: inbox.id, dueAt: null, startAt: null }),
        makeTask({ id: 'away', title: '项目里没日期', listId: project.id, dueAt: null, startAt: null }),
      ],
      nextCursor: null,
    });
    renderAt('/todos/lists/smart:inbox');
    const foreign = await screen.findByRole('option', { name: '项目里没日期' });
    expect(within(foreign).getByText(project.name)).toBeInTheDocument();
    const native = screen.getByRole('option', { name: '收集箱任务' });
    expect(within(native).queryByText(inbox.name)).not.toBeInTheDocument();
  });

  it('renders a pinned section above other tasks in any list', async () => {
    vi.mocked(client.listTasks).mockResolvedValue({
      items: [
        makeTask({ id: 'a', title: '普通任务', sortOrder: 1 }),
        makeTask({ id: 'b', title: '钉住的任务', pinned: true, sortOrder: 2 }),
      ],
      nextCursor: null,
    });
    renderAt('/todos/lists/smart:inbox');
    expect(await screen.findByText('钉住的任务')).toBeInTheDocument();
    expect(screen.getByText(t.todos.pinned)).toBeInTheDocument();
    expect(screen.getAllByRole('option').map((el) => el.getAttribute('aria-label'))).toEqual([
      '钉住的任务',
      '普通任务',
    ]);
  });

  it('uses the model to create a task and hides date/priority pickers', async () => {
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    setAuthForTest({
      ...mockUser,
      llm: {
        providers: [
          {
            id: 'p1',
            providerId: 'custom',
            label: 'GLM',
            baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
            models: ['glm-4-flash'],
            apiKeySet: true,
          },
        ],
        routing: { default: { providerId: 'p1', model: 'glm-4-flash' } },
      },
    });
    vi.mocked(client.createTaskFromText).mockResolvedValue(
      makeTask({
        id: 'n1',
        title: '和设计组开会',
        dueAt: '2026-09-09T07:00:00.000Z',
        isAllDay: false,
      }),
    );
    renderAt('/todos/lists/smart:today');
    expect(await screen.findByPlaceholderText(t.todos.composeIntent)).toBeInTheDocument();
    expect(screen.queryByLabelText(t.todos.addDate)).not.toBeInTheDocument();
    expect(screen.queryByLabelText(t.todos.priorityLabel)).not.toBeInTheDocument();
    await user.type(screen.getByLabelText(t.todos.quickAddPlaceholder), '明天下午3点和设计组开会');
    await user.keyboard('{Enter}');
    await waitFor(() =>
      expect(client.createTaskFromText).toHaveBeenCalledWith({
        text: '明天下午3点和设计组开会',
        listId: 'inbox-1',
        smartListId: 'smart:today',
        timezone: TZ,
      }),
    );
    expect(client.createTask).not.toHaveBeenCalled();
  });

  it('shows a dismissible similar-open hint after creating a task', async () => {
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    vi.mocked(client.createTask).mockResolvedValue(
      makeTask({
        id: 'n1',
        title: '提交季度报告',
        similarOpenTasks: [{ id: 'old-1', title: '已有季度报告' }],
      }),
    );
    renderAt('/todos/lists/smart:inbox');
    const input = await screen.findByLabelText(t.todos.quickAddPlaceholder);
    await user.type(input, '提交季度报告');
    await user.keyboard('{Enter}');
    await waitFor(() => expect(client.createTask).toHaveBeenCalled());
    expect(screen.getByRole('status', { name: t.todos.similarOpenPrefix })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: '已有季度报告' })).toHaveAttribute(
      'href',
      '/todos/lists/smart:inbox?task=old-1',
    );
    await user.click(screen.getByRole('button', { name: t.todos.similarOpenDismiss }));
    expect(
      screen.queryByRole('status', { name: t.todos.similarOpenPrefix }),
    ).not.toBeInTheDocument();
  });

  it('keeps the detail pane open when opening a subtask that is not in the current list', async () => {
    const parent = makeTask({
      id: 'parent-1',
      title: '写季度总结',
      listId: inbox.id,
      dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
    });
    const child = makeTask({
      id: 'child-1',
      title: '列大纲',
      listId: inbox.id,
      parentId: parent.id,
      dueAt: null,
    });
    vi.mocked(client.listTasks).mockImplementation(async ({ listId }) => ({
      items: listId === 'smart:today' ? [parent] : listId === inbox.id ? [parent, child] : [],
      nextCursor: null,
    }));
    vi.mocked(client.getTask).mockImplementation(async (id) => {
      if (id === child.id) return child;
      if (id === parent.id) return parent;
      throw new Error(`unknown task ${id}`);
    });
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/smart:today');
    const row = await screen.findByRole('option', { name: parent.title });
    await user.click(within(row).getByRole('button', { name: t.todos.openDetail }));
    expect(await screen.findByRole('complementary', { name: parent.title })).toBeInTheDocument();
    await user.click(await screen.findByRole('button', { name: child.title }));
    expect(await screen.findByRole('complementary', { name: child.title })).toBeInTheDocument();
    expect(screen.getByLabelText(t.todos.title)).toHaveValue(child.title);
    expect(screen.getByLabelText(t.todos.closeDetail)).toBeInTheDocument();
    await user.click(
      await screen.findByRole('button', { name: `${t.todos.backToParent} ${parent.title}` }),
    );
    expect(await screen.findByRole('complementary', { name: parent.title })).toBeInTheDocument();
    expect(screen.getByLabelText(t.todos.title)).toHaveValue(parent.title);
    expect(screen.getByLabelText(t.todos.addSubtask)).toBeInTheDocument();
  });

  it('keeps the parent detail open when a subtask is added with Enter', async () => {
    const parent = makeTask({
      id: 'parent-1',
      title: '写季度总结',
      listId: inbox.id,
      dueAt: zonedLocalMidnightIso('2026-09-06', TZ),
    });
    const child = makeTask({
      id: 'child-1',
      title: '列大纲',
      listId: inbox.id,
      parentId: parent.id,
      dueAt: null,
    });
    let created = false;
    vi.mocked(client.listTasks).mockImplementation(async ({ listId }) => ({
      items:
        listId === 'smart:today'
          ? [parent]
          : listId === inbox.id
            ? created
              ? [parent, child]
              : [parent]
            : [],
      nextCursor: null,
    }));
    vi.mocked(client.createTask).mockImplementation(async () => {
      created = true;
      return child;
    });
    vi.mocked(client.getTask).mockImplementation(async (id) => {
      if (id === child.id) return child;
      if (id === parent.id) return parent;
      throw new Error(`unknown task ${id}`);
    });
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/smart:today');
    const row = await screen.findByRole('option', { name: parent.title });
    await user.click(within(row).getByRole('button', { name: t.todos.openDetail }));
    expect(await screen.findByRole('complementary', { name: parent.title })).toBeInTheDocument();
    const add = screen.getByLabelText(t.todos.addSubtask);
    await user.type(add, '列大纲');
    await user.keyboard('{Enter}');
    await waitFor(() =>
      expect(client.createTask).toHaveBeenCalledWith({
        title: '列大纲',
        listId: inbox.id,
        parentId: parent.id,
      }),
    );
    expect(await screen.findByRole('button', { name: child.title })).toBeInTheDocument();
    expect(screen.getByRole('complementary', { name: parent.title })).toBeInTheDocument();
    expect(screen.getByLabelText(t.todos.title)).toHaveValue(parent.title);
    expect(screen.getByLabelText(t.todos.addSubtask)).toHaveValue('');
    expect(
      screen.queryByRole('button', { name: `${t.todos.backToParent} ${parent.title}` }),
    ).not.toBeInTheDocument();
  });

  it('does not show open/done tabs on smart lists', async () => {
    renderAt('/todos/lists/smart:today');
    expect(
      await screen.findByRole('heading', { level: 1, name: t.lists.today }),
    ).toBeInTheDocument();
    expect(screen.queryByRole('tablist', { name: t.todos.listScope })).not.toBeInTheDocument();
  });

  it('lets a user list switch to completed tasks grouped by child list', async () => {
    const wish = { ...project, id: 'wish-1', name: '心愿清单' };
    const travel = {
      ...project,
      id: 'wish-travel',
      name: '旅行',
      parentId: 'wish-1',
      sortOrder: 1,
    };
    vi.mocked(client.listLists).mockResolvedValue({ items: [smartToday, inbox, wish, travel] });
    vi.mocked(client.listTasks).mockResolvedValue({
      items: [
        makeTask({ id: 'open-1', title: '去冰岛', listId: 'wish-travel' }),
        makeTask({
          id: 'done-1',
          title: '去京都',
          listId: 'wish-travel',
          status: 'done',
          completedAt: '2026-09-01T00:00:00.000Z',
        }),
      ],
      nextCursor: null,
    });
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/wish-1');
    expect(await screen.findByText('去冰岛')).toBeInTheDocument();
    expect(screen.queryByText('去京都')).not.toBeInTheDocument();
    const tabs = screen.getByRole('tablist', { name: t.todos.listScope });
    expect(within(tabs).getByRole('tab', { name: t.todos.openGroup })).toHaveAttribute(
      'aria-selected',
      'true',
    );
    await user.click(within(tabs).getByRole('tab', { name: t.lists.done }));
    expect(await screen.findByText('去京都')).toBeInTheDocument();
    expect(screen.queryByText('去冰岛')).not.toBeInTheDocument();
    expect(screen.getByText('旅行')).toBeInTheDocument();
  });

  it('pins the current user list from the more menu', async () => {
    vi.mocked(client.listLists).mockResolvedValue({ items: [smartToday, inbox, project] });
    vi.mocked(client.patchList).mockResolvedValue({ ...project, pinned: true });
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/project-1');
    expect(await screen.findByRole('heading', { level: 1, name: '产品重构' })).toBeInTheDocument();
    await user.click(screen.getByRole('button', { name: t.todos.viewMenu }));
    await user.click(screen.getByRole('menuitem', { name: t.todos.pin }));
    expect(client.patchList).toHaveBeenCalledWith('project-1', { pinned: true });
  });

  it('defaults to operation time descending and switches order from the view menu', async () => {
    vi.mocked(client.listLists).mockResolvedValue({ items: [smartToday, inbox, project] });
    vi.mocked(client.listTasks).mockResolvedValue({
      items: [
        makeTask({
          id: 'old',
          title: '先建的',
          listId: project.id,
          sortOrder: 1,
          createdAt: '2026-01-01T00:00:00.000Z',
          updatedAt: '2026-09-02T00:00:00.000Z',
        }),
        makeTask({
          id: 'new',
          title: '后建的',
          listId: project.id,
          sortOrder: 2,
          createdAt: '2026-09-01T00:00:00.000Z',
          updatedAt: '2026-01-02T00:00:00.000Z',
        }),
      ],
      nextCursor: null,
    });
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    renderAt('/todos/lists/project-1');
    expect(await screen.findByRole('option', { name: '先建的' })).toBeInTheDocument();
    const follows = (before: HTMLElement, after: HTMLElement) =>
      Boolean(before.compareDocumentPosition(after) & Node.DOCUMENT_POSITION_FOLLOWING);
    expect(
      follows(screen.getByRole('option', { name: '先建的' }), screen.getByRole('option', { name: '后建的' })),
    ).toBe(true);
    await user.click(screen.getByRole('button', { name: t.todos.viewMenu }));
    expect(screen.getByRole('menuitem', { name: t.todos.sortDesc })).toHaveAttribute(
      'aria-checked',
      'true',
    );
    await user.click(screen.getByRole('menuitem', { name: new RegExp(t.todos.sortCreated) }));
    expect(
      follows(screen.getByRole('option', { name: '后建的' }), screen.getByRole('option', { name: '先建的' })),
    ).toBe(true);
    await user.click(screen.getByRole('menuitem', { name: t.todos.sortAsc }));
    expect(
      follows(screen.getByRole('option', { name: '先建的' }), screen.getByRole('option', { name: '后建的' })),
    ).toBe(true);
    expect(screen.getByRole('menuitem', { name: t.todos.sortAsc })).toHaveAttribute(
      'aria-checked',
      'true',
    );
  });

  it('virtualizes a long list so offscreen rows are not in the document', async () => {
    vi.mocked(client.listTasks).mockResolvedValue({
      items: Array.from({ length: 80 }, (_, i) =>
        makeTask({
          id: `t-${i}`,
          title: `任务 ${String(i).padStart(2, '0')}`,
          listId: 'inbox-1',
          sortOrder: i,
        }),
      ),
      nextCursor: null,
    });
    renderAt('/todos/lists/smart:inbox');
    expect(await screen.findByRole('option', { name: '任务 00' })).toBeInTheDocument();
    expect(screen.queryByRole('option', { name: '任务 79' })).not.toBeInTheDocument();
  });
});
