import { fileIo as fs } from '@kit.CoreFileKit'
import { util } from '@kit.ArkTS'

// Never expose a half-written JSON document to another reader or process.
export function replaceText(path: string, value: string): void {
  const temp = path + '.' + util.generateRandomUUID(true)
  try {
    const output = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY)
    try {
      const bytes = new util.TextEncoder().encodeInto(value)
      if (fs.writeSync(output.fd, bytes.buffer) !== bytes.byteLength) throw new Error('本地写入不完整')
    } finally {
      fs.closeSync(output)
    }
    fs.renameSync(temp, path)
  } catch (e) {
    removeFile(temp)
    throw e as Error
  }
}

// Keep the last generation check and the rename in one JS turn. The file
// descriptor and all potentially large writes are handled asynchronously.
export async function replaceDraft(path: string, chunks: Uint8Array[], current: () => boolean): Promise<void> {
  const temp = path + '.' + util.generateRandomUUID(true)
  try {
    const output = await fs.open(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY)
    try {
      for (const bytes of chunks) {
        if (!current()) break
        const written = await fs.write(output.fd, bytes.buffer)
        if (written !== bytes.byteLength) throw new Error('本地写入不完整')
      }
    } finally {
      await fs.close(output)
    }
    if (current()) fs.renameSync(temp, path)
    else removeFile(temp)
  } catch (e) {
    removeFile(temp)
    throw e as Error
  }
}

export function readText(path: string): string {
  try { return fs.readTextSync(path) } catch { return '' }
}

export function removeFile(path: string): void {
  try { fs.unlinkSync(path) } catch {}
}
