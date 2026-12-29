import { llmReady, type Task, type TaskPriority } from '@vital/dto';
import { bindServices, useService } from '@rabjs/react';
import {
  ArrowUpDown,
  CalendarDays,
  Check,
  Columns3,
  Ellipsis,
  EyeOff,
  List,
  PanelRightClose,
  Pin,
  PinOff,
} from 'lucide-react';
import { useEffect, useMemo, useRef, useState, type FC, type ReactNode } from 'react';
import { NavLink, useParams, useSearchParams } from 'react-router';
import { t } from '@/copy';
import { Overlay } from '@/ui/overlay';
import { humanError } from '@/lib/errors';
import { AuthService } from '@/services/auth.service';
import { Banner } from '@/ui/banner';
import { Button } from '@/ui/button';
import { Icon } from '@/ui/icon';
import { BoardView } from './BoardView';
import { TaskSkeleton } from './EmptyTasks';
import { LIST_FILTER_ID, useTodosKeyboard } from './keyboard';
import { ListView } from './ListView';
import { useOutcomesQuery, usePendingDecomposeQuery } from '@/features/today';
import {
  applyOptimisticComplete,
  boardVisibleIds,
  completedOnLocalDay,
  filterTasks,
  formatHumanDay,
  inboxList,
  isSmartListId,
  listTitle,
  listVisibleIds,
  parseListScope,
  sortDirHint,
  TASK_SORT_KEYS,
  todayYmd,
  visibleListTasks,
  weekRangeIso,
  type ListScope,
  type TodoView,
} from './model';
import { QuickAdd } from './QuickAdd';
import { TaskContextMenu } from './TaskContextMenu';
import { FIELD_POPOVER_CLASS } from '@/ui/field';
import { usePopover } from '@/ui/use-popover';
import {
  useCalendarQuery,
  useDetailTask,
  useListsQuery,
  useTagsQuery,
  useTasksQuery,
  useTodoActions,
} from './queries';
import { TaskDetail } from './TaskDetail';
import { TodosPageService } from './todos-page.service';
import { UndoToast } from './UndoToast';
import { TodosUiService } from './todos-ui.service';
import { WeekView } from './WeekView';


function useOnline(): boolean {
  const [online, setOnline] = useState(() =>
    typeof navigator === 'undefined' ? true : navigator.onLine,
  );
  useEffect(() => {
    const on = () => setOnline(true);
    const off = () => setOnline(false);
    window.addEventListener('online', on);
    window.addEventListener('offline', off);
    return () => {
      window.removeEventListener('online', on);
      window.removeEventListener('offline', off);
    };
  }, []);
  return online;
}

function viewHref(view: TodoView, listId: string): string {
  if (view === 'list') return `/todos/lists/${listId}`;
  if (view === 'board') return `/todos/board?list=${encodeURIComponent(listId)}`;
  return `/todos/calendar?list=${encodeURIComponent(listId)}`;
}

function setListScope(
  setSearch: (next: URLSearchParams, opts?: { replace?: boolean }) => void,
  search: URLSearchParams,
  scope: ListScope,
): void {
  const next = new URLSearchParams(search);
  if (scope === 'done') next.set('filter', 'done');
  else next.delete('filter');
  setSearch(next, { replace: true });
}

const SORT_LABEL: Record<(typeof TASK_SORT_KEYS)[number], string> = {
  manual: t.todos.sortManual,
  created: t.todos.sortCreated,
  updated: t.todos.sortUpdated,
  due: t.todos.sortDue,
  title: t.todos.sortTitle,
};

const DETAIL_COL =
  'flex h-full min-h-0 w-[clamp(24rem,40%,40rem)] shrink-0 border-l border-border/60';

