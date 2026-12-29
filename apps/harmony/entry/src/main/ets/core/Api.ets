import { http } from '@kit.NetworkKit'
import { asset } from '@kit.AssetStoreKit'
import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { rcp } from '@kit.RemoteCommunicationKit'
import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { image } from '@kit.ImageKit'
import { Obj, str, num } from './Json'
import { vLog } from './Log'
import { ApiError, Session, Transport, Vault, parseResponse } from './Session'

export { ApiError }

export interface PickImageOptions {
  square?: boolean
  onProgress?: (pct: number) => void
  tag?: string
  resumeKey?: string
}

interface UploadResumeEntry {
  id: string
  owner: string
  size: number
  mime: string
  partSize: number
  totalParts: number
  uploadedParts: Record<number, string>
}

interface SharedCacheEntry {
  expiresAt: number
  value: Obj
}

interface UploadCancelToken {
  tag: string
  cancelled: boolean
  abortActive: () => void
}

export const origin: string = 'https://vital.aimo.plus'

export function apiOrigin(): string {
  try {
    const override = AppStorage.get<string>('vital.apiOrigin')
    if (typeof override === 'string') {
      const trimmed = override.trim().replace(/\/+$/, '')
      if (trimmed.startsWith('https://') || trimmed.startsWith('http://')) return trimmed
    }
  } catch {
    // AppStorage may be unavailable before UI context initialization.
  }
  return origin
}

class SecureStore implements Vault {
  private query(): asset.AssetMap {
    const map: asset.AssetMap = new Map()
    map.set(asset.Tag.ALIAS, new util.TextEncoder().encodeInto('vital.refresh.v1'))
    return map
  }

  read(): string {
    const map = this.query()
    map.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
    try {
      const found = asset.querySync(map)
      if (!found.length) return ''
      const bytes = found[0].get(asset.Tag.SECRET) as Uint8Array
      return util.TextDecoder.create('utf-8').decodeToString(bytes)
    } catch (e) {
      if ((e as BusinessError).code === asset.ErrorCode.NOT_FOUND) return ''
      vLog.warn('Api', 'SecureStore read failed', e as Error)
      throw new Error('暂时无法读取登录信息，请解锁后重试')
    }
  }

  write(token: string): void {
    const map = this.query()
    map.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(token))
    map.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_UNLOCKED)
    map.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE)
    try {
      asset.addSync(map)
    } catch (e) {
      vLog.error('Api', 'SecureStore write failed', e as Error)
      throw new Error('未能安全保存登录信息，请解锁后重试')
    }
  }

  clear(): void {
    try {
      asset.removeSync(this.query())
    } catch (e) {
      if ((e as BusinessError).code !== asset.ErrorCode.NOT_FOUND) {
        vLog.warn('Api', 'SecureStore clear failed', e as Error)
        throw new Error('未能清除登录信息')
      }
    }
  }
}

class SessionHolder {
  session: rcp.Session
  inFlight: number = 0
  retired: boolean = false

  constructor(session: rcp.Session) {
    this.session = session
  }
}

interface PendingTransfer {
  request: rcp.Request
  holder: SessionHolder
  tag: string
  cancelled: boolean
}

let currentHolder: SessionHolder | undefined = undefined
const pendingTransfers: Set<PendingTransfer> = new Set()
const pendingUploads: Set<UploadCancelToken> = new Set()

function acquireHolder(): SessionHolder {
  if (!currentHolder) {
    try {
      currentHolder = new SessionHolder(rcp.createSession())
    } catch (e) {
      vLog.error('Api', 'rcp.createSession failed', e as Error)
      throw new ApiError(0, 'NETWORK_ERROR', '无法连接 Vital，请检查网络后重试')
    }
  }
  currentHolder.inFlight++
  return currentHolder
}

