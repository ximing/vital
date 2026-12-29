import type {
  ConvertInboxInput,
  ConvertInboxResponse,
  InboxItem,
  InboxPreview,
  PatchInboxInput,
  Tag,
} from '@vital/dto';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { client } from '@/api/client';
import { markOnboarding } from '@/features/onboarding/mark';
import { todoKeys } from '@/features/todos/query-keys';
import { fetchAllPages } from '@/lib/fetch-all-pages';
import { humanError } from '@/lib/errors';
import {
  createInputFromPreview,
  EXTRACT_JOB_PAGE_SIZE,
  pendingIdForUrl,
  type PendingSave,
} from './model';
import { useService } from '@rabjs/react';
import { InboxUiService } from './inbox-ui.service';
import { inboxKeys } from './query-keys';

export { inboxKeys } from './query-keys';

export function useInboxListQuery() {
  const qc = useQueryClient();
  return useQuery({
    queryKey: inboxKeys.list,
    queryFn: async ({ signal }): Promise<InboxItem[]> => {
      const initial = qc.getQueryData<InboxItem[]>(inboxKeys.list);
      return fetchAllPages((cursor) => client.listInbox({ cursor, limit: 100 }), {
        signal,
        onFirst: (items) => {
          if (!initial && !qc.getQueryData(inboxKeys.list)) qc.setQueryData(inboxKeys.list, items);
        },
      });
    },
  });
}

export function useInboxExtractJobsQuery(page: number) {
  return useQuery({
    queryKey: inboxKeys.extractJobs(page),
    queryFn: () => client.listInboxExtractJobs({ page, limit: EXTRACT_JOB_PAGE_SIZE }),
    refetchInterval: (query) => {
      if (document.visibilityState !== 'visible') return false;
      return query.state.data?.activeCount === 0 ? 60_000 : 5_000;
    },
    refetchIntervalInBackground: false,
  });
}

export function useInboxItemQuery(id: string, enabled = true) {
  return useQuery({
    queryKey: inboxKeys.item(id),
    queryFn: () => client.getInbox(id),
    enabled: enabled && id !== '',
  });
}

async function markCaptured(): Promise<void> {
  await markOnboarding({ capturedInbox: true });
}

export function useInboxActions() {
  const qc = useQueryClient();
  const inbox = useService(InboxUiService);
  const invalidate = () => qc.invalidateQueries({ queryKey: inboxKeys.all });

  const patch = useMutation({
    mutationFn: ({ id, input }: { id: string; input: PatchInboxInput }) =>
      client.patchInbox(id, input),
    onSuccess: () => invalidate(),
  });

  const createTag = useMutation({
    mutationFn: (name: string): Promise<Tag> => client.createTag({ name }),
    onSuccess: async () => {
      await qc.invalidateQueries({ queryKey: todoKeys.tags });
    },
  });

  const convert = useMutation({
    mutationFn: ({ id, input }: { id: string; input?: ConvertInboxInput }) =>
      client.convertInbox(id, input),
    onSuccess: async () => {
      await invalidate();
      await qc.invalidateQueries({ queryKey: todoKeys.all });
    },
  });

  const remove = useMutation({
    mutationFn: (id: string) => client.deleteInbox(id),
    onSuccess: () => invalidate(),
  });

  async function extract(url: string): Promise<InboxPreview> {
    const id = pendingIdForUrl(url);
    inbox.upsertPending({
      id,
      url,
      phase: 'processing',
      error: null,
      preview: null,
    });
    try {
      const preview = await client.extractInbox({ url });
      inbox.removePending(id);
      inbox.setPreview(preview);
      return preview;
    } catch (err) {
      inbox.upsertPending({
        id,
        url,
        phase: 'failed',
        error: humanError(err),
        preview: null,
      });
      throw err;
    }
  }

  async function createFromPreview(): Promise<InboxItem> {
    const ui = inbox;
    if (ui.preview === null) throw new Error('没有预览');
    const input = createInputFromPreview(ui.preview, ui.previewTitle);
    const failId = pendingIdForUrl(input.originalUrl ?? input.title);
    try {
      const item = await client.createInbox(input);
      inbox.setPreview(null);
      inbox.removePending(failId);
      await markCaptured();
      await invalidate();
      return item;
    } catch (err) {
      inbox.upsertPending({
        id: failId,
        url: input.originalUrl ?? '',
        phase: 'failed',
        error: humanError(err),
        preview: ui.preview,
      });
      throw err;
    }
  }

  async function createManual(title: string): Promise<InboxItem> {
    const item = await client.createInbox({ title, source: 'manual' });
    await markCaptured();
    await invalidate();
    return item;
  }

  async function retry(save: PendingSave): Promise<InboxItem | InboxPreview | undefined> {
    inbox.removePending(save.id);
    if (save.preview) {
      inbox.setPreview(save.preview);
      return createFromPreview();
    }
    if (save.url !== '') return extract(save.url);
    return undefined;
  }

  async function convertKeepUrl(id: string): Promise<ConvertInboxResponse> {
    return convert.mutateAsync({ id, input: {} });
  }

  return {
    patch,
    createTag,
    convert,
    remove,
    extract,
    createFromPreview,
    createManual,
    retry,
    convertKeepUrl,
    invalidate,
  };
}
