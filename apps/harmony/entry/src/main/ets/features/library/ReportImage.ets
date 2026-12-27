import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { api } from '../../core/Api'
import { str } from '../../core/Json'
import { mediaUrl } from './Model'

@Component
export struct ReportImage {
  @Prop @Watch('onSourceProp') imageId: string
  @Prop label: string
  @Prop @Watch('onSourceProp') initialUrl: string = ''
  @Prop initialRatio: number = 0
  @State private ratio: number = 16 / 9
  private renewed: boolean = false
  @State private source: string = ''
  @State private unavailable: boolean = false
  private alive: boolean = false
  private seq: number = 0

  aboutToAppear(): void {
    this.alive = true
    this.syncSource()
  }

  aboutToDisappear(): void {
    this.alive = false
    this.seq++
  }

  private onSourceProp(): void {
    if (!this.alive) return
    this.syncSource()
  }

  private syncSource(): void {
    this.seq++
    this.renewed = false
    this.unavailable = false
    if (this.initialRatio > 0) this.ratio = this.initialRatio
    this.source = mediaUrl(this.initialUrl, [])
    if (!this.source) this.load()
  }

  private failed(): void {
    if (!this.alive) return
    // Renew once after a stale signed URL fails. A second failure offers a
    // manual retry instead of looping on a deleted or unavailable attachment.
    if (!this.renewed && this.initialUrl && !mediaUrl(this.imageId, [])) {
      this.renewed = true
      this.load()
    } else this.unavailable = true
  }

  private async load(): Promise<void> {
    const seq = ++this.seq
    this.unavailable = false
    this.source = ''
    try {
      const direct = mediaUrl(this.imageId, [])
      if (direct) {
        if (this.alive && seq === this.seq) this.source = direct
        return
      }
      if (!this.imageId) {
        if (this.alive && seq === this.seq) this.unavailable = true
        return
      }
      const response = await api.get('/uploads/' + encodeURIComponent(this.imageId) + '/url')
      if (!this.alive || seq !== this.seq) return
      this.source = mediaUrl(str(response, 'url'), [])
      this.unavailable = !this.source
    } catch {
      if (this.alive && seq === this.seq) this.unavailable = true
    }
  }

  build() {
    Column() {
      if (this.unavailable) {
        Text('图片暂不可用，点此重试').fontColor($r('app.color.muted')).fontSize(VType.label)
          .constraintSize({ minHeight: VSize.hit }).padding(VSpace.md).onClick(() => this.load())
      } else if (this.source) {
        Image(this.source).width('100%').objectFit(ImageFit.Contain).autoResize(true).borderRadius(VRadius.field)
          .aspectRatio(this.ratio).accessibilityText(this.label)
          .onComplete((event) => {
            if (this.alive && event && event.width > 0 && event.height > 0) this.ratio = event.width / event.height
          }).onError(() => this.failed())
      } else {
        LoadingProgress().width(30).height(30).color($r('app.color.accent'))
      }
    }.width('100%')
  }
}
