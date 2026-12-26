import { Inbox, Capture } from './library/Inbox'
import { Article } from './library/Article'
import { Reports } from './library/Reports'
import { ReportEditor } from './library/ReportEditor'
import { SearchPanel } from './library/Search'

@Component
export struct Library {
  @Prop route: string
  @Prop entityId: string
  @Prop revision: number
  @Prop selectedId: string = ''
  @Prop paneWidth: number
  @Prop compact: boolean = true
  @Prop reportPeriod: string = ''
  @Prop reportDate: string = ''
  rememberReport: (period: string, at: string) => void = () => {}
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}

  build() {
    Column() {
      if (this.route === 'inbox') {
        Inbox({ compact: this.compact && !this.selectedId, revision: this.revision, go: this.go, selectedId: this.selectedId })
      } else if (this.route === 'article') {
        Article({ itemId: this.entityId, go: this.go, back: this.back, revision: this.revision })
      } else if (this.route === 'capture') {
        Capture({ initial: this.entityId, back: this.back, go: this.go })
      } else if (this.route === 'reports') {
        Reports({ initialPeriod: this.reportPeriod || this.entityId, initialAt: this.reportDate,
          remember: this.rememberReport, compact: this.compact && !this.selectedId, revision: this.revision, go: this.go, selectedId: this.selectedId })
      } else if (this.route === 'report') {
        ReportEditor({ reportId: this.entityId, revision: this.revision, go: this.go, paneWidth: this.paneWidth })
      } else {
        SearchPanel({ revision: this.revision, selectedId: this.selectedId, choose: (kind: string, id: string) => this.go(kind === 'inbox' ? 'article' : kind, id) })
      }
    }.width('100%').height('100%')
  }
}
