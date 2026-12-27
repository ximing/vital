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

// The store app and the Mate 80 test app belong to different Huawei projects.
// A token from the other project comes back as 80300007, so the extra accounts are tried next.
export function harmonyAccountOrder(primary: string | undefined, extra: string | undefined): string[] {
  if (!primary) return [];
  const more = (extra ?? '').split(',').map((item) => item.trim()).filter(Boolean);
  return [primary, ...more.filter((file) => file !== primary)];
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

async function postHarmony(
  file: string,
  input: Message,
  expectedProject: string | undefined,
): Promise<HuaweiSendResult> {
  const account: unknown = JSON.parse(await readFile(file, 'utf8'));
  const { url, headers } = await harmonyAuthorization(account, Math.floor(Date.now() / 1000), expectedProject);
  const { request } = await import('undici');
  const res = await request(url, {
    method: 'POST',
    headers,
    body: JSON.stringify(harmonyMessage(input)),
    signal: AbortSignal.timeout(10_000),
  });
  return harmonyResult(res.statusCode, await res.body.json());
}

export async function sendHarmonyPush(input: Message): Promise<HuaweiSendResult> {
  const files = harmonyAccountOrder(config.HARMONY_PUSH_ACCOUNT_FILE, config.HARMONY_PUSH_EXTRA_ACCOUNT_FILES);
  if (!files.length) return { ok: false, permanent: false, invalidToken: false, error: '请检查鸿蒙推送凭据与网络' };
  let result: HuaweiSendResult = { ok: false, permanent: false, invalidToken: false, error: '请检查鸿蒙推送凭据与网络' };
  for (let index = 0; index < files.length; index += 1) {
    const file = files[index];
    if (!file) continue;
    try {
      result = await postHarmony(file, input, index === 0 ? config.HARMONY_PUSH_PROJECT_ID : undefined);
    } catch {
      return { ok: false, permanent: false, invalidToken: false, error: '请检查鸿蒙推送凭据与网络' };
    }
    // 80300007 means this project does not own the token, or the token is gone.
    // Another project's account may still accept it. Any other failure stops here.
    if (result.ok || !result.invalidToken) return result;
  }
  return result;
}
