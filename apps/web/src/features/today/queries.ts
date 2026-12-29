import type {
  AgentAction,
  ContinuityDependencyList,
  ContinuityGetResponse,
  ContinuityInterventionList,
  CreateOutcomeInput,
  Habit,
  Outcome,
  OutcomeDetail,
  PatchOutcomeInput,
  TodayDashboard,
  Task,
} from '@vital/dto';
import { useMutation, useQuery, useQueryClient, type QueryClient } from '@tanstack/react-query';
import { fetchAllPages } from '@/lib/fetch-all-pages';
import { todoKeys } from '@/features/todos/query-keys';
import { taskWrites } from '@/features/todos/queries';
import { client } from '@/api/client';
import { TODAY_HOME_STALE_MS, todayKeys } from './query-keys';

export { todayKeys } from './query-keys';

export function useTodayQuery() {
  const qc = useQueryClient();
  return useQuery({
    queryKey: todayKeys.dashboard,
    queryFn: (): Promise<TodayDashboard> => client.getToday(),
    select: (data) => ({
      ...data,
      tasks: data.tasks
        .map((task) => taskWrites(qc).current(task))
        .filter((task) => !task.deletedAt),
    }),
    staleTime: TODAY_HOME_STALE_MS,
  });
}

// The dashboard is already page one. An older server without a cursor still needs a full list.
export function useDashboardTasks(dashboard: TodayDashboard | undefined, failed: boolean) {
  const qc = useQueryClient();
  const cursor = dashboard?.nextCursor;
  const more = useQuery({
    queryKey: todoKeys.continuation(dashboard?.generatedAt, cursor),
    enabled: (dashboard !== undefined || failed) && cursor !== null,
    gcTime: 0,
    queryFn: async ({ signal }) => fetchAllPages(
      (next) => client.listTasks({ listId: 'smart:today', limit: 100, cursor: next }),
      { signal, firstCursor: cursor ?? undefined },
    ),
  });
  const first = dashboard?.tasks ?? [];
  const tasks = new Map<string, Task>();
  for (const row of cursor === undefined && more.data ? [] : first) tasks.set(row.id, row);
  for (const row of more.data ?? []) {
    const prev = tasks.get(row.id);
    if (!prev || row.updatedAt > prev.updatedAt) tasks.set(row.id, taskWrites(qc).current(row));
  }
  return { data: [...tasks.values()].filter((row) => !row.deletedAt),
    error: more.error, refetch: more.refetch, incomplete: cursor !== null && !more.data };
}

/** Aggregated drill-down for one thread (/today/threads/:id). */
export function useOutcomeDetailQuery(id: string) {
  const qc = useQueryClient();
  return useQuery({
    queryKey: todayKeys.detail(id),
    enabled: id !== '',
    queryFn: (): Promise<OutcomeDetail> => client.getOutcomeDetail(id),
    select: (data) => ({
      ...data,
      tasks: data.tasks
        .map((task) => taskWrites(qc).current(task))
        .filter((task) => !task.deletedAt),
    }),
  });
}

export function useOutcomesQuery(status: 'open' | 'closed' = 'open') {
  return useQuery({
    queryKey: todayKeys.outcomes(status),
    queryFn: (): Promise<Outcome[]> => client.listOutcomes(status),
  });
}

/** All outcomes regardless of status — for the "belongs to" label when attaching materials. */
export function useAllOutcomesQuery() {
  return useQuery({
    queryKey: todayKeys.outcomes('all'),
    queryFn: (): Promise<Outcome[]> => client.listOutcomes(),
  });
}

export function useHabitsQuery() {
  return useQuery({
    queryKey: todayKeys.habits,
    queryFn: (): Promise<Habit[]> => client.listHabits(),
    staleTime: TODAY_HOME_STALE_MS,
  });
}

/** Pending agent proposals (task.decompose etc.) targeting one task. */
export function usePendingDecomposeQuery(taskId: string | null) {
  return useQuery({
    queryKey: todayKeys.decompose(taskId ?? ''),
    enabled: taskId !== null,
    queryFn: (): Promise<AgentAction[]> =>
      client.listAgentActions({ targetType: 'task', targetId: taskId ?? '', feedback: 'pending' }),
  });
}

export function useOutcomeActions() {
  const qc = useQueryClient();
  const invalidate = () => qc.invalidateQueries({ queryKey: todayKeys.all });

  const create = useMutation({
    mutationFn: (input: CreateOutcomeInput) => client.createOutcome(input),
    onSuccess: () => invalidate(),
  });

  const patch = useMutation({
    mutationFn: ({ id, input }: { id: string; input: PatchOutcomeInput }) =>
      client.patchOutcome(id, input),
    onSuccess: () => invalidate(),
  });

  const close = useMutation({
    mutationFn: (id: string) => client.closeOutcome(id),
    onSuccess: () => invalidate(),
  });

  const reopen = useMutation({
    mutationFn: (id: string) => client.reopenOutcome(id),
    onSuccess: () => invalidate(),
  });

  const undo = useMutation({
    mutationFn: (id: string) => client.undoOutcome(id),
    onSuccess: () => invalidate(),
  });

  /** Lightweight retry for a failed agent refresh (W2 runtime enqueues the job). */
  const refresh = useMutation({
    mutationFn: (id: string) => client.refreshOutcome(id),
    onSuccess: () => invalidate(),
  });

  return { create, patch, close, reopen, undo, refresh, invalidate };
}

export function invalidateContinuity(qc: QueryClient, outcomeId?: string): void {
  void qc.invalidateQueries({ queryKey: todayKeys.all });
  void qc.invalidateQueries({ queryKey: todayKeys.continuityInterventions });
  if (outcomeId) {
    void qc.invalidateQueries({ queryKey: todayKeys.continuity(outcomeId) });
    void qc.invalidateQueries({ queryKey: todayKeys.continuityDependencies(outcomeId) });
  }
}

export function useContinuityInterventionsQuery() {
  return useQuery({
    queryKey: todayKeys.continuityInterventions,
    queryFn: (): Promise<ContinuityInterventionList> => client.listContinuityInterventions(),
    retry: false,
  });
}

export function useOutcomeContinuityQuery(outcomeId: string) {
  return useQuery({
    queryKey: todayKeys.continuity(outcomeId),
    enabled: outcomeId !== '',
    queryFn: (): Promise<ContinuityGetResponse> => client.getOutcomeContinuity(outcomeId),
    retry: false,
  });
}

export function useOutcomeContinuityDependenciesQuery(outcomeId: string, enabled: boolean) {
  return useQuery({
    queryKey: todayKeys.continuityDependencies(outcomeId),
    enabled: enabled && outcomeId !== '',
    queryFn: (): Promise<ContinuityDependencyList> => client.listOutcomeContinuityDependencies(outcomeId),
    retry: false,
  });
}
