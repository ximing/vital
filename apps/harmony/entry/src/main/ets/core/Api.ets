import { http } from '@kit.NetworkKit'
import { asset } from '@kit.AssetStoreKit'
import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { rcp } from '@kit.RemoteCommunicationKit'
import { photoAccessHelper } from '@kit.MediaLibraryKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { Obj, str, num } from './Json'
import { ApiError, Session, Vault, parseResponse } from './Session'

export { ApiError }

export const origin: string = 'https://vital.aimo.plus'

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
    } catch {
      throw new Error('未能安全保存登录信息，请解锁后重试')
    }
  }

  clear(): void {
    try {
      asset.removeSync(this.query())
    } catch (e) {
      if ((e as BusinessError).code !== asset.ErrorCode.NOT_FOUND) throw new Error('未能清除登录信息')
    }
  }
}

async function send(method: string, path: string, token: string, body?: Obj): Promise<Obj> {
  let session: rcp.Session | undefined = undefined
  const headers: rcp.RequestHeaders = { 'accept': 'application/json' }
  if (token) headers.authorization = 'Bearer ' + token
  if (body !== undefined) headers['content-type'] = 'application/json'
  try {
    session = rcp.createSession()
    const request = new rcp.Request(origin + '/api/v1' + path, method, headers,
      body === undefined ? undefined : JSON.stringify(body))
    request.configuration = {
      transfer: { autoRedirect: false, timeout: { connectMs: 12000, transferMs: 90000 } }
    }
    const res = await session.fetch(request)
    return parseResponse(res.statusCode, res.toString() ?? '')
  } catch (e) {
    if (e instanceof ApiError) throw e
    throw new ApiError(0, 'NETWORK_ERROR', '无法连接 Vital，请检查网络后重试')
  } finally {
    session?.close()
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

// Presigned PUTs are intentionally independent of the authenticated API transport.
async function uploadPart(url: string, mime: string, bytes: ArrayBuffer): Promise<string> {
  if (!url.startsWith('https://')) throw new Error('上传地址无效')
  const connection = http.createHttp()
  try {
    const response = await connection.request(url, {
      method: http.RequestMethod.PUT, header: { 'Content-Type': mime }, extraData: bytes,
      readTimeout: 90000, usingCache: false
    })
    const headers = response.header as Record<string, string>
    const tag = headers['etag'] || headers['ETag']
    if (response.responseCode < 200 || response.responseCode >= 300 || !tag) throw new Error('图片分片上传失败')
    return tag
  } catch {
    throw new Error('图片分片上传失败，请检查网络后重试')
  } finally {
    connection.destroy()
  }
}

class VitalApi extends Session {
  async pickImage(): Promise<Obj> {
    const owner = str(this.user, 'id')
    const picker = new photoAccessHelper.PhotoViewPicker()
    let file: fs.File
    try {
      const selected = await picker.select({ MIMEType: photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE, maxSelectNumber: 1 })
      if (!selected.photoUris.length) throw new Error('已取消选择')
      file = await fs.open(selected.photoUris[0], fs.OpenMode.READ_ONLY)
    } catch {
      throw new Error('未选择图片或无法读取，请重试')
    }
    let id = ''
    try {
      const size = (await fs.stat(file.fd)).size
      if (size <= 0 || size > 5 * 1024 * 1024 * 1024) throw new Error('图片大小无效')
      const sample = new ArrayBuffer(12)
      await fs.read(file.fd, sample, { offset: 0 })
      const mime = imageType(new Uint8Array(sample))
      if (owner !== str(this.user, 'id')) throw new Error('账号已切换')
      const init = await this.post('/uploads', { mime: mime, size: size })
      id = str(init, 'id')
      const length = num(init, 'partSize')
      const parts: Obj[] = []
      if (length <= 0 || !id || Math.ceil(size / length) !== num(init, 'totalParts')) throw new Error('分片信息无效')
      for (let i = 0; i < num(init, 'totalParts'); i++) {
        const offset = i * length
        const buf = new ArrayBuffer(Math.min(length, size - offset))
        if (await fs.read(file.fd, buf, { offset: offset }) !== buf.byteLength) throw new Error('读取图片失败')
        if (owner !== str(this.user, 'id')) throw new Error('账号已切换')
        const part = await this.post('/uploads/' + id + '/parts/' + (i + 1), {})
        const etag = await uploadPart(str(part, 'url'), mime, buf)
        parts.push({ partNumber: i + 1, etag: etag })
      }
      if (owner !== str(this.user, 'id')) throw new Error('账号已切换')
      return await this.post('/uploads/' + id + '/complete', { parts: parts })
    } catch (error) {
      if (id && owner === str(this.user, 'id')) {
        try { await this.post('/uploads/' + id + '/abort') } catch {}
      }
      throw error as Error
    } finally {
      try { await fs.close(file) } catch {}
    }
  }
}

export const api = new VitalApi(send, new SecureStore())
