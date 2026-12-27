import { hilog } from '@kit.PerformanceAnalysisKit'

const DOMAIN: number = 0x2026
const TAG: string = 'Vital'

function sanitize(value: string): string {
  return value
    .replace(/Bearer\s+[A-Za-z0-9._-]+/gi, 'Bearer [REDACTED]')
    .replace(/(token|password|secret|authorization)["']?\s*[:=]\s*["']?[^"',\s}]+/gi, '$1=[REDACTED]')
    .slice(0, 300)
}

function formatError(err?: Error | Object | null): string {
  if (!err) return ''
  if (err instanceof Error) return sanitize(err.name + ': ' + err.message)
  return sanitize(String(err))
}

class VitalLog {
  debug(scope: string, message: string): void {
    hilog.debug(DOMAIN, TAG, '[%{public}s] %{public}s', scope, sanitize(message))
  }

  info(scope: string, message: string): void {
    hilog.info(DOMAIN, TAG, '[%{public}s] %{public}s', scope, sanitize(message))
  }

  warn(scope: string, message: string, err?: Error | Object | null): void {
    const detail = formatError(err)
    if (detail) hilog.warn(DOMAIN, TAG, '[%{public}s] %{public}s (%{public}s)', scope, sanitize(message), detail)
    else hilog.warn(DOMAIN, TAG, '[%{public}s] %{public}s', scope, sanitize(message))
  }

  error(scope: string, message: string, err?: Error | Object | null): void {
    const detail = formatError(err)
    if (detail) hilog.error(DOMAIN, TAG, '[%{public}s] %{public}s (%{public}s)', scope, sanitize(message), detail)
    else hilog.error(DOMAIN, TAG, '[%{public}s] %{public}s', scope, sanitize(message))
  }
}

export const vLog = new VitalLog()
