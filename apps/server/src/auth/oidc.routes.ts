import { mobilePage, redeemMobile } from './oidc-mobile.js';
import { mobileAuthResponse } from './auth.service.js';
import { deviceInfoFrom } from './cookies.js';
import { limitLogin } from '../plugins/rate-limit.js';
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import { AppError } from '../errors.js';
import { requireAuth } from '../plugins/auth.js';
import {
  beginOidc,
  clearOidcCookie,
  completeOidcResult,
  oidcAccount,
  oidcFailureLocation,
  oidcStatus,
} from './oidc.service.js';

function returnQuery(query: unknown): string | undefined {
  if (typeof query !== 'object' || query === null || !('return' in query)) return undefined;
  const value = (query as { return?: unknown }).return;
  return typeof value === 'string' ? value : undefined;
}

export function registerOidcRoutes(app: FastifyInstance): void {
  app.get('/api/auth/oidc/status', () => oidcStatus());

  app.get('/api/auth/oidc/start', async (req, reply) => {
    try {
      const location = await beginOidc(req, reply, 'login', returnQuery(req.query));
      return await reply.redirect(location);
    } catch {
      clearOidcCookie(reply);
      return await reply.redirect(oidcFailureLocation('login', 'OIDC_UNAVAILABLE'));
    }
  });

  app.post('/api/v1/auth/oidc/mobile-exchange', { preHandler: [limitLogin] }, async (req, reply) => {
    reply.header('Cache-Control', 'no-store');
    const userId = oidcStatus().enabled ? redeemMobile(req.body) : undefined;
    if (!userId) throw AppError.of(401, 'INVALID_CREDENTIALS');
    return mobileAuthResponse(userId, deviceInfoFrom(req));
  });

  app.get('/api/auth/oidc/callback', async (req, reply) => {
    try {
      const { location, directMobile } = await completeOidcResult(req, reply);
      if (directMobile) {
        reply.header('Cache-Control', 'no-store');
        return await reply.redirect(location);
      }
      const page = mobilePage(location);
      if (page) return await reply.headers(page.headers).type('text/html; charset=utf-8').send(page.html);
      return await reply.redirect(location);
    } catch {
      clearOidcCookie(reply);
      return await reply.redirect(oidcFailureLocation('login', 'OIDC_UNAVAILABLE'));
    }
  });

  app.get('/api/v1/auth/oidc', { preHandler: [requireAuth] }, async (req: FastifyRequest) => {
    const user = req.user;
    if (!user) throw AppError.of(401, 'INVALID_TOKEN');
    return oidcAccount(user.id);
  });

  app.get('/api/v1/auth/oidc/bind/start', async (req: FastifyRequest, reply: FastifyReply) => {
    try {
      const location = await beginOidc(req, reply, 'bind', returnQuery(req.query));
      return await reply.redirect(location);
    } catch {
      clearOidcCookie(reply);
      return await reply.redirect(oidcFailureLocation('bind', 'OIDC_UNAVAILABLE'));
    }
  });
}
