import { registerPushDeviceInputSchema, uuidSchema } from '@vital/dto';
import type { FastifyInstance } from 'fastify';
import { AppError } from '../errors.js';
import { requireAuth } from '../plugins/auth.js';
import { limitNotify } from '../plugins/rate-limit.js';
import { harmonyPushConfigured } from './harmony-push.js';
import { unregisterPushDevice, upsertPushDevice } from './push-devices.service.js';

export function registerPushRoutes(app: FastifyInstance): void {
  app.post(
    '/api/v1/push-devices',
    { preHandler: [requireAuth, limitNotify] },
    async (req, reply) => {
      const user = req.user;
      if (!user) throw AppError.of(401, 'INVALID_TOKEN');
      const input = registerPushDeviceInputSchema.parse(req.body);
      if (input.provider === 'harmony' && !harmonyPushConfigured()) {
        return reply.code(503).send({
          error: { code: 'PUSH_UNAVAILABLE', message: '服务端尚未配置鸿蒙推送' },
        });
      }
      const created = await upsertPushDevice(user.id, input.provider, input.token);
      return reply.code(201).send(created);
    },
  );

  app.delete<{ Params: { id: string } }>(
    '/api/v1/push-devices/:id',
    { preHandler: [requireAuth] },
    async (req) => {
      const user = req.user;
      if (!user) throw AppError.of(401, 'INVALID_TOKEN');
      const id = uuidSchema.parse(req.params.id).toLowerCase();
      await unregisterPushDevice(user.id, id);
      return { ok: true };
    },
  );
}