function releaseHolder(holder: SessionHolder, failed: boolean): void {
  holder.inFlight = Math.max(0, holder.inFlight - 1)
  if (failed) {
    holder.retired = true
    if (currentHolder === holder) currentHolder = undefined
  }
  if (holder.retired && holder.inFlight === 0) {
    try {
      holder.session.close()
    } catch (e) {
      vLog.warn('Api', 'rcp.Session close failed', e as Error)
    }
  }
}

export function cancelPending(tag?: string): number {
  let cancelled = 0
  pendingTransfers.forEach((entry: PendingTransfer) => {
    if (tag && entry.tag !== tag && !entry.tag.startsWith(tag)) return
    entry.cancelled = true
    try {
      entry.holder.session.cancel(entry.request)
      cancelled++
    } catch (e) {
      vLog.warn('Api', 'rcp.Session cancel failed for ' + entry.tag, e as Error)
    }
  })
  pendingUploads.forEach((token: UploadCancelToken) => {
    if (tag && token.tag !== tag && !token.tag.startsWith(tag)) return
    if (!token.cancelled) {
      token.cancelled = true
      cancelled++
      try {
        token.abortActive()
      } catch (e) {
        vLog.warn('Api', 'upload cancel failed for ' + token.tag, e as Error)
      }
    }
  })
  return cancelled
}

async function send(method: string, path: string, token: string, body?: Obj, widget: boolean = false): Promise<Obj> {
  const headers: rcp.RequestHeaders = { 'accept': 'application/json' }
  if (token) headers.authorization = 'Bearer ' + token
  if (body !== undefined) headers['content-type'] = 'application/json'
  let holder: SessionHolder | undefined = undefined
  let entry: PendingTransfer | undefined = undefined
  let failed = false
  const cleanPath = path.split('?')[0]
  try {
    holder = acquireHolder()
    const request = new rcp.Request(apiOrigin() + '/api/v1' + path, method, headers,
      body === undefined ? undefined : JSON.stringify(body))
    request.configuration = {
      transfer: { autoRedirect: false, timeout: widget ?
        (method === 'POST' ? { connectMs: 1200, transferMs: 2400 } : { connectMs: 2000, transferMs: 4000 }) :
        { connectMs: 12000, transferMs: 90000 } }
    }
    entry = { request: request, holder: holder, tag: cleanPath, cancelled: false }
    pendingTransfers.add(entry)
    const res = await holder.session.fetch(request)
    return parseResponse(res.statusCode, res.toString() ?? '')
  } catch (e) {
    if (e instanceof ApiError) throw e
    if (entry && entry.cancelled) {
      throw new ApiError(0, 'REQUEST_CANCELLED', '请求已取消')
    }
    failed = true
    vLog.warn('Api', method + ' ' + cleanPath + ' network error', e as Error)
    throw new ApiError(0, 'NETWORK_ERROR', '无法连接 Vital，请检查网络后重试')
  } finally {
    if (entry) pendingTransfers.delete(entry)
    if (holder) releaseHolder(holder, failed)
  }
}

function imageType(data: Uint8Array): string {
  if (data[0] === 0xff && data[1] === 0xd8) return 'image/jpeg'
  if (data[0] === 0x89 && data[1] === 0x50) return 'image/png'
  const magic = String.fromCharCode(...data.subarray(0, 12))
  if (magic.startsWith('GIF8')) return 'image/gif'
  if (magic.startsWith('RIFF') && magic.endsWith('WEBP')) return 'image/webp'
  if (magic.includes('ftyphei')) return 'image/heic'
  if (magic.includes('ftypmif1')) return 'image/heif'
  throw new Error('暂不支持这种图片格式')
}

