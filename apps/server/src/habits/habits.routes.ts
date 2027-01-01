import type { FastifyInstance } from 'fastify';
import { z } from 'zod';
import {
  createHabitInputSchema,
  habitCheckinsQuerySchema,
  habitIdParamsSchema,
  patchHabitInputSchema,
  ymdSchema,
} from '@vital/dto';
import { AppError } from '../errors.js';
import { getUserEntity } from '../auth/auth.service.js';
import { requireAuth } from '../plugins/auth.js';
import { operationId } from '../tasks/operation-id.js';
import { completeTask } from '../tasks/tasks.service.js';
import {
  createHabit,
  deleteHabit,
  ensureOpenTodayInstance,
  habitDay,
  hasHabitTick,
  listHabitCheckins,
  listHabits,
  patchHabit,
} from './habits.service.js';

const tickInput = z.object({ day: ymdSchema.optional() });

export function registerHabitRoutes(app: FastifyInstance): void {
  app.get('/api/v1/habits', { preHandler: [requireAuth] }, async (req) => {
    const user = req.user;
    if (!user) throw AppError.of(401, 'INVALID_TOKEN');
    const entity = await getUserEntity(user.id);
    return listHabits(user.id, entity.timezone);
  });

  app.get('/api/v1/habits/checkins', { preHandler: [requireAuth] }, async (req) => {
    const user = req.user;
    if (!user) throw AppError.of(401, 'INVALID_TOKEN');
    const { from, to } = habitCheckinsQuerySchema.parse(req.query);
    return listHabitCheckins(user.id, from, to);
  });

  app.post('/api/v1/habits', { preHandler: [requireAuth] }, async (req) => {
    const user = req.user;
    if (!user) throw AppError.of(401, 'INVALID_TOKEN');
    return createHabit(user.id, createHabitInputSchema.parse(req.body));
  });

  app.post('/api/v1/habits/:id/tick', { preHandler: [requireAuth] }, async (req) => {
    const user = req.user;
    if (!user) throw AppError.of(401, 'INVALID_TOKEN');
    const { id } = habitIdParamsSchema.parse(req.params);
    const entity = await getUserEntity(user.id);
    const { day } = tickInput.parse(req.body ?? {});
    const completionId = operationId(user.id, `tick:${id}`, req.headers['idempotency-key']);
    if (!completionId || !(await hasHabitTick(user.id, id, completionId))) {
      const now = new Date();
      if (day && day !== habitDay(now, entity.timezone)) {
        throw new AppError(409, 'HABIT_DAY_CHANGED', '打卡日期与今天不一致，未计入今天');
      }
      const taskId = await ensureOpenTodayInstance(user.id, id, entity.timezone, now);
      if (taskId) {
        await completeTask(user.id, taskId, {
          skipHabitRelay: true,
          ...(completionId ? { completionId } : {}),
        });
      }
    }
    const next = (await listHabits(user.id, entity.timezone)).find((row) => row.id === id);
    if (!next) throw AppError.of(404, 'NOT_FOUND');
    return next;
  });

  app.patch('/api/v1/habits/:id', { preHandler: [requireAuth] }, async (req) => {
    const user = req.user;
    if (!user) throw AppError.of(401, 'INVALID_TOKEN');
    const { id } = habitIdParamsSchema.parse(req.params);
    return patchHabit(user.id, id, patchHabitInputSchema.parse(req.body));
  });

  app.delete('/api/v1/habits/:id', { preHandler: [requireAuth] }, async (req) => {
    const user = req.user;
    if (!user) throw AppError.of(401, 'INVALID_TOKEN');
    const { id } = habitIdParamsSchema.parse(req.params);
    await deleteHabit(user.id, id);
    return { ok: true };
  });
}
