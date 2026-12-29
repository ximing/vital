import type { InboxItem, List, ReportListItem, SyncChanges, Task } from '@vital/dto';
import {
  coalesceInboxBody,
  mergeInboxItems,
  mergeReportListItems,
  mergeTasksIntoList,
} from '@vital/api-client';
import type { QueryClient, QueryKey } from '@tanstack/react-query';
import { energyKeys } from '@/features/energy/query-keys';
import { inboxKeys } from '@/features/inbox/query-keys';
import { reportKeys } from '@/features/reports/queries';
import { todayKeys } from '@/features/today/query-keys';
import { descendantListIds } from '@/features/todos/model';
import { todoKeys } from '@/features/todos/query-keys';

function listIdOf(key: QueryKey): string | undefined {
  return typeof key[2] === 'string' ? key[2] : undefined;
}

export function applySyncChanges(qc: QueryClient, changes: SyncChanges): void {
  // Energy logs are a light sync: any pull (including an invalidate with no task rows) refetches them.
  void qc.invalidateQueries({ queryKey: energyKeys.all });

  if (changes.tasks.length > 0) {
    const lists = qc.getQueryData<List[]>(todoKeys.lists) ?? [];
    for (const [key, data] of qc.getQueriesData<Task[]>({ queryKey: todoKeys.all })) {
      if (!Array.isArray(data) || key[1] !== 'tasks') continue;
      const listId = listIdOf(key);
      if (!listId) continue;
      if (listId.startsWith('smart:')) {
        void qc.invalidateQueries({ queryKey: key });
        continue;
      }
      const memberIds = descendantListIds(lists, listId);
      qc.setQueryData(key, mergeTasksIntoList(data, changes.tasks, memberIds));
    }
    for (const task of changes.tasks) {
      if (task.deletedAt) qc.removeQueries({ queryKey: todoKeys.item(task.id) });
      else qc.setQueryData(todoKeys.item(task.id), task);
    }
    void qc.invalidateQueries({ queryKey: todoKeys.calendarRoot });
    void qc.invalidateQueries({ queryKey: todoKeys.counts });
    // Task moves shift outcome counts / signals on the today dashboard.
    void qc.invalidateQueries({ queryKey: todayKeys.all });
  }

  void qc.invalidateQueries({ queryKey: todoKeys.lists });

  if (changes.inbox.length > 0) {
    const list = qc.getQueryData<InboxItem[]>(inboxKeys.list);
    // An older page chain must not replace a pushed update or resurrect an archived item.
    const loading = qc.getQueryState(inboxKeys.list)?.fetchStatus === 'fetching';
    if (loading) void qc.cancelQueries({ queryKey: inboxKeys.list, exact: true });
    if (list) qc.setQueryData(inboxKeys.list, mergeInboxItems(list, changes.inbox));
    if (!list || loading) void qc.invalidateQueries({ queryKey: inboxKeys.list, exact: true });
    for (const item of changes.inbox) {
      if (item.deletedAt) qc.removeQueries({ queryKey: inboxKeys.item(item.id) });
      else {
        const prev = qc.getQueryData<InboxItem>(inboxKeys.item(item.id));
        qc.setQueryData(inboxKeys.item(item.id), coalesceInboxBody(prev, item));
      }
    }
    // Inbox moves shift the pulse strip and per-thread material counts.
    void qc.invalidateQueries({ queryKey: todayKeys.all });
  }

  if (changes.reports.length > 0) {
    for (const item of changes.reports) {
      const key = reportKeys.list(item.type);
      const list = qc.getQueryData<ReportListItem[]>(key);
      if (list) qc.setQueryData(key, mergeReportListItems(list, [item]));
    }
    void qc.invalidateQueries({ queryKey: reportKeys.overviewRoot });
  }
}