async function compressImage(fd: number, mime: string, size: number, square: boolean = false): Promise<ArrayBuffer | null> {
  if (!square && (mime === 'image/gif' || size <= 200 * 1024)) return null
  let source: image.ImageSource | undefined = undefined
  let pixelMap: image.PixelMap | undefined = undefined
  let packer: image.ImagePacker | undefined = undefined
  try {
    source = image.createImageSource(fd)
    const info = await source.getImageInfo()
    const width = info.size.width
    const height = info.size.height
    if (square) {
      const side = Math.min(width, height)
      if (side <= 0) throw new Error('无法读取图片尺寸')
      const edge = Math.min(1024, side)
      pixelMap = await source.createPixelMap({
        desiredRegion: { x: Math.floor((width - side) / 2), y: Math.floor((height - side) / 2),
          size: { width: side, height: side } },
        desiredSize: { width: edge, height: edge },
        cropAndScaleStrategy: image.CropAndScaleStrategy.CROP_FIRST
      })
      packer = image.createImagePacker()
      const packed = await packer.packToData(pixelMap, { format: 'image/jpeg', quality: 85 })
      if (!packed.byteLength) throw new Error('头像编码失败')
      return packed
    }
    const maxEdge = Math.max(width, height)
    const resized = maxEdge > 2048 && width > 0 && height > 0
    const options: image.DecodingOptions = {}
    if (resized) {
      const scale = 2048 / maxEdge
      options.desiredSize = {
        width: Math.max(1, Math.round(width * scale)),
        height: Math.max(1, Math.round(height * scale))
      }
    }
    pixelMap = await source.createPixelMap(options)
    packer = image.createImagePacker()
    const packOpts: image.PackingOption = { format: 'image/jpeg', quality: 85 }
    const packed = await packer.packToData(pixelMap, packOpts)
    return packed.byteLength > 0 && (resized || packed.byteLength < size) ? packed : null
  } catch (e) {
    if (square) throw new Error('无法处理头像，请换一张图片重试')
    vLog.warn('Api', 'compressImage fallback to original', e as Error)
    return null
  } finally {
    if (pixelMap) {
      try { await pixelMap.release() } catch {}
    }
    if (packer) {
      try { await packer.release() } catch {}
    }
    if (source) {
      try { await source.release() } catch {}
    }
  }
}

// Presigned PUTs are intentionally independent of the authenticated API transport.
async function uploadPart(url: string, mime: string, bytes: ArrayBuffer,
  onPartProgress?: (sent: number, total: number) => void,
  cancelToken?: UploadCancelToken): Promise<string> {
  if (cancelToken?.cancelled) throw new ApiError(0, 'REQUEST_CANCELLED', '上传已取消')
  if (!url.startsWith('https://')) throw new Error('上传地址无效')
  const connection = http.createHttp()
  if (cancelToken) {
    cancelToken.abortActive = () => {
      try { connection.destroy() } catch {}
    }
  }
  const progressHandler = (info: http.DataSendProgressInfo): void => {
    if (onPartProgress && info.totalSize > 0) {
      try { onPartProgress(info.sendSize, info.totalSize) } catch {}
    }
  }
  try {
    if (onPartProgress) {
      try { connection.on('dataSendProgress', progressHandler) } catch {}
    }
    const response = await connection.request(url, {
      method: http.RequestMethod.PUT, header: { 'Content-Type': mime }, extraData: bytes,
      readTimeout: 90000, usingCache: false
    })
    if (cancelToken?.cancelled) throw new ApiError(0, 'REQUEST_CANCELLED', '上传已取消')
    const headers = response.header as Record<string, string>
    const tag = headers['etag'] || headers['ETag']
    if (response.responseCode < 200 || response.responseCode >= 300 || !tag) throw new Error('图片分片上传失败')
    return tag
  } catch (e) {
    if (cancelToken?.cancelled || (e instanceof ApiError && e.code === 'REQUEST_CANCELLED')) {
      throw new ApiError(0, 'REQUEST_CANCELLED', '上传已取消')
    }
    vLog.warn('Api', 'uploadPart failed', e as Error)
    throw new Error('图片分片上传失败，请检查网络后重试')
  } finally {
    if (cancelToken) cancelToken.abortActive = () => {}
    if (onPartProgress) {
      try { connection.off('dataSendProgress', progressHandler) } catch {}
    }
    connection.destroy()
  }
}

