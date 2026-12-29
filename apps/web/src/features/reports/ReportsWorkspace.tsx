import { updateReview } from '@vital/view-model';
import type { ReportType, SyncHead } from '@vital/dto';
import { extractNotes, replaceNotes } from '@vital/dto';
import { bindServices, useService } from '@rabjs/react';
import { useQueryClient } from '@tanstack/react-query';
import { History, PanelRightClose } from 'lucide-react';
import { lazy, Suspense, useEffect, useRef, useState, type FC } from 'react';
import { useNavigate, useParams, useSearchParams } from 'react-router';
import { watchHead } from '@/features/sync/heads';
import { client } from '@/api/client';
import { t } from '@/copy';
import { Icon } from '@/ui/icon';
import { loadReportEditor } from '@/shell/route-loaders';
import { useOnline } from '@/features/inbox';
import { markOnboarding } from '@/features/onboarding/mark';
import { humanError } from '@/lib/errors';
import { Banner } from '@/ui/banner';
import { Button } from '@/ui/button';
import { Tip } from '@/ui/tip';
import {
  decidePoll,
  formatPeriodRange,
  parseReportType,
  REPORT_TYPES,
  reportHref,
  SAVE_DEBOUNCE_MS,
} from './model';
import { reportKeys, useCurrentReportQuery, useReportQuery, useReportReviewQuery } from './queries';
import { ReportsCalendar } from './ReportsCalendar';
import { ReportsPageService, sessionDirty } from './reports-page.service';
import { ReviewLists } from './ReviewLists';
import { StatsBlock } from './StatsBlock';
import { WeeklyGoals } from './weekly-goals';
import { WeeklyInsight } from './weekly-insight';

const WysiwygEditor = lazy(() =>
  loadReportEditor().then((m) => ({ default: m.WysiwygEditor })),
);

const CALENDAR_PANE_KEY = 'vital:reports-calendar-collapsed';

function loadCalendarCollapsed(): boolean {
  try {
    return localStorage.getItem(CALENDAR_PANE_KEY) === '1';
  } catch {
    return false;
  }
}

function saveCalendarCollapsed(collapsed: boolean): void {
  try {
    localStorage.setItem(CALENDAR_PANE_KEY, collapsed ? '1' : '0');
  } catch {
    // Private mode.
  }
}

/** Inline period stat — Sora numeral + caption label, no KPI card chrome. */
function MetaStat({ tone, value, label }: { tone: string; value: number; label: string }) {
  return (
    <span className="inline-flex items-baseline gap-1.5">
      <span
        className="h-1.5 w-1.5 shrink-0 self-center rounded-full"
        style={{ background: tone }}
        aria-hidden
      />
      <span className="font-display text-[length:var(--text-title)] font-semibold leading-[var(--text-title-lh)] tabular-nums text-fg">
        {value}
      </span>
      <span className="text-[length:var(--text-caption)] text-tertiary">{label}</span>
    </span>
  );
}

