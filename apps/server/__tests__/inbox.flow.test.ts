import { createHash } from 'node:crypto';
import { INBOX_JSON_BODY_LIMIT_BYTES } from '@vital/dto';
import { eq } from 'drizzle-orm';
import type { FastifyInstance } from 'fastify';
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { buildFastify } from '../src/app.js';
import { db, getDb, setDb } from '../src/db/index.js';
import {
  attachments,
  entityLinks,
  inboxIdempotencyResponses,
  inboxItems,
  tasks,
} from '../src/db/schema.js';
import { setExtractTransport, type ExtractTransport } from '../src/extract/fetch.js';
import { extractSemaphore } from '../src/extract/semaphore.js';
import { EXTRACT_TIMEOUT_MS } from '../src/extract/ssrf.js';
import { canonicalizeUrl } from '../src/inbox/canonical.js';
import { setStorageAdapter } from '../src/storage/factory.js';
import { resetDb } from './helpers/db.js';
import { injectJson } from './helpers/http.js';
import { inboxId, registerUser } from './helpers/session.js';
import { installMockStorage, type MockStorage } from './helpers/storage.js';

let app: FastifyInstance;
let storage: MockStorage;

function keyFor(url: string): string {
  return createHash('sha256').update(canonicalizeUrl(url), 'utf8').digest('hex');
}

const articleHtml = `<!doctype html><html><head><title>Hello Article</title></head>
<body><article><h1>Hello Article</h1>
<p>Readable body about later reading with enough text for the parser to keep the article.</p>
<p>A second paragraph so Readability treats this as a real document instead of a stub.</p>
</article></body></html>`;

function mockPublicHtml(html = articleHtml): ExtractTransport {
  return {
    lookup: () => Promise.resolve({ address: '1.1.1.1', family: 4 }),
    request: () =>
      Promise.resolve({
        statusCode: 200,
        location: undefined,
        contentType: 'text/html; charset=utf-8',
        body: Buffer.from(html, 'utf8'),
      }),
  };
}

beforeAll(async () => {
  app = await buildFastify();
});

beforeEach(async () => {
  await resetDb();
  storage = installMockStorage();
  setExtractTransport(mockPublicHtml());
});

afterEach(() => {
  setStorageAdapter(null);
  setExtractTransport(null);
});

afterAll(async () => {
  await app.close();
});

async function readyImage(token: string, size = 1024): Promise<string> {
  const init = await injectJson(app, {
    method: 'POST',
    url: '/api/v1/uploads',
    token,
    payload: { mime: 'image/jpeg', size },
  });
  expect(init.statusCode).toBe(201);
  const { id, totalParts } = init.json();
  storage.headObject.mockResolvedValue({
    size,
    contentType: 'image/jpeg',
    lastModified: new Date(),
  });
  const complete = await injectJson(app, {
    method: 'POST',
    url: `/api/v1/uploads/${id}/complete`,
    token,
    payload: {
      parts: Array.from({ length: totalParts }, (_, i) => ({ partNumber: i + 1, etag: `"e${i + 1}"` })),
    },
  });
  expect(complete.statusCode).toBe(200);
  return id;
}