function reportProgress(cb: ((pct: number) => void) | undefined, pct: number): void {
  if (!cb) return
  try {
    cb(Math.max(0, Math.min(100, Math.round(pct))))
  } catch {}
}

function shallowClone(src: Obj): Obj {
  const copy: Obj = {}
  for (const key of Object.keys(src)) copy[key] = src[key]
  return copy
}

export class VitalApi extends Session {
  private sharedInFlight: Map<string, Promise<Obj>> = new Map()
  private sharedCache: Map<string, SharedCacheEntry> = new Map()
  private sharedEpoch: number = 0
  private uploadResumes: Map<string, UploadResumeEntry> = new Map()

  constructor(transport: Transport, vault: Vault) {
    super(transport, vault)
    this.addChangeListener(() => this.clearSharedCache())
    this.addExpiredListener(() => {
      this.clearSharedCache()
      this.uploadResumes.clear()
    })
  }

  clearSharedCache(): void {
    this.sharedEpoch++
    this.sharedInFlight.clear()
    this.sharedCache.clear()
  }

  getShared(path: string, ttlMs: number = 800): Promise<Obj> {
    const owner = str(this.user, 'id')
    const key = owner + '|' + path
    const now = Date.now()
    const cached = this.sharedCache.get(key)
    if (cached) {
      if (cached.expiresAt > now) {
        return Promise.resolve(shallowClone(cached.value))
      }
      this.sharedCache.delete(key)
    }
    const existing = this.sharedInFlight.get(key)
    if (existing) {
      return existing.then((res: Obj) => shallowClone(res))
    }
    const epoch = this.sharedEpoch
    const pending = this.get(path).then((res: Obj) => {
      if (this.sharedEpoch === epoch && owner === str(this.user, 'id') && ttlMs > 0) {
        if (this.sharedCache.size >= 32) {
          const time = Date.now()
          this.sharedCache.forEach((entry: SharedCacheEntry, pathKey: string) => {
            if (entry.expiresAt <= time) this.sharedCache.delete(pathKey)
          })
          if (this.sharedCache.size >= 32) this.sharedCache.clear()
        }
        this.sharedCache.set(key, { expiresAt: Date.now() + ttlMs, value: res })
      }
      return res
    }).finally(() => {
      if (this.sharedInFlight.get(key) === pending) {
        this.sharedInFlight.delete(key)
      }
    })
    this.sharedInFlight.set(key, pending)
    return pending.then((res: Obj) => shallowClone(res))
  }

  post(path: string, body?: Obj): Promise<Obj> {
    this.clearSharedCache()
    return super.post(path, body).then((res: Obj) => {
      this.clearSharedCache()
      return res
    })
  }

  patch(path: string, body?: Obj): Promise<Obj> {
    this.clearSharedCache()
    return super.patch(path, body).then((res: Obj) => {
      this.clearSharedCache()
      return res
    })
  }

  put(path: string, body?: Obj): Promise<Obj> {
    this.clearSharedCache()
    return super.put(path, body).then((res: Obj) => {
      this.clearSharedCache()
      return res
    })
  }

  del(path: string): Promise<Obj> {
    this.clearSharedCache()
    return super.del(path).then((res: Obj) => {
      this.clearSharedCache()
      return res
    })
  }

  cancelPending(tag?: string): number {
    return cancelPending(tag)
  }

  async uploadWithProgress(onProgress?: (pct: number) => void): Promise<Obj | null> {
    return this.pickImage({ onProgress: onProgress })
  }

  private async abortUploadQuietly(id: string, owner: string): Promise<void> {
    if (!id || owner !== str(this.user, 'id')) return
    try {
      await this.post('/uploads/' + id + '/abort')
    } catch (abortErr) {
      vLog.warn('Api', 'upload abort failed', abortErr as Error)
    }
  }

