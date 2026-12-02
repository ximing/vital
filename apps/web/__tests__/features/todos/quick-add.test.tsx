import type { List } from '@vital/dto';
import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { t } from '@/copy';
import { QuickAdd } from '../../../src/features/todos/QuickAdd';
import { resetTodosUi } from '../../../src/features/todos/todos-ui.service';
import { RabRoot } from '../../helpers/rab-root';

const inbox = { id: 'inbox-1', kind: 'inbox', name: '收集箱' } as List;

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((done, fail) => {
    resolve = done;
    reject = fail;
  });
  return { promise, resolve, reject };
}

function renderQuickAdd(onSubmit: () => Promise<void>, intent = false) {
  render(
    <RabRoot>
      <QuickAdd
        variant="row"
        onSubmit={onSubmit}
        listName="今天"
        lists={[inbox]}
        defaultListId={inbox.id}
        zone="Asia/Shanghai"
        weekStartsOn={1}
        intent={intent}
      />
    </RabRoot>,
  );
  return screen.getByLabelText(t.todos.quickAddPlaceholder);
}

afterEach(() => {
  resetTodosUi();
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

describe('QuickAdd row', () => {
  it.each(['resolves', 'rejects'] as const)('restores focus after a submit %s', async (outcome) => {
    const pending = deferred<void>();
    const onSubmit = vi.fn(() => pending.promise);
    const user = userEvent.setup();
    const input = renderQuickAdd(onSubmit);

    await user.type(input, '买牛奶{Enter}');
    await waitFor(() => expect(onSubmit).toHaveBeenCalledTimes(1));
    expect(input).toBeDisabled();
    (input as HTMLElement).blur();

    await act(async () => {
      if (outcome === 'resolves') pending.resolve();
      else pending.reject(new Error('network'));
      await pending.promise.catch(() => undefined);
    });

    await waitFor(() => expect(input).toBeEnabled());
    await waitFor(() => expect(input).toHaveFocus());
    if (outcome === 'resolves') expect(input).toHaveValue('');
    else expect(input).toHaveValue('买牛奶');
  });

  it('keeps a stable status in reduced-motion mode and still reports a slow request', async () => {
    vi.useFakeTimers();
    vi.stubGlobal('matchMedia', (query: string) => ({
      matches: query === '(prefers-reduced-motion: reduce)',
      media: query,
      addEventListener: vi.fn(),
      removeEventListener: vi.fn(),
    }));
    const pending = deferred<void>();
    const onSubmit = vi.fn(() => pending.promise);
    const input = renderQuickAdd(onSubmit, true);

    fireEvent.change(input, { target: { value: '明天下午三点开会' } });
    fireEvent.submit(input.closest('form')!);
    expect(onSubmit).toHaveBeenCalledTimes(1);
    expect(screen.getByRole('status')).toHaveTextContent(t.todos.interpreting);

    act(() => vi.advanceTimersByTime(1200));
    expect(screen.getByRole('status')).toHaveTextContent(t.todos.interpreting);

    act(() => vi.advanceTimersByTime(8000));
    expect(screen.getByRole('status')).toHaveTextContent(t.todos.creatingWait);

    await act(async () => {
      pending.resolve();
      await pending.promise;
    });
  });
});