function TodosWorkspaceContent({ view }: { view: TodoView }) {
  const page = useService(TodosPageService);
  const todos = useService(TodosUiService);
  const auth = useService(AuthService);
  const params = useParams();
  const [search, setSearch] = useSearchParams();
  const listId = params.listId ?? search.get('list') ?? 'smart:today';
  const listScope = parseListScope(search.get('filter'));
  const showScopeTabs = view === 'list' && !isSmartListId(listId);
  const user = auth.user;
  const timeZone = page.timeZone;
  const weekStartsOn = page.weekStartsOn;
  const online = useOnline();

  const listsQuery = useListsQuery();
  const tasksQuery = useTasksQuery(listId);
  const showTodayDone = view === 'list' && listId === 'smart:today';
  const doneQuery = useTasksQuery('smart:done', showTodayDone, 'completedToday');
  const tagsQuery = useTagsQuery();
  const outcomesQuery = useOutcomesQuery();
  const actions = useTodoActions();

  const weekAnchor = page.weekAnchor;
  const composeDay = page.composeDay;
  const range = useMemo(
    () => weekRangeIso(weekAnchor, weekStartsOn, timeZone),
    [weekAnchor, weekStartsOn, timeZone],
  );
  const calendarQuery = useCalendarQuery(range.from, range.to, view === 'week');

  const selectedId = todos.selectedId;
  const detailOpen = todos.detailOpen;
  const listFilter = todos.listFilter;
  const filterFocusNonce = todos.filterFocusNonce;
  const completingIds = todos.completingIds;
  const boardMode = todos.boardMode;
  const hideCompleted = todos.hideCompleted;
  const taskSort = todos.taskSort;
  const viewMenuRef = useRef<HTMLDivElement>(null);
  const viewMenu = usePopover(viewMenuRef);
  const taskMenu = page.taskMenu;

  useEffect(() => {
    if (filterFocusNonce > 0) document.getElementById(LIST_FILTER_ID)?.focus();
  }, [filterFocusNonce]);

  const taskParam = search.get('task');
  useEffect(() => {
    if (taskParam) todos.openDetail(taskParam);
  }, [todos, taskParam]);

  const lists = listsQuery.data ?? [];
  const tags = tagsQuery.data ?? [];
  const currentList = lists.find((item) => item.id === listId);
  const canPinList = currentList?.kind === 'user';
  const inbox = inboxList(lists);
  const rawTasks = applyOptimisticComplete(tasksQuery.data ?? [], new Set(completingIds), null);
  const filtered = filterTasks(rawTasks, listFilter).filter(
    (task) =>
      isSmartListId(listId) ||
      task.listId === listId ||
      lists.some((list) => list.id === task.listId && list.parentId === listId),
  );
  const visible = visibleListTasks(filtered, listId, view, listScope, hideCompleted);
  const tasks = useMemo(() => {
    if (!showTodayDone) return visible;
    const seen = new Set(visible.map((task) => task.id));
    const doneToday = filterTasks(doneQuery.data ?? [], listFilter).filter(
      (task) => completedOnLocalDay(task, timeZone) && !seen.has(task.id),
    );
    return doneToday.length === 0 ? visible : [...visible, ...doneToday];
  }, [showTodayDone, visible, doneQuery.data, listFilter, timeZone]);
  const visibleIds =
    view === 'board'
      ? boardVisibleIds(tasks, boardMode, taskSort)
      : listVisibleIds(listId, tasks, timeZone, undefined, lists, taskSort);
  const selected =
    tasks.find((task) => task.id === selectedId) ??
    (tasksQuery.data ?? []).find((task) => task.id === selectedId);
  const detailTask = useDetailTask(detailOpen ? selectedId : null, [
    ...tasks,
    ...(tasksQuery.data ?? []),
  ]);

  const title = listTitle(
    listId,
    lists,
    listId === 'smart:today'
      ? t.lists.today
      : listId === 'smart:upcoming'
        ? t.lists.upcoming
        : listId === 'smart:inbox'
          ? t.lists.inbox
          : listId === 'smart:someday'
            ? t.lists.someday
            : listId === 'smart:done'
              ? t.lists.done
              : t.nav.todos,
  );

  useTodosKeyboard({
    visibleIds,
    selected,
    onComplete: (task) => void actions.complete(task),
    onUndo: () => void actions.undoComplete(),
    onPriority: (task, priority) => void actions.setPriority(task, priority),
    onPin: (task) => {
      actions.patch.mutate({ id: task.id, input: { pinned: !task.pinned } });
    },
  });

  const inboxId = inbox?.id;
  const defaultListId = listId.startsWith('smart:') ? (inboxId ?? '') : listId;
  const intent = llmReady(user?.llm, 'task.parse');

  const persistedTasksQuery = useTasksQuery(detailTask?.listId ?? '', Boolean(detailTask));
  const subtasks = (persistedTasksQuery.data ?? tasks).filter(
    (item) => detailTask !== undefined && item.parentId === detailTask.id,
  );
  const decomposeQuery = usePendingDecomposeQuery(
    detailOpen && detailTask && detailTask.parentId === null ? detailTask.id : null,
  );
  const decomposeAction =
    (decomposeQuery.data ?? []).find((action) => action.actionType === 'task.decompose') ?? null;
  const draftAction =
    (decomposeQuery.data ?? []).find((action) => action.actionType === 'task.draft') ?? null;

  const instances = (calendarQuery.data ?? []).filter((inst) => {
    if (listId.startsWith('smart:')) {
      if (listId === 'smart:inbox' && inbox) return inst.listId === inbox.id;
      return true;
    }
    return inst.listId === listId;
  });

  const loading = tasksQuery.isLoading || listsQuery.isLoading;
  const error = tasksQuery.error ?? listsQuery.error;
  const viewTabs: { id: TodoView; icon: typeof List }[] = [
    { id: 'list', icon: List },
    { id: 'board', icon: Columns3 },
    { id: 'week', icon: CalendarDays },
  ];

  const detailPanel =
    detailOpen && detailTask ? (
      <TaskDetail
        key={detailTask.id}
        task={detailTask}
        subtasks={subtasks}
        lists={lists}
        tags={tags}
        outcomes={outcomesQuery.data ?? []}
        decomposeAction={decomposeAction}
        draftAction={draftAction}
        timeZone={timeZone}
        onPatch={(input) => actions.patch.mutateAsync({ id: detailTask.id, input })}
        onComplete={(task: Task) => void actions.complete(task)}
        onDelete={() => actions.remove.mutate(detailTask.id)}
        onAddSubtask={(name) => {
          void actions.create.mutateAsync({
            title: name,
            listId: detailTask.listId,
            parentId: detailTask.id,
          });
        }}
        onCreateTag={async (name) => actions.createTag.mutateAsync(name)}
      />
    ) : null;

  return (
    <div className="flex h-full min-h-0 bg-canvas">
      <main
        id="main"
        data-region="focus-canvas"
        className="flex h-full min-h-0 min-w-0 flex-1 flex-col px-6 md:px-8"
      >
        <header className="flex items-center justify-between gap-3 px-2 pb-4 pt-5">
          <div className="flex min-w-0 items-baseline gap-3">
            <h1 className="font-display truncate text-[length:var(--text-display)] font-bold leading-[var(--text-display-lh)]">
              {title}
            </h1>
            <span className="shrink-0 font-mono text-[length:var(--text-caption)] uppercase tracking-wide text-tertiary">
              {todayYmd(timeZone)} ·{' '}
              {new Intl.DateTimeFormat('en-US', { weekday: 'short', timeZone }).format(new Date())}
            </span>
          </div>
          <div className="flex shrink-0 items-center gap-2">
            {showScopeTabs ? (
              <div
                className="inline-flex shrink-0 gap-1 rounded-full bg-surface-muted p-1"
                role="tablist"
                aria-label={t.todos.listScope}
              >
                {(['open', 'done'] as const).map((scope) => {
                  const active = listScope === scope;
                  return (
                    <button
                      key={scope}
                      type="button"
                      role="tab"
                      aria-selected={active}
                      onClick={() => setListScope(setSearch, search, scope)}
                      className={`inline-flex h-7 items-center rounded-full px-3 text-[length:var(--text-meta)] leading-[var(--text-meta-lh)] transition-[color,background-color,box-shadow] duration-[var(--ease-out)] ${
                        active
                          ? 'bg-elevated font-medium text-fg shadow-[var(--shadow-xs)]'
                          : 'text-muted hover:text-fg'
                      }`}
                    >
                      {scope === 'open' ? t.todos.openGroup : t.lists.done}
                    </button>
                  );
                })}
              </div>
            ) : null}
            <div ref={viewMenuRef} className="relative">
              <button
                type="button"
                aria-label={t.todos.viewMenu}
                aria-expanded={viewMenu.open}
                className="inline-flex h-8 w-8 items-center justify-center rounded-md text-muted hover:bg-surface-muted hover:text-fg"
                onClick={() => viewMenu.toggle()}
              >
                <Icon icon={Ellipsis} size={16} />
              </button>
              {viewMenu.open ? (
                <div
                  role="menu"
                  className={`absolute right-0 z-[var(--z-dropdown)] mt-1 w-52 ${FIELD_POPOVER_CLASS} p-1`}
                >
                  <p className="px-2 py-1 text-[length:var(--text-caption)] text-muted">
                    {t.todos.viewMenu}
                  </p>
                  <div className="mb-1 flex rounded-md bg-surface-muted p-0.5">
                    {viewTabs.map((tab) => (
                      <NavLink
                        key={tab.id}
                        to={viewHref(tab.id, listId)}
                        role="menuitem"
                        aria-label={t.todos.views[tab.id]}
                        className={`inline-flex h-8 flex-1 items-center justify-center rounded-md ${
                          view === tab.id ? 'bg-elevated text-fg' : 'text-muted hover:text-fg'
                        }`}
                        onClick={() => viewMenu.close()}
                      >
                        <Icon icon={tab.icon} size={14} />
                      </NavLink>
                    ))}
                  </div>
                  {view === 'board' ? (
                    <div className="mb-1 flex rounded-md bg-surface-muted p-0.5">
                      {(['status', 'priority'] as const).map((mode) => (
                        <button
                          key={mode}
                          type="button"
                          role="menuitem"
                          className={`h-8 flex-1 rounded-md text-[length:var(--text-caption)] ${
                            boardMode === mode ? 'bg-elevated text-fg' : 'text-muted hover:text-fg'
                          }`}
                          onClick={() => todos.setBoardMode(mode)}
                        >
                          {mode === 'status' ? t.todos.boardByStatus : t.todos.boardByPriority}
                        </button>
                      ))}
                    </div>
                  ) : null}
                  {view === 'board' ? (
                    <button
                      type="button"
                      role="menuitem"
                      className="flex h-8 w-full items-center gap-2 rounded-md px-2 text-left text-[length:var(--text-caption)] text-fg hover:bg-surface-muted"
                      onClick={() => {
                        todos.setHideCompleted(!hideCompleted);
                        viewMenu.close();
                      }}
                    >
                      <Icon icon={EyeOff} size={14} className="text-muted" />
                      {hideCompleted ? t.todos.showCompleted : t.todos.hideCompleted}
                    </button>
                  ) : null}
                  <p className="mt-1 px-2 py-1 text-[length:var(--text-caption)] text-muted">
                    {t.todos.sort}
                  </p>
                  {TASK_SORT_KEYS.map((key) => {
                    const active = taskSort.key === key;
                    const hint = active ? sortDirHint(taskSort) : '';
                    return (
                      <button
                        key={key}
                        type="button"
                        role="menuitem"
                        aria-checked={active}
                        className="flex h-8 w-full items-center gap-2 rounded-md px-2 text-left text-[length:var(--text-caption)] text-fg hover:bg-surface-muted"
                        onClick={() => todos.setTaskSortKey(key)}
                      >
                        <Icon
                          icon={active ? Check : ArrowUpDown}
                          size={14}
                          className={active ? 'text-accent' : 'text-transparent'}
                        />
                        <span className="min-w-0 flex-1 truncate">{SORT_LABEL[key]}</span>
                        {hint ? (
                          <span className="shrink-0 font-mono text-[length:var(--text-caption)] text-tertiary">
                            {hint}
                          </span>
                        ) : null}
                      </button>
                    );
                  })}
                  <div className="mb-1 mt-0.5 flex rounded-md bg-surface-muted p-0.5">
                    {(['asc', 'desc'] as const).map((dir) => {
                      const active = taskSort.key !== 'manual' && taskSort.dir === dir;
                      return (
                        <button
                          key={dir}
                          type="button"
                          role="menuitem"
                          aria-checked={active}
                          className={`h-8 flex-1 rounded-md text-[length:var(--text-caption)] ${
                            active ? 'bg-elevated font-medium text-fg' : 'text-muted hover:text-fg'
                          }`}
                          onClick={() => todos.setTaskSortDir(dir)}
                        >
                          {dir === 'asc' ? t.todos.sortAsc : t.todos.sortDesc}
                        </button>
                      );
                    })}
                  </div>
                  {canPinList && currentList ? (
                    <button
                      type="button"
                      role="menuitem"
                      className="flex h-8 w-full items-center gap-2 rounded-md px-2 text-left text-[length:var(--text-caption)] text-fg hover:bg-surface-muted"
                      onClick={() => {
                        void actions.patchList.mutateAsync({
                          id: currentList.id,
                          input: { pinned: !currentList.pinned },
                        });
                        viewMenu.close();
                      }}
                    >
                      <Icon
                        icon={currentList.pinned ? PinOff : Pin}
                        size={14}
                        className="text-muted"
                      />
                      {currentList.pinned ? t.todos.unpin : t.todos.pin}
                    </button>
                  ) : null}
                  <button
                    type="button"
                    role="menuitem"
                    className="flex h-8 w-full items-center gap-2 rounded-md px-2 text-left text-[length:var(--text-caption)] text-fg hover:bg-surface-muted"
                    onClick={() => {
                      todos.closeDetail();
                      viewMenu.close();
                    }}
                  >
                    <Icon icon={PanelRightClose} size={14} className="text-muted" />
                    {t.todos.hideDetail}
                  </button>
                </div>
              ) : null}
            </div>
          </div>
          <input
            id={LIST_FILTER_ID}
            type="search"
            value={listFilter}
            onChange={(e) => todos.setListFilter(e.target.value)}
            className="sr-only"
            aria-label={t.todos.filterPlaceholder}
          />
        </header>

        {!online ? (
          <div className="pt-2">
            <Banner>{t.todos.offline}</Banner>
          </div>
        ) : null}

        {error ? (
          <div className="flex items-center gap-3 py-2">
            <Banner>{humanError(error)}</Banner>
            <Button variant="ghost" onClick={() => void tasksQuery.refetch()}>
              {t.todos.retry}
            </Button>
          </div>
        ) : null}

        {view !== 'board' ? (
          <QuickAdd
            variant="bar"
            onSubmit={(name, draft, extras) =>
              inboxId ? page.create(name, draft, extras, listId, inboxId) : undefined
            }
            disabled={!online || !inboxId || defaultListId === ''}
            listName={title}
            lists={lists}
            defaultListId={defaultListId}
            zone={timeZone}
            weekStartsOn={weekStartsOn}
            intent={intent}
            hint={
              composeDay ? `${t.todos.addOnDay} ${formatHumanDay(composeDay, timeZone)}` : undefined
            }
          />
        ) : null}

        <div
          className={`flex min-h-0 flex-1 flex-col ${
            view === 'list' ? 'overflow-y-auto pb-16' : 'pb-6'
          }`}
        >
          {loading ? (
            <TaskSkeleton />
          ) : view === 'list' ? (
            <ListView
              listId={listId}
              tasks={tasks}
              tags={tags}
              lists={lists}
              timeZone={timeZone}
              doneScope={showScopeTabs && listScope === 'done'}
              onComplete={(task) => void actions.complete(task)}
              onReorder={(input) => actions.reorder.mutate(input)}
              onPostpone={(overdue) => actions.postponeOverdue(overdue, timeZone)}
              onTaskMenu={(task, x, y) => page.openTaskMenu(task, x, y)}
            />
          ) : view === 'board' ? (
            <BoardView
              listId={listId}
              tasks={tasks}
              tags={tags}
              lists={lists}
              timeZone={timeZone}
              weekStartsOn={weekStartsOn}
              defaultListId={defaultListId}
              listName={title}
              disabled={!online || defaultListId === ''}
              onComplete={(task) => void actions.complete(task)}
              onStatus={(task, status) => void actions.setStatus(task, status)}
              onPriority={(task, priority: TaskPriority) =>
                void actions.setPriority(task, priority)
              }
              onCreate={(name, draft, extras) => {
                if (inboxId) void page.create(name, draft, extras, listId, inboxId);
              }}
              intent={intent}
              onTaskMenu={(task, x, y) => page.openTaskMenu(task, x, y)}
            />
          ) : calendarQuery.isLoading ? (
            <TaskSkeleton />
          ) : calendarQuery.error ? (
            <div className="px-4">
              <Banner>{humanError(calendarQuery.error)}</Banner>
            </div>
          ) : (
            <WeekView
              listId={listId}
              days={range.days}
              instances={instances}
              timeZone={timeZone}
              composeDay={composeDay}
              onSelectDay={(ymd) => page.setWeekAnchor(ymd)}
              onAddDay={(ymd) => {
                page.setComposeDay(ymd);
                todos.requestQuickAdd();
              }}
              onOpen={(taskId) => todos.openDetail(taskId)}
            />
          )}
        </div>
      </main>

      {view === 'list' ? (
        <div data-region="detail-slot" className={DETAIL_COL}>
          {detailPanel}
        </div>
      ) : detailPanel ? (
        <TaskDetailHost view={view} onClose={() => todos.closeDetail()}>
          {detailPanel}
        </TaskDetailHost>
      ) : null}

      {taskMenu ? (
        <TaskContextMenu
          task={taskMenu.task}
          x={taskMenu.x}
          y={taskMenu.y}
          lists={lists}
          timeZone={timeZone}
          onClose={() => page.closeTaskMenu()}
          onOpen={() => todos.openDetail(taskMenu.task.id)}
          onComplete={(task) => void actions.complete(task)}
          onPatch={(task, input) => actions.patch.mutate({ id: task.id, input })}
          onDelete={(task) => actions.remove.mutate(task.id)}
        />
      ) : null}

      <UndoToast onUndo={() => void actions.undoComplete()} />
    </div>
  );
}

function TaskDetailHost({
  view,
  onClose,
  children,
}: {
  view: TodoView;
  onClose: () => void;
  children: ReactNode;
}) {
  if (view === 'list') return children;
  return (
    <Overlay tone="dim" align="end" onClose={onClose} closeOnBackdrop>
      <div
        className="h-full w-full max-w-[40rem] bg-surface shadow-[var(--shadow)]"
        onClick={(event) => event.stopPropagation()}
      >
        {children}
      </div>
    </Overlay>
  );
}

export const TodosWorkspace: FC<{ view: TodoView }> = bindServices(TodosWorkspaceContent, [
  TodosPageService,
]);
