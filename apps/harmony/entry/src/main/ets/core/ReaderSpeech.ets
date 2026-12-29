import { common } from '@kit.AbilityKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { ReadStateCode, TextReader } from '@kit.SpeechKit'
import { vLog } from './Log'
import { vToast } from '../design/Feedback'

const MAX_BODY_CHARS: number = 9500
const UNSUPPORTED_MESSAGE: string = '当前设备暂不支持系统朗读'

function cleanMarkdownForSpeech(raw: string): string {
  if (!raw) return ''
  let text = raw.replace(/\r\n?/g, '\n')
  text = text.replace(/```[^\n]*\n?/g, '\n')
  text = text.replace(/`([^`]+)`/g, '$1')
  text = text.replace(/!\[([^\]]*)\]\([^)]+\)/g, '$1')
  text = text.replace(/\[([^\]]+)\]\([^)]+\)/g, '$1')
  text = text.replace(/\[\[(?:task|inbox):[^\]]+\]\]/gi, '')
  text = text.replace(/^[ \t]*#{1,6}[ \t]+/gm, '')
  text = text.replace(/^[ \t]*>[ \t]?/gm, '')
  text = text.replace(/^[ \t]*(?:[-*+]\s+\[[ xX]\]\s+|[-*+]\s+)/gm, '')
  text = text.replace(/^[ \t]*(?:---|\*\*\*|___)[ \t]*$/gm, '')
  text = text.replace(/(\*\*|__|~~|\*|_)/g, '')
  text = text.replace(/<[^>]+>/g, '')
  text = text.replace(/[ \t\f\v]+/g, ' ')
  text = text.replace(/[ \t]*\n[ \t]*/g, '\n')
  text = text.replace(/\n{3,}/g, '\n\n')
  text = text.trim()
  if (text.length > MAX_BODY_CHARS) {
    text = text.slice(0, MAX_BODY_CHARS).trim()
  }
  return text
}

export class ReaderSpeechService {
  private initialized: boolean = false
  private playing: boolean = false
  private currentId: string = ''
  private listenersBound: boolean = false

  private readonly handleStateChange = (state: TextReader.ReadState): void => {
    if (!state) return
    if (state.state === ReadStateCode.PLAYING) {
      this.playing = true
      if (state.id) this.currentId = state.id
      return
    }
    this.playing = false
    if (state.state === ReadStateCode.COMPLETED || state.state === ReadStateCode.WAITING ||
      state.state === ReadStateCode.NOT_IN_READ_LIST) {
      if (!state.id || state.id === this.currentId) this.currentId = ''
    }
  }

  private readonly handleStop = (): void => {
    this.playing = false
    this.currentId = ''
  }

  private readonly handleRelease = (): void => {
    this.playing = false
    this.currentId = ''
    this.initialized = false
    this.listenersBound = false
  }

  private bindListeners(): void {
    if (this.listenersBound) return
    try {
      TextReader.on('stateChange', this.handleStateChange)
      TextReader.on('stop', this.handleStop)
      TextReader.on('release', this.handleRelease)
      this.listenersBound = true
    } catch (e) {
      vLog.warn('ReaderSpeech', 'bindListeners failed', e as Error)
    }
  }

  private unbindListeners(): void {
    if (!this.listenersBound) return
    try { TextReader.off('stateChange', this.handleStateChange) } catch {}
    try { TextReader.off('stop', this.handleStop) } catch {}
    try { TextReader.off('release', this.handleRelease) } catch {}
    this.listenersBound = false
  }

  private async ensureInit(context: common.Context | undefined): Promise<void> {
    if (this.initialized) {
      this.bindListeners()
      return
    }
    if (!context) {
      throw new Error('missing ability context')
    }
    const params: TextReader.ReaderParam = {
      isVoiceBrandVisible: true,
      businessBrandInfo: {
        panelName: 'Vital 朗读',
        panelIcon: $r('app.media.logo')
      }
    }
    await TextReader.init(context, params)
    this.initialized = true
    this.bindListeners()
  }

  async speak(context: common.Context | undefined, id: string, title: string, author: string, body: string): Promise<boolean> {
    const cleanBody = cleanMarkdownForSpeech(body)
    if (!cleanBody) {
      vToast.error('暂无可朗读的正文内容')
      return false
    }
    const articleId = (id || 'vital-read').trim() || 'vital-read'
    const cleanTitle = (title || 'Vital 朗读').trim().slice(0, 200) || 'Vital 朗读'
    const cleanAuthor = (author || 'Vital').trim().slice(0, 100) || 'Vital'
    try {
      await this.ensureInit(context)
      const info: TextReader.ReadInfo = {
        id: articleId,
        title: { text: cleanTitle, isClickable: false },
        author: { text: cleanAuthor, isClickable: false },
        bodyInfo: cleanBody
      }
      await TextReader.start([info], articleId)
      this.currentId = articleId
      this.playing = true
      try {
        TextReader.showPanel()
      } catch (panelErr) {
        vLog.warn('ReaderSpeech', 'showPanel failed', panelErr as Error)
      }
      return true
    } catch (e) {
      const bizErr = e as BusinessError
      this.playing = false
      if (bizErr && bizErr.code === 1010600012) {
        this.initialized = false
        this.listenersBound = false
      }
      vLog.warn('ReaderSpeech', 'speak failed code=' + String(bizErr?.code ?? ''), e as Error)
      vToast.error(UNSUPPORTED_MESSAGE)
      return false
    }
  }

  async stop(): Promise<void> {
    this.playing = false
    this.currentId = ''
    if (!this.initialized) return
    try {
      await TextReader.stop()
      this.listenersBound = false
    } catch (e) {
      const bizErr = e as BusinessError
      if (bizErr && bizErr.code === 1010600012) {
        this.initialized = false
        this.listenersBound = false
        return
      }
      vLog.warn('ReaderSpeech', 'stop failed', e as Error)
    }
  }

  async release(): Promise<void> {
    this.playing = false
    this.currentId = ''
    if (!this.initialized) return
    this.unbindListeners()
    try {
      await TextReader.stop()
    } catch {}
    try {
      await TextReader.release()
    } catch (e) {
      vLog.warn('ReaderSpeech', 'release failed', e as Error)
    } finally {
      this.initialized = false
    }
  }

  isPlaying(id?: string): boolean {
    if (!this.playing) return false
    if (id !== undefined && id !== '') return this.currentId === id
    return true
  }
}

export const readerSpeech = new ReaderSpeechService()
