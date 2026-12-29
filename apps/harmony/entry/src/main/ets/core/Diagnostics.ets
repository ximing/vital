import { hiAppEvent } from '@kit.PerformanceAnalysisKit'
import { vLog } from './Log'

let watching = false
const watcher: hiAppEvent.Watcher = {
  name: 'vital_health',
  appEventFilters: [{
    domain: hiAppEvent.domain.OS,
    names: [hiAppEvent.event.APP_CRASH, hiAppEvent.event.APP_FREEZE, hiAppEvent.event.APP_LAUNCH,
      hiAppEvent.event.SCROLL_JANK, hiAppEvent.event.MAIN_THREAD_JANK]
  }],
  onReceive: (domain: string, groups: hiAppEvent.AppEventGroup[]): void => {
    if (!watching || domain !== hiAppEvent.domain.OS) return
    // System payloads can contain stack traces, paths and user content.
    for (const group of groups) {
      vLog.info('Health', group.name + ' count=' + group.appEventInfos.length)
    }
  }
}

export function startDiagnostics(): void {
  if (watching) return
  try {
    hiAppEvent.addWatcher(watcher)
    watching = true
  } catch {
    vLog.warn('Health', 'event subscription unavailable')
  }
}

export function stopDiagnostics(): void {
  if (!watching) return
  watching = false
  try { hiAppEvent.removeWatcher(watcher) } catch { vLog.warn('Health', 'unsubscribe failed') }
}
