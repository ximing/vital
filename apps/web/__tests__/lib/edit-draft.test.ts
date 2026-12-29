import { beforeEach, expect, it } from 'vitest';
import { draftKey, readDraft, settleDraft, writeDraft } from '@/lib/edit-draft';

const key = draftKey('a', 'report', 'doc');
const one = { body: 'A', title: 't', base: '1' };
const two = { ...one, body: 'B' };
beforeEach(() => localStorage.clear());

it('isolates owners, document ids and types; ignores corrupt or anonymous drafts', () => {
  expect(writeDraft(key, one)).toBe(true);
  expect(readDraft(draftKey('b', 'report', 'doc'))).toBeNull();
  expect(readDraft(draftKey('a', 'notes', 'doc'))).toBeNull();
  expect(readDraft(draftKey('a', 'report', 'other'))).toBeNull();
  expect(writeDraft(draftKey(undefined, 'notes', 'abc'), two)).toBe(false);
  localStorage.setItem(key, 'invalid');
  expect(readDraft(key)).toBeNull();
});
it('does not erase a newer draft on a late save or delayed rebase', () => {
  writeDraft(key, one);
  writeDraft(key, two);
  settleDraft(key, one);
  settleDraft(key, one, { ...one, base: '2' });
  expect(readDraft(key)).toEqual(two);
  settleDraft(key, two);
  expect(readDraft(key)).toBeNull();
});
