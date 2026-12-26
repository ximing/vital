import { api } from '../../core/Api'
import { str } from '../../core/Json'
import { webUrl } from './Model'

@Component
export struct ReportImage {
  @Prop imageId: string
  @Prop label: string
  @State private source: string = ''
  @State private unavailable: boolean = false

  aboutToAppear(): void {
    this.load()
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
        Text('图片暂不可用，点此重试').fontColor($r('app.color.muted')).fontSize(14)
          .constraintSize({ minHeight: 44 }).padding(12).onClick(() => this.load())
      } else if (this.source) {
        Image(this.source).width('100%').objectFit(ImageFit.Contain).autoResize(true).borderRadius(10)
          .accessibilityText(this.label).onError(() => { this.unavailable = true })
      } else {
        LoadingProgress().width(30).height(30).color($r('app.color.accent'))
      }
    }.width('100%')
  }
}
