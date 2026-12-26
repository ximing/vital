import { readFile } from 'node:fs/promises';
import { importPKCS8, SignJWT } from 'jose';
import { z } from 'zod';
import { config } from '../config.js';
import type { HuaweiSendResult, sendHuaweiPush } from './huawei-push.js';

type Message = Parameters<typeof sendHuaweiPush>[0];
const accountSchema = z.object({
  project_id: z.string().regex(/^\d+$/),
  key_id: z.string().min(1),
  sub_account: z.string().min(1),
  private_key: z.string().min(1),
});

export function harmonyPushConfigured(): boolean {
  return Boolean(config.HARMONY_PUSH_ACCOUNT_FILE);
}

export function harmonyMessage(input: Message) {
  const { target, token, title, body } = input;
  const uri = target.kind === 'today' ? 'vital://today' : `vital://${target.kind}/${target.id}`;
  return {
    payload: {
      notification: {
        // Only user-scheduled tasks (including calendar tasks) qualify for WORK.
        // Insights, digests and personal day counters keep the default category.
        category: target.kind === 'task' ? 'WORK' : 'MARKETING',
        title,
        body,
        clickAction: { actionType: 1, uri },
      },
    },
    target: { token: [token] },
  };
}

// Huawei v3 accepts the signed assertion directly. Android's OAuth credentials are separate.
export async function harmonyAuthorization(account: unknown, now: number, expectedProject?: string) {
  const key = accountSchema.parse(account);
  if (expectedProject && key.project_id !== expectedProject) {
    throw new Error('HarmonyOS push credential does not match the configured project');
  }
  const privateKey = await importPKCS8(key.private_key, 'PS256');
  const jwt = await new SignJWT({})
    .setProtectedHeader({ kid: key.key_id, typ: 'JWT', alg: 'PS256' })
    .setAudience('https://oauth-login.cloud.huawei.com/oauth2/v3/token')
    .setIssuer(key.sub_account)
    .setIssuedAt(now)
    .setExpirationTime(now + 3600)
    .sign(privateKey);
  return {
    url: `https://push-api.cloud.huawei.com/v3/${key.project_id}/messages:send`,
    headers: { Authorization: 'Bearer ' + jwt, 'push-type': '0', 'content-type': 'application/json' },
  };
}

export function harmonyResult(status: number, data: unknown): HuaweiSendResult {
  const code = typeof data === 'object' && data !== null && 'code' in data ? String(data.code) : '';
  if (status === 200 && code === '80000000') return { ok: true };
  const invalidToken = code === '80300007';
  // Don't log response bodies. Some failures echo the target push token.
  const label = /^\d{8}$/.test(code) ? code : String(status);
  return { ok: false, invalidToken, permanent: invalidToken || code === '80100003', error: '鸿蒙推送失败 ' + label };
}

export async function sendHarmonyPush(input: Message): Promise<HuaweiSendResult> {
  try {
    const file = config.HARMONY_PUSH_ACCOUNT_FILE;
    if (!file) throw new Error('missing configuration');
    const account: unknown = JSON.parse(await readFile(file, 'utf8'));
    const { url, headers } = await harmonyAuthorization(
      account,
      Math.floor(Date.now() / 1000),
      config.HARMONY_PUSH_PROJECT_ID,
    );
    const { request } = await import('undici');
    const res = await request(url, {
      method: 'POST',
      headers,
      body: JSON.stringify(harmonyMessage(input)),
      signal: AbortSignal.timeout(10_000),
    });
    return harmonyResult(res.statusCode, await res.body.json());
  } catch {
    return { ok: false, permanent: false, invalidToken: false, error: '请检查鸿蒙推送凭据与网络' };
  }
}