function ReportsWorkspaceContent() {
  const page = useService(ReportsPageService);
  const qc = useQueryClient();
  const { id = '' } = useParams();
  const [search] = useSearchParams();
  const navigate = useNavigate();
  const typeParam = parseReportType(search.get('type'));
  const online = useOnline();
  const timeZone = page.timeZone;
  const formatCompletedAt = (iso: string): string =>
    new Date(iso).toLocaleDateString('zh-CN', {
      timeZone,
      month: 'long',
      day: 'numeric',
    });
  const weekStartsOn = page.weekStartsOn;
  const [calendarCollapsed, setCalendarCollapsed] = useState(loadCalendarCollapsed);

  function toggleCalendarPane(): void {
    setCalendarCollapsed((current) => {
      const next = !current;
      saveCalendarCollapsed(next);
      return next;
    });
  }

  const reportQuery = useReportQuery(id, id !== '');
  const reviewQuery = useReportReviewQuery(id, id !== '');
  const review =
    reviewQuery.data && page.reportsUi.taskChanges.reduce(updateReview, reviewQuery.data);
  const currentQuery = useCurrentReportQuery(typeParam, id === '');
  const liveType: ReportType = reportQuery.data?.type ?? typeParam;
  page.setRouteId(id);

  // `/reports` (and `?type=…`) has no document of its own: resolve the current
  // period and replace the URL with the canonical `/reports/:id` editor route.
  useEffect(() => {
    if (id !== '') return;
    const current = currentQuery.data;
    if (!current) return;
    qc.setQueryData(reportKeys.item(current.id), current);
    // get-or-create may have inserted a new row, so per-type counts can move.
    void qc.invalidateQueries({ queryKey: reportKeys.counts });
    navigate(reportHref(current.id, current.type), { replace: true });
  }, [id, currentQuery.data, navigate, qc]);

  useEffect(() => {
    if (liveType === 'weekly') void markOnboarding({ openedWeekly: true });
  }, [liveType]);

  const report = reportQuery.data && reportQuery.data.id === id ? reportQuery.data : undefined;
  if (report) page.adoptReport(report);

  useEffect(() => {
    if (!report || page.session?.id !== report.id) return;
    page.reportsUi.setEmbeds(report.embeds);
  }, [report, page, page.session?.id]);

  const session = page.session;
  const dirty = page.dirty;
  const generating = page.generating;
  const saveTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);

  function cancelSaveTimer(): void {
    if (saveTimerRef.current !== null) {
      clearTimeout(saveTimerRef.current);
      saveTimerRef.current = null;
    }
  }

  useEffect(() => {
    if (id === '' || !online) return;
    let cancelled = false;
    let prev: SyncHead | null = null;

    async function tick(head: SyncHead): Promise<void> {
      try {
        if (cancelled) return;
        const action = decidePoll(prev, head, page.dirty);
        prev = head;
        const reportId = page.routeId;
        if (reportId === '') return;
        if (action.reloadBody) {
          const remote = await client.getReport(reportId);
          if (cancelled || page.dirty || page.session?.filling) return;
          page.applyRemoteBody(remote);
          return;
        }
        if (action.fetchEmbeds || action.toastRemote) {
          const res = await client.getReportEmbeds(reportId);
          if (cancelled || page.session?.filling) return;
          page.reportsUi.mergeEmbeds(res.embeds);
          if (action.toastRemote) {
            // The global report watermark also moves for our own saves and
            // other reports. Compare this document's revision only after any
            // pending save has acknowledged its new revision.
            await page.applyRemoteToast(reportId, res.revision);
          }
        }
      } catch {
        // Poll is best-effort.
      }
    }

    const unwatch = watchHead((head) => void tick(head));
    return () => {
      cancelled = true;
      unwatch();
    };
  }, [id, online, page]);

  useEffect(() => {
    const live = page.session;
    if (!live || live.id !== id || !online || live.conflict || live.blockSave) return;
    if (live.filling) return;
    if (!sessionDirty(live)) return;
    const timer = setTimeout(() => {
      if (saveTimerRef.current === timer) saveTimerRef.current = null;
      const now = page.session;
      if (!now || now.id !== id || now.conflict || now.blockSave || now.filling) return;
      if (!sessionDirty(now)) return;
      void page.runSaveTracked().catch(() => undefined);
    }, SAVE_DEBOUNCE_MS);
    saveTimerRef.current = timer;
    return () => {
      clearTimeout(timer);
      if (saveTimerRef.current === timer) saveTimerRef.current = null;
    };
  }, [
    id,
    online,
    page,
    session?.id,
    session?.draftMd,
    session?.draftTitle,
    session?.serverMd,
    session?.serverTitle,
    session?.revision,
    session?.conflict,
    session?.blockSave,
    session?.filling,
  ]);

  useEffect(() => {
    if (!id) return;
    page.setAttached(true);
    const flush = () => { void page.flush(id).catch(() => undefined); };
    window.addEventListener('pagehide', flush);
    return () => {
      page.setAttached(false);
      window.removeEventListener('pagehide', flush);
      flush();
    };
  }, [page, id]);

  // ⌘S / Ctrl+S flushes the pending autosave immediately, from anywhere on the page.
  useEffect(() => {
    function onKeyDown(event: KeyboardEvent): void {
      if (event.key !== 's' && event.key !== 'S') return;
      if (!event.metaKey && !event.ctrlKey) return;
      if (id === '') return;
      event.preventDefault();
      cancelSaveTimer();
      const live = page.session;
      if (!live || live.id !== id || live.conflict || live.blockSave || live.filling) return;
      if (!sessionDirty(live)) return;
      void page.runSaveTracked().catch(() => undefined);
    }
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [id, page]);

  async function openPeriod(next: ReportType, at?: string): Promise<void> {
    cancelSaveTimer();
    const current = await page.switchPeriod(next, at);
    if (current) navigate(reportHref(current.id, current.type));
  }

  const loading = id !== '' && reportQuery.isLoading && session?.id !== id;
  const error = id === '' ? null : reportQuery.error;

  return (
    <div className="flex h-full min-h-0 flex-1 flex-col overflow-hidden lg:flex-row">
      <main
        id="main"
        data-region="reflection-canvas"
        className="flex min-h-0 min-w-0 flex-1 flex-col bg-canvas"
      >
        <div className="flex w-full min-h-0 flex-1 flex-col">
          <header className="flex shrink-0 items-end justify-between gap-3 pb-3">
            <p className="eyebrow eyebrow-accent eyebrow-rule">
              {t.reports.kicker}
            </p>
            <span
              className="shrink-0 font-mono text-[length:var(--text-caption)] tabular-nums text-tertiary"
              role="status"
            >
              {session && session.id === id
                ? session.saveState === 'saving'
                  ? t.reports.saving
                  : dirty
                    ? t.reports.unsaved
                    : t.reports.saved
                : null}
            </span>
          </header>

          {!online ? (
            <div className="pt-2">
              <Banner>{t.todos.offline}</Banner>
            </div>
          ) : null}

          {error ? (
            <div className="flex items-center gap-3 py-2">
              <Banner>{humanError(error)}</Banner>
              <Button
                variant="ghost"
                onClick={() => {
                  void reportQuery.refetch();
                  void reviewQuery.refetch();
                }}
              >
                {t.reports.retry}
              </Button>
            </div>
          ) : null}

          {session?.saveError ? (
            <div className="py-2">
              <Banner>{session.saveError}</Banner>
              {dirty && !session.blockSave ? (
                <Button variant="ghost" onClick={() => void page.flush(id).catch(() => undefined)}>
                  {t.reports.retry}
                </Button>
              ) : null}
            </div>
          ) : null}

          {session?.conflict ? (
            <div className="flex flex-wrap items-center gap-3 py-2">
              <Banner>{t.reports.conflict}</Banner>
              <Button variant="ghost" onClick={() => void page.reloadRemote()}>
                {t.reports.reload}
              </Button>
              <Button
                variant="quiet"
                onClick={() => page.patchLive((s) => ({ ...s, conflict: false, blockSave: true }))}
              >
                {t.reports.keepLocal}
              </Button>
            </div>
          ) : null}

          {session?.remoteToast && !session.conflict ? (
            <div className="flex flex-wrap items-center gap-3 py-2" role="status">
              <p className="text-[length:var(--text-meta)] text-muted">{t.reports.remoteUpdated}</p>
              <Button variant="ghost" onClick={() => void page.reloadRemote()}>
                {t.reports.reload}
              </Button>
            </div>
          ) : null}

          {id === '' ? (
            currentQuery.error ? (
              <div className="flex items-center gap-3 py-2">
                <Banner>{humanError(currentQuery.error)}</Banner>
                <Button variant="ghost" onClick={() => void currentQuery.refetch()}>
                  {t.reports.retry}
                </Button>
              </div>
            ) : (
              <div className="flex-1 py-10" aria-busy="true" aria-label={t.reports.loading}>
                <div className="skeleton-pulse mb-4 h-10 rounded-lg" />
                <div className="skeleton-pulse mb-8 h-32 rounded-lg" />
                <div className="skeleton-pulse h-64 rounded-lg" />
              </div>
            )
          ) : loading || !session || session.id !== id ? (
            <div className="flex-1 py-10" aria-busy="true" aria-label={t.reports.loading}>
              <div className="skeleton-pulse mb-4 h-10 rounded-lg" />
              <div className="skeleton-pulse mb-8 h-32 rounded-lg" />
              <div className="skeleton-pulse h-64 rounded-lg" />
            </div>
          ) : (
            <div className="flex min-h-0 flex-1 flex-col pt-2">
              <div className="flex shrink-0 flex-wrap items-center gap-x-4 gap-y-2">
                <div className="flex min-w-0 flex-1 items-center gap-3">
                  <span className="h-7 w-1 shrink-0 rounded-full bg-accent" aria-hidden />
                  <input
                    aria-label={t.reports.title}
                    value={session.draftTitle}
                    disabled={!online || session.filling}
                    onChange={(event) =>
                      page.edit((s) => ({ ...s, draftTitle: event.target.value }))
                    }
                    className="report-title w-full bg-transparent text-[length:var(--text-display)] font-bold leading-[var(--text-display-lh)] text-fg outline-none"
                  />
                </div>
                <div
                  className="inline-flex shrink-0 gap-1 self-center rounded-full bg-surface-muted p-1"
                  role="tablist"
                  aria-label={t.reports.period}
                >
                  {REPORT_TYPES.map((type) => {
                    const active = type === liveType;
                    return (
                      <button
                        key={type}
                        type="button"
                        role="tab"
                        aria-selected={active}
                        disabled={!online || session.filling}
                        onClick={() => {
                          if (!active) void openPeriod(type);
                        }}
                        className={`inline-flex h-7 items-center rounded-full px-3 text-[length:var(--text-meta)] leading-[var(--text-meta-lh)] transition-[color,background-color,box-shadow] duration-[var(--ease-out)] ${
                          active
                            ? 'bg-elevated font-medium text-fg shadow-[var(--shadow-xs)]'
                            : 'text-muted hover:text-fg'
                        }`}
                      >
                        {t.reports[type]}
                      </button>
                    );
                  })}
                </div>
                {liveType === 'daily' ? (
                  <Button
                    variant="quiet"
                    data-testid="report-generate"
                    disabled={!online || session.filling}
                    loading={generating}
                    onClick={() => {
                      cancelSaveTimer();
                      void page.generate(liveType);
                    }}
                  >
                    {generating ? t.reports.generating : t.reports.generate}
                  </Button>
                ) : null}
                {calendarCollapsed ? (
                  <Tip label={t.reports.showHistory} side="bottom">
                    <button
                      type="button"
                      data-region="calendar-pane"
                      data-collapsed="true"
                      aria-expanded={false}
                      aria-label={t.reports.showHistory}
                      onClick={toggleCalendarPane}
                      className="inline-flex h-8 w-8 shrink-0 items-center justify-center self-center rounded-md text-muted hover:bg-surface-muted hover:text-fg"
                    >
                      <Icon icon={History} strokeWidth={1.8} />
                    </button>
                  </Tip>
                ) : null}
              </div>

              <div className="mt-2 flex shrink-0 flex-wrap items-baseline gap-x-3 gap-y-1 pl-4">
                {report ? (
                  <span className="font-mono text-[length:var(--text-caption)] leading-[var(--text-caption-lh)] tabular-nums text-tertiary">
                    {formatPeriodRange(liveType, report.periodStart, report.periodEnd)}
                  </span>
                ) : null}
                {review ? (
                  <>
                    <span className="text-tertiary/60" aria-hidden>
                      ·
                    </span>
                    <MetaStat
                      tone="var(--status-done)"
                      value={review.completed.length}
                      label={t.reports.completed}
                    />
                    <MetaStat
                      tone="var(--status-due-soon)"
                      value={review.carried.length}
                      label={t.reports.carried}
                    />
                    <MetaStat
                      tone="var(--status-doing)"
                      value={review.captured.length}
                      label={t.reports.captured}
                    />
                  </>
                ) : null}
              </div>

              <div className="mt-5 shrink-0">
                {review ? (
                  <ReviewLists
                    key={review.reportId}
                    review={review}
                    onToggleTask={(task) => void page.toggleReviewTask(task, liveType, qc)}
                    onOpenTask={(taskId) => navigate(`/todos/lists/smart:today?task=${taskId}`)}
                    onOpenInbox={(inboxId) => navigate(`/inbox/${inboxId}`)}
                    formatCompletedAt={formatCompletedAt}
                  />
                ) : (
                  <div className="skeleton-pulse h-24 rounded-2xl" aria-busy="true" />
                )}
              </div>

              {liveType === 'weekly' ? <WeeklyInsight bodyMd={session.draftMd} /> : null}
              {liveType === 'weekly' ? <WeeklyGoals bodyMd={session.draftMd} /> : null}

              <p className="eyebrow eyebrow-rule mt-10 shrink-0 px-2">{t.reports.wrote}</p>

              <div className="report-paper mt-3 flex min-h-[max(20rem,48vh)] min-w-0 flex-1 flex-col">
                <Suspense
                  fallback={
                    <div
                      className="skeleton-pulse min-h-[max(20rem,48vh)] flex-1 rounded-md"
                      aria-busy="true"
                      aria-label={t.reports.loading}
                    />
                  }
                >
                  <WysiwygEditor
                    key={`${session.id}:${session.editorKey}`}
                    reportId={session.id}
                    bodyMd={extractNotes(session.draftMd, liveType)}
                    editable={online && !session.filling}
                    onChange={(md) =>
                      page.edit((s) => ({
                        ...s,
                        draftMd: replaceNotes(s.draftMd, liveType, md),
                      }))
                    }
                    onHydrate={(md) => page.hydrateNotes(md, liveType)}
                    onToggleTask={(taskId) => void page.toggleTask(taskId, liveType, qc)}
                  />
                </Suspense>
              </div>

              {/* End-of-page breathing room: a real box, not a margin — trailing
                  margins/padding get clipped out of the scroll overflow area. */}
              <div className="h-[12vh] shrink-0" aria-hidden />
            </div>
          )}
        </div>
      </main>
      {calendarCollapsed ? null : (
        <aside
          data-region="calendar-pane"
          aria-label={t.reports.history}
          className="shrink-0 border-b border-border bg-surface px-5 py-5 lg:h-full lg:w-[20rem] lg:border-b-0 lg:border-l lg:px-5 lg:py-6"
        >
          <div className="flex items-center gap-2">
            <p className="eyebrow eyebrow-rule min-w-0 flex-1">{t.reports.history}</p>
            <Tip label={t.reports.hideHistory} side="left">
              <button
                type="button"
                aria-expanded
                aria-label={t.reports.hideHistory}
                onClick={toggleCalendarPane}
                className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-md text-muted hover:bg-surface-muted hover:text-fg"
              >
                <Icon icon={PanelRightClose} strokeWidth={1.8} />
              </button>
            </Tip>
          </div>
          <div className="mt-3">
            <ReportsCalendar
              type={liveType}
              selectedStart={report?.periodStart}
              weekStartsOn={weekStartsOn}
              timeZone={timeZone}
              onPick={(ymd) => void openPeriod(liveType, ymd)}
            />
          </div>
          <p className="eyebrow eyebrow-rule mt-6">{t.reports.periodStats}</p>
          <StatsBlock type={liveType} />
        </aside>
      )}
    </div>
  );
}

const ReportEditorPage = bindServices(ReportsWorkspaceContent, [ReportsPageService]);

// Keep the outgoing document's save queue alive when browser history opens a cached report.
export const ReportsWorkspace: FC = () => {
  const { id } = useParams();
  // /reports resolves its canonical id asynchronously. Keep its calendar mounted during that redirect.
  const [firstId, setFirstId] = useState(id);
  if (!firstId && id) setFirstId(id);
  return <ReportEditorPage key={!firstId || id === firstId ? 'initial' : id} />;
};
