import type { ReportEmbeds, ReportReview, Task } from '@vital/dto';

/** A task can have several historical completions. Undo only the clicked occurrence. */
export type ReportTaskChange = {
  taskId: string;
  undoId: string | null;
  saved?: Task;
};

export function updateReview(review: ReportReview, change: ReportTaskChange): ReportReview {
  const { taskId, undoId, saved } = change;
  return {
    ...review,
    completed: undoId
      ? review.completed.filter((item) => item.taskId !== taskId || item.completionId !== undoId)
      : review.completed,
    carried: review.carried.map((item) =>
      item.taskId === taskId
        ? {
            ...item,
            status: saved?.status ?? (undoId ? 'todo' : 'done'),
            completedAt: saved?.completedAt ?? null,
            completionId: saved?.completionId ?? null,
          }
        : item,
    ),
  };
}

export function updateEmbeds(embeds: ReportEmbeds, change: ReportTaskChange): ReportEmbeds {
  const { taskId, undoId, saved } = change;
  const item = embeds.tasks[taskId];
  if (!item) return embeds;
  const status = saved?.status ?? (undoId ? 'todo' : 'done');
  return { ...embeds, tasks: { ...embeds.tasks, [taskId]: { ...item, status } } };
}