  async pickImage(options?: PickImageOptions): Promise<Obj | null> {
    const owner = str(this.user, 'id')
    const onProgress = options?.onProgress
    const square = options?.square === true
    const resumeKey = options?.resumeKey ? options.resumeKey.trim() : ''
    const cancelToken: UploadCancelToken = {
      tag: options?.tag ? options.tag.trim() : '/uploads',
      cancelled: false,
      abortActive: () => {}
    }
    const picker = new photoAccessHelper.PhotoViewPicker()
    let uri = ''
    try {
      const selected = await picker.select({ MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE, maxSelectNumber: 1 })
      if (!selected.photoUris.length) return null
      uri = selected.photoUris[0]
    } catch (e) {
      vLog.warn('Api', 'PhotoViewPicker select failed', e as Error)
      throw new Error('无法打开相册，请重试')
    }
    let file: fs.File
    try {
      file = await fs.open(uri, fs.OpenMode.READ_ONLY)
    } catch (e) {
      vLog.warn('Api', 'fs.open image failed', e as Error)
      throw new Error('无法读取所选图片，请重试')
    }
    pendingUploads.add(cancelToken)
    let id = ''
    try {
      reportProgress(onProgress, 0)
      const size = (await fs.stat(file.fd)).size
      if (size <= 0 || size > 5 * 1024 * 1024 * 1024) throw new Error('图片大小无效')
      const sample = new ArrayBuffer(12)
      await fs.read(file.fd, sample, { offset: 0 })
      const rawMime = imageType(new Uint8Array(sample))
      if (owner !== str(this.user, 'id')) throw new Error('账号已切换')
      if (cancelToken.cancelled) return null
      const compressed = await compressImage(file.fd, rawMime, size, square)
      const mime = compressed ? 'image/jpeg' : rawMime
      const uploadSize = compressed ? compressed.byteLength : size
      if (owner !== str(this.user, 'id')) throw new Error('账号已切换')
      if (cancelToken.cancelled) return null

      for (let attempt = 0; attempt < 2; attempt++) {
        let resumed = false
        let length = 0
        let totalParts = 0
        let uploadedParts: Record<number, string> = {}
        const cached = resumeKey ? this.uploadResumes.get(resumeKey) : undefined
        if (cached && cached.owner === owner && cached.size === uploadSize &&
          cached.mime === mime && cached.partSize > 0 && cached.totalParts > 0) {
          id = cached.id
          length = cached.partSize
          totalParts = cached.totalParts
          uploadedParts = cached.uploadedParts
          resumed = true
        } else {
          if (resumeKey) this.uploadResumes.delete(resumeKey)
          const init = await this.post('/uploads', { mime: mime, size: uploadSize })
          if (cancelToken.cancelled) {
            await this.abortUploadQuietly(str(init, 'id'), owner)
            return null
          }
          id = str(init, 'id')
          length = num(init, 'partSize')
          totalParts = num(init, 'totalParts')
          if (length <= 0 || !id || Math.ceil(uploadSize / length) !== totalParts) {
            throw new Error('分片信息无效')
          }
          uploadedParts = {}
          if (resumeKey) {
            this.uploadResumes.set(resumeKey, {
              id: id,
              owner: owner,
              size: uploadSize,
              mime: mime,
              partSize: length,
              totalParts: totalParts,
              uploadedParts: uploadedParts
            })
          }
        }

        reportProgress(onProgress, 5)
        const parts: Obj[] = []
        try {
          for (let i = 0; i < totalParts; i++) {
            if (cancelToken.cancelled) {
              if (resumeKey) this.uploadResumes.delete(resumeKey)
              await this.abortUploadQuietly(id, owner)
              return null
            }
            const partNumber = i + 1
            const existingTag = uploadedParts[partNumber]
            if (existingTag) {
              parts.push({ partNumber: partNumber, etag: existingTag })
              reportProgress(onProgress, 5 + ((i + 1) / totalParts) * 90)
              continue
            }
            const offset = i * length
            const chunkLength = Math.min(length, uploadSize - offset)
            let buf: ArrayBuffer
            if (compressed) {
              buf = compressed.slice(offset, offset + chunkLength)
            } else {
              buf = new ArrayBuffer(chunkLength)
              if (await fs.read(file.fd, buf, { offset: offset }) !== buf.byteLength) {
                throw new Error('读取图片失败')
              }
            }
            if (owner !== str(this.user, 'id')) throw new Error('账号已切换')
            const partPath = '/uploads/' + id + '/parts/' + partNumber
            cancelToken.abortActive = () => { cancelPending(partPath) }
            const part = await this.post(partPath, {})
            cancelToken.abortActive = () => {}
            if (cancelToken.cancelled) {
              if (resumeKey) this.uploadResumes.delete(resumeKey)
              await this.abortUploadQuietly(id, owner)
              return null
            }
            const partBase = 5 + (i / totalParts) * 90
            const partSpan = 90 / totalParts
            const etag = await uploadPart(str(part, 'url'), mime, buf, onProgress ? (sent: number, total: number) => {
              const ratio = Math.max(0, Math.min(1, sent / total))
              reportProgress(onProgress, partBase + ratio * partSpan)
            } : undefined, cancelToken)
            uploadedParts[partNumber] = etag
            parts.push({ partNumber: partNumber, etag: etag })
            reportProgress(onProgress, 5 + ((i + 1) / totalParts) * 90)
          }
          if (owner !== str(this.user, 'id')) throw new Error('账号已切换')
          if (cancelToken.cancelled) {
            if (resumeKey) this.uploadResumes.delete(resumeKey)
            await this.abortUploadQuietly(id, owner)
            return null
          }
          const completePath = '/uploads/' + id + '/complete'
          cancelToken.abortActive = () => { cancelPending(completePath) }
          const completed = await this.post(completePath, { parts: parts })
          cancelToken.abortActive = () => {}
          if (resumeKey) this.uploadResumes.delete(resumeKey)
          reportProgress(onProgress, 100)
          return completed
        } catch (attemptError) {
          const isStaleResume = resumed && attempt === 0 && attemptError instanceof ApiError &&
            (attemptError.status === 404 || attemptError.status === 409)
          if (isStaleResume) {
            vLog.warn('Api', 'resume session expired, restarting upload', attemptError)
            if (resumeKey) this.uploadResumes.delete(resumeKey)
            id = ''
            continue
          }
          throw attemptError as Error
        }
      }
      return null
    } catch (error) {
      if (cancelToken.cancelled || (error instanceof ApiError && error.code === 'REQUEST_CANCELLED')) {
        if (resumeKey) this.uploadResumes.delete(resumeKey)
        await this.abortUploadQuietly(id, owner)
        return null
      }
      vLog.warn('Api', 'pickImage upload failed', error as Error)
      if (!resumeKey) {
        await this.abortUploadQuietly(id, owner)
      }
      throw error as Error
    } finally {
      pendingUploads.delete(cancelToken)
      try { await fs.close(file) } catch {}
    }
  }
}

export const api = new VitalApi(send, new SecureStore())

// FormExtensionAbility can outlive a login in another process. A stale renewal must
// never overwrite (or clear) the new session's shared vault.
export function createFormApi(current: () => boolean): VitalApi {
  const store = new SecureStore()
  const vault: Vault = {
    read: (): string => current() ? store.read() : '',
    write: (value: string): void => {
      if (!current()) throw new Error('卡片会话已失效')
      store.write(value)
    },
    clear: (): void => {
      // Only the UI process owns sign-out and removal of the shared credential.
    }
  }
  return new VitalApi((method: string, path: string, token: string, body?: Obj): Promise<Obj> => {
    if (!current()) return Promise.reject(new Error('卡片会话已失效'))
    return send(method, path, token, body, true)
  }, vault)
}
