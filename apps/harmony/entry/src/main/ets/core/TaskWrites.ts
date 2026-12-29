import type { Obj } from './Json'

export class TaskWritesStore {
  private overlays: Map<string, Obj> = new Map()
  private queues: Map<string, Promise<void>> = new Map()
  private pendingCounts: Map<string, number> = new Map()
  private listeners: Set<(id: string) => void> = new Set()
  private epoch: number = 0

  overlay(task: Obj): Obj {
    const id = typeof task.id === 'string' ? task.id : ''
    if (!id) return task
    const patch = this.overlays.get(id)
    if (!patch) return task
    const merged: Obj = {}
    for (const key of Object.keys(task)) merged[key] = task[key]
    for (const key of Object.keys(patch)) merged[key] = patch[key]
    return merged
  }

  applyLocal(id: string, patch: Obj): void {
    if (!id) return
    const next: Obj = {}
    const existing = this.overlays.get(id)
    if (existing) {
      for (const key of Object.keys(existing)) next[key] = existing[key]
    }
    for (const key of Object.keys(patch)) next[key] = patch[key]
    this.overlays.set(id, next)
    this.notify(id)
  }

  clearLocal(id: string): void {
    if (!id) return
    this.overlays.delete(id)
    this.notify(id)
  }

  hasPending(id: string): boolean {
    if (!id) return false
    return (this.pendingCounts.get(id) ?? 0) > 0
  }

  enqueue(id: string, work: () => Promise<void>): Promise<void> {
    if (!id) return work()
    const myEpoch = this.epoch
    this.pendingCounts.set(id, (this.pendingCounts.get(id) ?? 0) + 1)
    const prev = this.queues.get(id) ?? Promise.resolve()
    let tail: Promise<void> | undefined = undefined
    const run: Promise<void> = prev.catch(() => {}).then(async (): Promise<void> => {
      if (this.epoch !== myEpoch) return
      try {
        await work()
      } finally {
        if (this.epoch === myEpoch) {
          const remaining = (this.pendingCounts.get(id) ?? 1) - 1
          if (remaining <= 0) {
            this.pendingCounts.delete(id)
            if (tail && this.queues.get(id) === tail) {
              this.queues.delete(id)
            }
          } else {
            this.pendingCounts.set(id, remaining)
          }
        }
      }
    })
    tail = run.catch(() => {})
    this.queues.set(id, tail)
    return run
  }

  subscribe(listener: (id: string) => void): () => void {
    this.listeners.add(listener)
    return () => {
      this.listeners.delete(listener)
    }
  }

  reset(): void {
    this.epoch++
    this.overlays.clear()
    this.pendingCounts.clear()
    this.queues.clear()
    this.notify()
  }

  private notify(id: string = ''): void {
    this.listeners.forEach((listener: (id: string) => void) => {
      try {
        listener(id)
      } catch {}
    })
  }
}

export const taskWrites = new TaskWritesStore()
