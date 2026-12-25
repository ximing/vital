// DTOs may contain explicit nulls and partial projections, e.g. sync omits article bodies.
export type Obj = Record<string, Object | null>

export function str(o: Obj, k: string, fallback: string = ''): string {
  const v = o[k]
  return typeof v === 'string' ? v : fallback
}

export function num(o: Obj, k: string, fallback: number = 0): number {
  const v = o[k]
  return typeof v === 'number' && Number.isFinite(v) ? v : fallback
}

export function flag(o: Obj, k: string, fallback: boolean = false): boolean {
  const v = o[k]
  return typeof v === 'boolean' ? v : fallback
}

export function obj(o: Obj, k: string): Obj {
  const v = o[k]
  return v !== null && typeof v === 'object' && !Array.isArray(v) ? v as Obj : {}
}

export function rows(o: Obj, k: string = 'items'): Obj[] {
  const v = o[k]
  if (!Array.isArray(v)) return []
  return (v as Obj[]).filter((item: Obj) => item !== null && typeof item === 'object' && !Array.isArray(item))
}

export function ymd(date: Date = new Date()): string {
  return date.getFullYear().toString() + '-' + String(date.getMonth() + 1).padStart(2, '0') + '-' +
    String(date.getDate()).padStart(2, '0')
}