describe('inbox', () => {
  it('manual create is 201 persist; extract is 200 preview not stored', async () => {
    const alice = await registerUser(app);
    const extracted = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox/extract',
      token: alice.token,
      payload: { url: 'https://news.example.com/a' },
    });
    expect(extracted.statusCode).toBe(200);
    const preview = extracted.json();
    expect(preview.id).toBeUndefined();
    expect(preview.createdAt).toBeUndefined();
    expect(preview.title).toBeTruthy();
    expect(preview.contentJson).toBeTruthy();
    expect(preview.canonicalUrl).toBe('https://news.example.com/a');

    const listed = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/inbox',
      token: alice.token,
    });
    expect(listed.statusCode).toBe(200);
    expect(listed.json().items).toEqual([]);

    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: {
        title: preview.title,
        originalUrl: 'https://news.example.com/a',
        contentJson: preview.contentJson,
        extractedText: preview.extractedText,
        source: 'web',
      },
    });
    expect(created.statusCode).toBe(201);
    expect(created.json().id).toBeTruthy();
    expect(created.json().contentJson).toBeTruthy();
    const get = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/inbox/${created.json().id}`,
      token: alice.token,
    });
    expect(get.statusCode).toBe(200);
    expect(get.json().contentJson).toBeTruthy();
    const listedAfter = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/inbox',
      token: alice.token,
    });
    expect(listedAfter.statusCode).toBe(200);
    expect(listedAfter.json().items[0].contentJson).toBeNull();
    expect(listedAfter.json().items[0].extractedText).toBeNull();
    expect(listedAfter.json().items[0].title).toBe(created.json().title);
  });

  it('saving the same URL after delete creates a new item', async () => {
    const alice = await registerUser(app);
    const url = 'https://News.Example.com/again';
    const key = keyFor(url);
    const first = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      headers: { 'idempotency-key': key },
      payload: { title: 'First', originalUrl: url, source: 'extension' },
    });
    expect(first.statusCode).toBe(201);
    const del = await injectJson(app, {
      method: 'DELETE',
      url: `/api/v1/inbox/${first.json().id}`,
      token: alice.token,
    });
    expect(del.statusCode).toBe(204);
    const second = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      headers: { 'idempotency-key': key },
      payload: { title: 'Second', originalUrl: url, source: 'extension' },
    });
    expect(second.statusCode).toBe(201);
    expect(second.json().id).not.toBe(first.json().id);
    expect(second.json().title).toBe('Second');
  });

  it('legacy extractedHtml (extension ≤0.2.0) is converted to a structured doc', async () => {
    const alice = await registerUser(app);
    const url = 'https://news.example.com/legacy-html';
    const res = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      headers: { 'idempotency-key': keyFor(url) },
      payload: {
        title: 'Legacy',
        originalUrl: url,
        source: 'extension',
        extractedText: '标题\n正文第一段',
        extractedHtml:
          '<h2>标题</h2><p>正文第一段</p><img src="https://img.example.com/a.png"><ul><li>要点一</li></ul>',
      },
    });
    expect(res.statusCode).toBe(201);
    const doc = res.json().contentJson;
    expect(doc).toBeTruthy();
    const types = doc.content.map((block: { type: string }) => block.type);
    expect(types).toEqual(['heading', 'paragraph', 'image', 'bulletList']);
  });

  it('stores markdown as a TipTap doc and serves it back as markdown', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: {
        title: '笔记',
        source: 'manual',
        markdown: '## 标题\n\n正文 **粗**\n\n- 要点',
      },
    });
    expect(created.statusCode).toBe(201);
    const doc = created.json().contentJson;
    expect(doc.content.map((block: { type: string }) => block.type)).toEqual([
      'heading',
      'paragraph',
      'bulletList',
    ]);
    expect(created.json().extractedText).toContain('标题');
    const md = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/inbox/${created.json().id}/markdown`,
      token: alice.token,
    });
    expect(md.statusCode).toBe(200);
    expect(md.json().markdown).toContain('## 标题');
    expect(md.json().markdown).toContain('要点');
  });

  it('patch markdown replaces the stored doc', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: '草稿', markdown: '# 旧' },
    });
    const patched = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/inbox/${created.json().id}`,
      token: alice.token,
      payload: { markdown: '# 新标题\n\n新正文' },
    });
    expect(patched.statusCode).toBe(200);
    expect(patched.json().contentJson.content[0]).toMatchObject({
      type: 'heading',
      attrs: { level: 1 },
    });
    expect(patched.json().extractedText).toContain('新标题');
  });

  it.each([{ markdown: '' }, { markdown: '', extractedText: null, contentJson: null }])(
    'clears explicitly emptied markdown without resurrecting prior text (%j)',
    async (payload) => {
      const { token } = await registerUser(app);
      const created = await injectJson(app, {
        method: 'POST',
        url: '/api/v1/inbox',
        token,
        payload: { title: '草稿', markdown: '# 旧正文' },
      });
      const url = `/api/v1/inbox/${created.json().id}`;
      const renamed = await injectJson(app, {
        method: 'PATCH',
        url,
        token,
        payload: { title: '新标题' },
      });
      expect(renamed.json().extractedText).toContain('旧正文');
      const cleared = await injectJson(app, { method: 'PATCH', url, token, payload });
      expect(cleared.statusCode).toBe(200);
      expect(cleared.json()).toMatchObject({ contentJson: null, extractedText: null });
      const markdown = await injectJson(app, { method: 'GET', url: `${url}/markdown`, token });
      expect(markdown.json().markdown).toBe('');
    },
  );

  it('forever canonical URL idempotency returns stored response', async () => {
    const alice = await registerUser(app);
    const url = 'https://News.Example.com/path/?utm_source=x#frag';
    const key = keyFor(url);
    const first = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      headers: { 'idempotency-key': key },
      payload: { title: 'First', originalUrl: url, source: 'extension' },
    });
    expect(first.statusCode).toBe(201);
    const id = first.json().id as string;
    const second = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      headers: { 'idempotency-key': key },
      payload: { title: 'Second should not persist', originalUrl: url, source: 'extension' },
    });
    expect(second.statusCode).toBe(200);
    expect(second.json().id).toBe(id);
    expect(second.json().title).toBe('First');
    const rows = await db.select().from(inboxItems).where(eq(inboxItems.userId, alice.id));
    expect(rows).toHaveLength(1);
    const [snap] = await db
      .select()
      .from(inboxIdempotencyResponses)
      .where(eq(inboxIdempotencyResponses.inboxItemId, id));
    expect(snap?.response).toMatchObject({ status: 201, body: { id, title: 'First' } });
  });

  it('list and sync payloads omit the idempotency snapshot', async () => {
    const alice = await registerUser(app);
    const url = 'https://example.com/idem-snap';
    const key = keyFor(url);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      headers: { 'idempotency-key': key },
      payload: {
        title: 'Snap',
        originalUrl: url,
        extractedText: 'body-for-snapshot '.repeat(20),
        source: 'extension',
      },
    });
    expect(created.statusCode).toBe(201);
    const id = created.json().id as string;
    const [snap] = await db
      .select()
      .from(inboxIdempotencyResponses)
      .where(eq(inboxIdempotencyResponses.inboxItemId, id));
    expect(snap?.response).toMatchObject({ status: 201 });

    const listed = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/inbox',
      token: alice.token,
    });
    expect(listed.statusCode).toBe(200);
    const listItem = listed.json().items[0] as Record<string, unknown>;
    expect(listItem.id).toBe(id);
    expect(listItem).not.toHaveProperty('idempotencyResponse');
    expect(listItem).not.toHaveProperty('idempotency_response');

    const sync = await injectJson(app, {
      method: 'GET',
      url: '/api/v1/sync/changes?since=1970-01-01T00:00:00.000Z',
      token: alice.token,
    });
    expect(sync.statusCode).toBe(200);
    const syncItem = (sync.json().inbox as Record<string, unknown>[]).find((row) => row.id === id);
    expect(syncItem).toBeTruthy();
    expect(syncItem).not.toHaveProperty('idempotencyResponse');
    expect(syncItem).not.toHaveProperty('idempotency_response');
  });

  it('extension source without Idempotency-Key is 400', async () => {
    const alice = await registerUser(app);
    const res = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Sel', originalUrl: 'https://example.com/p', source: 'extension' },
    });
    expect(res.statusCode).toBe(400);
  });

  it('wechat collector create is 201 without Idempotency-Key', async () => {
    const alice = await registerUser(app);
    const res = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: '微信收藏', extractedText: '一段收藏', source: 'wechat' },
    });
    expect(res.statusCode).toBe(201);
    expect(res.json().source).toBe('wechat');
  });

  it('selection payload stores escaped html and source=extension', async () => {
    const alice = await registerUser(app);
    const page = 'https://example.com/article';
    const selection = 'A quoted passage from the page';
    const res = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      headers: { 'idempotency-key': keyFor(page) },
      payload: {
        title: selection.slice(0, 80),
        extractedText: selection,
        originalUrl: page,
        source: 'extension',
      },
    });
    expect(res.statusCode).toBe(201);
    expect(res.json().source).toBe('extension');
    expect(res.json().extractedText).toBe(selection);
    expect(JSON.stringify(res.json().contentJson)).toContain(selection);
  });

  it('other user GET is 404 INBOX_NOT_FOUND', async () => {
    const alice = await registerUser(app);
    const bob = await registerUser(app, 'bob');
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Secret' },
    });
    const res = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/inbox/${created.json().id}`,
      token: bob.token,
    });
    expect(res.statusCode).toBe(404);
    expect(res.json().error.code).toBe('INBOX_NOT_FOUND');
  });

  it('PATCH assets binds tmp images onto the inbox item', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'With pics', originalUrl: 'https://example.com/pics' },
    });
    const inbox = created.json().id as string;
    const attId = await readyImage(alice.token);
    const patched = await injectJson(app, {
      method: 'PATCH',
      url: `/api/v1/inbox/${inbox}/assets`,
      token: alice.token,
      payload: {
        assets: [{ attachmentId: attId, originalSrc: 'https://example.com/x.jpg', sortOrder: 0 }],
      },
    });
    expect(patched.statusCode).toBe(200);
    expect(patched.json().assets).toHaveLength(1);
    expect(patched.json().assets[0].attachmentId).toBe(attId);
    const [row] = await db.select().from(attachments).where(eq(attachments.id, attId));
    expect(row?.ownerType).toBe('inbox');
    expect(row?.ownerId).toBe(inbox);
    expect(row?.s3Key).toBe(`inbox/${alice.id}/${inbox}/${attId}.jpeg`);
  });

  it('bind ownerType=inbox copies tmp key', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Bind me' },
    });
    const attId = await readyImage(alice.token);
    const bind = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/uploads/${attId}/bind`,
      token: alice.token,
      payload: { ownerType: 'inbox', ownerId: created.json().id },
    });
    expect(bind.statusCode).toBe(200);
    expect(bind.json().ownerType).toBe('inbox');
  });

  it('tags an article, filters the list, and copies tags onto convert', async () => {
    const alice = await registerUser(app);
    const tag = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/tags',
      token: alice.token,
      payload: { name: '工作' },
    });
    expect(tag.statusCode).toBe(201);
    const tagged = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Tagged', tagIds: [tag.json().id] },
    });
    expect(tagged.statusCode).toBe(201);
    expect(tagged.json().tagIds).toEqual([tag.json().id]);
    await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Plain' },
    });
    const listed = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/inbox?tagId=${tag.json().id}`,
      token: alice.token,
    });
    expect(listed.json().items.map((item: { title: string }) => item.title)).toEqual(['Tagged']);
    const convert = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/inbox/${tagged.json().id}/convert`,
      token: alice.token,
      payload: {},
    });
    expect(convert.statusCode).toBe(201);
    expect(convert.json().task.tagIds).toEqual([tag.json().id]);
  });

  it('convert writes two entity_links and a task', async () => {
    const alice = await registerUser(app);
    const list = await inboxId(app, alice.token);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Turn into task', originalUrl: 'https://example.com/t' },
    });
    const convert = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/inbox/${created.json().id}/convert`,
      token: alice.token,
      payload: {},
    });
    expect(convert.statusCode).toBe(201);
    expect(convert.json().task.title).toBe('Turn into task');
    expect(convert.json().task.listId).toBe(list);
    expect(convert.json().inbox.status).toBe('converted');
    expect(convert.json().inbox.convertedTaskId).toBe(convert.json().task.id);
    const links = await db.select().from(entityLinks).where(eq(entityLinks.userId, alice.id));
    expect(links).toHaveLength(2);
    const roles = links.map((l) => `${l.fromType}->${l.toType}:${l.role}`).sort();
    expect(roles).toEqual(['inbox->task:converted_from', 'task->inbox:converted_from']);
  });

  it('convert is idempotent when convertedTaskId already points at a task', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Once' },
    });
    const first = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/inbox/${created.json().id}/convert`,
      token: alice.token,
      payload: {},
    });
    expect(first.statusCode).toBe(201);
    const second = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/inbox/${created.json().id}/convert`,
      token: alice.token,
      payload: {},
    });
    expect(second.statusCode).toBe(200);
    expect(second.json().task.id).toBe(first.json().task.id);
    const leftover = await db.select().from(tasks).where(eq(tasks.userId, alice.id));
    expect(leftover).toHaveLength(1);
  });

  it('rolls back the task when entity_links insert fails', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Will fail' },
    });
    expect(created.statusCode).toBe(201);

    const real = getDb();
    const origTransaction = real.transaction.bind(real);
    setDb(
      new Proxy(real, {
        get(target, prop, receiver) {
          if (prop === 'transaction') {
            return (fn: Parameters<typeof real.transaction>[0]) =>
              origTransaction(async (tx) => {
                const insert = tx.insert.bind(tx);
                Object.assign(tx, {
                  insert: (table: unknown) => {
                    if (table === entityLinks) {
                      throw new Error('entity_links insert failed');
                    }
                    return insert(table as never);
                  },
                });
                return fn(tx);
              });
          }
          const value = Reflect.get(target, prop, receiver) as unknown;
          if (typeof value === 'function') {
            return (value as (...args: unknown[]) => unknown).bind(target);
          }
          return value;
        },
      }) as typeof real,
    );

    try {
      const convert = await injectJson(app, {
        method: 'POST',
        url: `/api/v1/inbox/${created.json().id}/convert`,
        token: alice.token,
        payload: {},
      });
      expect(convert.statusCode).toBe(500);
      const leftover = await db.select().from(tasks).where(eq(tasks.userId, alice.id));
      expect(leftover).toHaveLength(0);
      const [item] = await db.select().from(inboxItems).where(eq(inboxItems.id, created.json().id));
      expect(item?.convertedTaskId).toBeNull();
      expect(item?.status).toBe('unread');
    } finally {
      setDb(null);
    }
  });

  it('completing converted task archives inbox only when convertArchiveOnComplete', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Archive?' },
    });
    const convert = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/inbox/${created.json().id}/convert`,
      token: alice.token,
      payload: {},
    });
    const complete = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${convert.json().task.id}/complete`,
      token: alice.token,
      payload: {},
    });
    expect(complete.statusCode).toBe(200);
    const still = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/inbox/${created.json().id}`,
      token: alice.token,
    });
    expect(still.json().status).toBe('converted');

    await injectJson(app, {
      method: 'PATCH',
      url: '/api/v1/auth/me',
      token: alice.token,
      payload: { convertArchiveOnComplete: true },
    });
    const created2 = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Archive me' },
    });
    const convert2 = await injectJson(app, {
      method: 'POST',
      url: `/api/v1/inbox/${created2.json().id}/convert`,
      token: alice.token,
      payload: {},
    });
    await injectJson(app, {
      method: 'POST',
      url: `/api/v1/tasks/${convert2.json().task.id}/complete`,
      token: alice.token,
      payload: {},
    });
    const archived = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/inbox/${created2.json().id}`,
      token: alice.token,
    });
    expect(archived.json().status).toBe('archived');
  });

  it('search type inbox finds CJK titles', async () => {
    const alice = await registerUser(app);
    await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: '稍后读牛奶' },
    });
    const res = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/search',
      token: alice.token,
      payload: { q: '牛奶', types: ['inbox'] },
    });
    expect(res.statusCode).toBe(200);
    const titles = (res.json().items as { type: string; inbox: { title: string } }[]).map(
      (h) => h.inbox.title,
    );
    expect(titles).toContain('稍后读牛奶');
    expect(res.json().items[0].type).toBe('inbox');
  });

  it('SSRF: extract of loopback/file is 400 and not persisted', async () => {
    const alice = await registerUser(app);
    for (const url of ['http://127.0.0.1/', 'http://localhost/', 'http://169.254.169.254/']) {
      const res = await injectJson(app, {
        method: 'POST',
        url: '/api/v1/inbox/extract',
        token: alice.token,
        payload: { url },
      });
      expect(res.statusCode).toBe(400);
    }
  });

  it('1.2MB extract preview POSTs back as persist 201', async () => {
    const alice = await registerUser(app);
    const doc = {
      type: 'doc',
      content: Array.from({ length: 13 }, () => ({
        type: 'paragraph',
        content: [{ type: 'text', text: 'x'.repeat(100_000) }],
      })),
    };
    const persist = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Long', contentJson: doc, source: 'web' },
    });
    expect(persist.statusCode).toBe(201);
    expect(JSON.stringify(persist.json().contentJson).length).toBeGreaterThan(1_000_000);
  });

  it('JSON over inbox bodyLimit is 413 VALIDATION_ERROR not 500', async () => {
    const alice = await registerUser(app);
    const res = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Huge', extractedText: 'x'.repeat(INBOX_JSON_BODY_LIMIT_BYTES) },
    });
    expect(res.statusCode).toBe(413);
    expect(res.json().error.code).toBe('VALIDATION_ERROR');
  });

  it(
    'hung DNS extract is 400 within the 10s cap and releases the semaphore',
    async () => {
      const alice = await registerUser(app);
      setExtractTransport({
        lookup: () => new Promise(() => undefined),
        request: () => Promise.reject(new Error('must not fetch after hung DNS')),
      });
      const started = Date.now();
      const res = await injectJson(app, {
        method: 'POST',
        url: '/api/v1/inbox/extract',
        token: alice.token,
        payload: { url: 'https://hang.example/article' },
      });
      expect(res.statusCode).toBe(400);
      expect(res.json().error.code).toBe('VALIDATION_ERROR');
      expect(Date.now() - started).toBeLessThan(EXTRACT_TIMEOUT_MS + 2000);
      expect(extractSemaphore.running).toBe(0);

      setExtractTransport(mockPublicHtml());
      const ok = await injectJson(app, {
        method: 'POST',
        url: '/api/v1/inbox/extract',
        token: alice.token,
        payload: { url: 'https://news.example.com/a' },
      });
      expect(ok.statusCode).toBe(200);
      expect(ok.json().title).toBeTruthy();
    },
    EXTRACT_TIMEOUT_MS + 15_000,
  );

  it('soft delete hides the item', async () => {
    const alice = await registerUser(app);
    const created = await injectJson(app, {
      method: 'POST',
      url: '/api/v1/inbox',
      token: alice.token,
      payload: { title: 'Gone' },
    });
    const del = await injectJson(app, {
      method: 'DELETE',
      url: `/api/v1/inbox/${created.json().id}`,
      token: alice.token,
    });
    expect(del.statusCode).toBe(204);
    const get = await injectJson(app, {
      method: 'GET',
      url: `/api/v1/inbox/${created.json().id}`,
      token: alice.token,
    });
    expect(get.statusCode).toBe(404);
  });
});
