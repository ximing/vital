import { exportPKCS8, generateKeyPair, jwtVerify } from 'jose';
import { describe, expect, it } from 'vitest';
import { registerPushDeviceInputSchema } from '@vital/dto';
import { harmonyAccountOrder, harmonyAuthorization, harmonyMessage, harmonyResult } from '../../src/notifications/harmony-push.js';

describe('HarmonyOS reminders', () => {
  it('keeps HarmonyOS devices distinct from Android and maps notification destinations', () => {
    for (const provider of ['huawei', 'harmony']) {
      expect(registerPushDeviceInputSchema.parse({ provider, token: 'test' }).provider).toBe(provider);
    }
    for (const kind of ['day', 'task', 'today'] as const) {
      const target = kind === 'today' ? { kind } : { kind, id: 'event' };
      const msg = harmonyMessage({ token: 'test', title: '提醒', body: '内容', target });
      expect(msg.target.token).toEqual(['test']);
      expect(msg.payload.notification.category).toBe(kind === 'task' ? 'WORK' : 'MARKETING');
      expect(msg.payload.notification.clickAction).toEqual({
        actionType: 1, uri: kind === 'today' ? 'vital://today' : `vital://${kind}/event`,
      });
    }
  });

  it('signs a short-lived credential for the configured project only', async () => {
    const { publicKey, privateKey } = await generateKeyPair('PS256', { extractable: true });
    const now = Math.floor(Date.now() / 1000);
    const auth = await harmonyAuthorization({
      project_id: '123', key_id: 'key', sub_account: 'test', private_key: await exportPKCS8(privateKey),
    }, now);
    expect(auth.url).toBe('https://push-api.cloud.huawei.com/v3/123/messages:send');
    expect(auth.headers['push-type']).toBe('0');
    const verified = await jwtVerify(auth.headers.Authorization.slice(7), publicKey, {
      audience: 'https://oauth-login.cloud.huawei.com/oauth2/v3/token', issuer: 'test', algorithms: ['PS256'],
    });
    expect(verified.protectedHeader.kid).toBe('key');
    expect(verified.payload.exp).toBe(now + 3600);
  });

  it('tries another Huawei project only after the store project rejects the token', () => {
    expect(harmonyAccountOrder('/store.json', '/test.json, /store.json')).toEqual(['/store.json', '/test.json']);
    expect(harmonyAccountOrder(undefined, '/test.json')).toEqual([]);
    expect(harmonyResult(200, { code: '80300007' })).toMatchObject({ ok: false, invalidToken: true });
    expect(harmonyResult(503, { code: '500' })).toMatchObject({ ok: false, invalidToken: false });
  });

  it('rejects mismatched credentials before attempting to sign or send', async () => {
    const other = { project_id: '222', key_id: 'k', sub_account: 'test', private_key: 'unused' };
    await expect(harmonyAuthorization(other, 1, '111')).rejects.toThrow('configured project');
  });

  it('keeps transient errors retryable without returning sensitive response data', () => {
    expect(harmonyResult(200, { code: '80000000' })).toEqual({ ok: true });
    expect(harmonyResult(200, { code: '80300007' })).toMatchObject({ invalidToken: true, permanent: true });
    const failure = harmonyResult(503, { msg: 'secret', code: 'secret' });
    expect(failure).toMatchObject({ permanent: false, invalidToken: false });
    expect(JSON.stringify(failure)).not.toContain('secret');
  });
});
