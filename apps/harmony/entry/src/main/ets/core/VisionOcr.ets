import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { image } from '@kit.ImageKit'
import { textRecognition } from '@kit.CoreVisionKit'
import { vLog } from './Log'

const MAX_OCR_EDGE: number = 2560
const UNSUPPORTED_MESSAGE: string = '当前设备暂不支持端侧文字识别'

export class VisionOcrService {
  async pickAndRecognize(): Promise<string | null> {
    const picker = new photoAccessHelper.PhotoViewPicker()
    let uri = ''
    try {
      const selected = await picker.select({
        MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE,
        maxSelectNumber: 1
      })
      if (!selected.photoUris.length) return null
      uri = selected.photoUris[0]
    } catch (e) {
      vLog.warn('VisionOcr', 'PhotoViewPicker select failed', e as Error)
      throw new Error('无法打开相册，请重试')
    }

    let file: fs.File | undefined = undefined
    let source: image.ImageSource | undefined = undefined
    let pixelMap: image.PixelMap | undefined = undefined
    let initialized: boolean = false
    try {
      file = await fs.open(uri, fs.OpenMode.READ_ONLY)
      source = image.createImageSource(file.fd)
      const info = await source.getImageInfo()
      const width = info.size.width
      const height = info.size.height
      const maxEdge = Math.max(width, height)
      const decodeOptions: image.DecodingOptions = {
        editable: false,
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      }
      if (maxEdge > MAX_OCR_EDGE && width > 0 && height > 0) {
        const ratio = MAX_OCR_EDGE / maxEdge
        decodeOptions.desiredSize = {
          width: Math.max(1, Math.round(width * ratio)),
          height: Math.max(1, Math.round(height * ratio))
        }
      }
      pixelMap = await source.createPixelMap(decodeOptions)
      const ready = await textRecognition.init()
      if (!ready) {
        throw new Error('textRecognition.init returned false')
      }
      initialized = true
      const visionInfo: textRecognition.VisionInfo = { pixelMap: pixelMap }
      const config: textRecognition.TextRecognitionConfiguration = { isDirectionDetectionSupported: true }
      const res = await textRecognition.recognizeText(visionInfo, config)
      return (res?.value ?? '').trim()
    } catch (e) {
      vLog.warn('VisionOcr', 'pickAndRecognize failed', e as Error)
      throw new Error(UNSUPPORTED_MESSAGE)
    } finally {
      if (pixelMap) {
        try { await pixelMap.release() } catch {}
      }
      if (source) {
        try { await source.release() } catch {}
      }
      if (file) {
        try { await fs.close(file) } catch {}
      }
      if (initialized) {
        await textRecognition.release().catch((err: Error) => {
          vLog.warn('VisionOcr', 'textRecognition.release failed', err)
        })
      }
    }
  }
}

export const visionOcr = new VisionOcrService()
