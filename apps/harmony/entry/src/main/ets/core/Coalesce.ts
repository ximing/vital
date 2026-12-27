/** Run async work one at a time. A call arriving mid-flight is coalesced and runs once more after. */
export type CoalescedWork = () => Promise<void>
export type CoalescedRunner = (work: CoalescedWork) => Promise<void>

export function createCoalescedRunner(): CoalescedRunner {
  let current: Promise<void> | null = null
  let again: boolean = false
  let latest: CoalescedWork = async (): Promise<void> => {}

  const run: CoalescedRunner = (work: CoalescedWork): Promise<void> => {
    latest = work
    if (current) {
      again = true
      return current
    }
    const job: Promise<void> = (async (): Promise<void> => {
      const scheduled = latest
      try {
        await scheduled()
      } finally {
        current = null
        if (again) {
          again = false
          await run(latest)
        }
      }
    })()
    current = job
    return job
  }

  return run
}
