import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { api } from '../../core/Api'
import { str } from '../../core/Json'
import { webUrl } from './Model'

@Component
export struct ReportImage {
  @Prop imageId: string
  @Prop label: string
  @Prop initialUrl: string = ''
  @Prop initialRatio: number = 0
  @State private ratio: number = 16 / 9
  private renewed: boolean = false
  @State private source: string = ''
  @State private unavailable: boolean = false

  aboutToAppear(): void {
    if (this.initialRatio > 0) this.ratio = this.initialRatio
    this.source = webUrl(this.initialUrl)
    if (!this.source) this.load()
  }

  private failed(): void {
    // Renew once after a stale signed URL fails. A second failure offers a
    // manual retry instead of looping on a deleted or unavailable attachment.
    if (!this.renewed && this.initialUrl && !webUrl(this.imageId)) {
      this.renewed = true
      this.load()
    } else this.unavailable = true
  }

  private async load(): Promise<void> {
    this.unavailable = false
    this.source = ''
    try {
      if (webUrl(this.imageId)) {
        this.source = webUrl(this.imageId)
        return
      }
      const response = await api.get('/uploads/' + encodeURIComponent(this.imageId) + '/url')
      this.source = webUrl(str(response, 'url'))
      this.unavailable = !this.source
    } catch {
      this.unavailable = true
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
            if (event && event.width > 0 && event.height > 0) this.ratio = event.width / event.height
          }).onError(() => this.failed())
      } else {
        LoadingProgress().width(30).height(30).color($r('app.color.accent'))
      }
    }.width('100%')
  }
}
