import { Inbox, Capture } from './library/Inbox'
import { Article } from './library/Article'
import { Reports } from './library/Reports'
import { ReportEditor } from './library/ReportEditor'
import { SearchPanel } from './library/Search'

@Component
export struct Library {
  @Prop pageKey: number = 0
  @Prop draftTab: string = ''
  @Prop paneActive: boolean = true
  @Prop route: string
  @Prop entityId: string
  @Prop revision: number
  @Prop selectedId: string = ''
  @Prop paneWidth: number
  @Prop reportPeriod: string = ''
  @Prop reportDate: string = ''
  rememberReport: (period: string, at: string) => void = () => {}
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}

  build() {
    Column() {
      if (this.route === 'inbox') {
        Inbox({ paneActive: this.paneActive, paneWidth: this.paneWidth, revision: this.revision, go: this.go, selectedId: this.selectedId })
      } else if (this.route === 'article') {
        Article({ paneWidth: this.paneWidth, itemId: this.entityId, go: this.go, back: this.back, revision: this.revision })
      } else if (this.route === 'capture') {
        Capture({ paneActive: this.paneActive, pageKey: this.pageKey, draftTab: this.draftTab,
          paneWidth: this.paneWidth, initial: this.entityId, back: this.back, go: this.go })
      } else if (this.route === 'reports') {
        Reports({ paneWidth: this.paneWidth, initialPeriod: this.reportPeriod || this.entityId, initialAt: this.reportDate,
          remember: this.rememberReport, revision: this.revision, go: this.go, selectedId: this.selectedId })
      } else if (this.route === 'report') {
        ReportEditor({ paneActive: this.paneActive, pageKey: this.pageKey, draftTab: this.draftTab,
          reportId: this.entityId, revision: this.revision, go: this.go, back: this.back, paneWidth: this.paneWidth })
      } else {
        SearchPanel({ paneWidth: this.paneWidth, revision: this.revision, selectedId: this.selectedId,
          choose: (kind: string, id: string) => this.go(kind === 'inbox' ? 'article' : kind, id) })
      }
    }.width('100%').height('100%')
      .backgroundColor(this.route === 'article' || this.route === 'search' ? $r('app.color.surface') : $r('app.color.canvas'))
  }
}
