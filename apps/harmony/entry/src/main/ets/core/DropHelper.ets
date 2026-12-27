import { unifiedDataChannel, uniformTypeDescriptor } from '@kit.ArkData'
import { SharedDraft, mergeSharedDrafts, parseSharedRecord } from './NativeBridge'
import { vLog } from './Log'

export const DROP_TYPES: Array<uniformTypeDescriptor.UniformDataType> = [
  uniformTypeDescriptor.UniformDataType.PLAIN_TEXT,
  uniformTypeDescriptor.UniformDataType.HYPERLINK
]

export function extractDrop(event: DragEvent): SharedDraft | null {
  try {
    const data = event.getData()
    if (!data) return null
    const records: Array<unifiedDataChannel.UnifiedRecord> = data.getRecords()
    if (!records || !records.length) return null

    const parsed: Array<SharedDraft | null> = []
    for (let i = 0; i < records.length; i++) {
      const record = records[i]
      if (!record) continue
      const type = record.getType()
      if (type === uniformTypeDescriptor.UniformDataType.HYPERLINK) {
        const link = record as unifiedDataChannel.Hyperlink
        const url = typeof link.url === 'string' ? link.url : ''
        const desc = typeof link.description === 'string' ? link.description : ''
        parsed.push(parseSharedRecord(uniformTypeDescriptor.UniformDataType.HYPERLINK, url, desc, ''))
      } else if (type === uniformTypeDescriptor.UniformDataType.PLAIN_TEXT) {
        const plain = record as unifiedDataChannel.PlainText
        const content = typeof plain.textContent === 'string' ? plain.textContent : ''
        const summary = typeof plain.abstract === 'string' ? plain.abstract : ''
        parsed.push(parseSharedRecord(uniformTypeDescriptor.UniformDataType.PLAIN_TEXT, content, summary, ''))
      }
    }
    return mergeSharedDrafts(parsed)
  } catch (e) {
    vLog.warn('DropHelper', 'extractDrop failed', e as Error)
    return null
  }
}
