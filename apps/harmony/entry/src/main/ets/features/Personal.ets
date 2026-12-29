import { Routines } from './personal/Routines'
import { Threads } from './personal/Threads'
import { AssistantPanel } from './personal/AssistantPanel'
import { Preferences } from './personal/Preferences'

@Component
export struct Personal {
  @Prop pageKey: number = 0
  @Prop paneActive: boolean = true
  @Prop route: string
  @Prop entityId: string
  @Prop selectedId: string = ''
  @Prop selectionRevision: number = 0
  @Prop @Watch('refreshVisible') revision: number
  @Prop @Watch('paneChanged') paneWidth: number
  @State private viewRevision: number = 0
  private visible: boolean = false
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}

  aboutToAppear(): void {
    this.visible = this.paneWidth > 0
  }

  // Navigation keeps editors mounted. Hidden panes catch up once when uncovered,
  // while folding and resizing a visible pane leave drafts and selection intact.
  private paneChanged(): void {
    const next = this.paneWidth > 0
    if (next && !this.visible) this.viewRevision++
    this.visible = next
  }

  private refreshVisible(): void {
    if (this.paneWidth > 0) this.viewRevision++
  }

  build() {
    Column() {
      if (this.route === 'settings') {
        Preferences({ pageKey: this.pageKey, revision: this.viewRevision, paneWidth: this.paneWidth, entityId: this.entityId,
          selectionRevision: this.selectionRevision, go: this.go })
      } else if (this.route === 'threads' || this.route === 'thread') {
        Threads({ pageKey: this.pageKey, paneActive: this.paneActive, paneWidth: this.paneWidth, detail: this.route === 'thread', entity: this.entityId,
          selectedId: this.selectedId, revision: this.viewRevision,
          go: this.go, back: this.back })
      } else if (this.route === 'activity' || this.route === 'memory') {
        AssistantPanel({ pageKey: this.pageKey, paneWidth: this.paneWidth, entityId: this.entityId, memory: this.route === 'memory', revision: this.viewRevision, go: this.go })
      } else {
        Routines({ pageKey: this.pageKey, route: this.route, entityId: this.entityId, revision: this.viewRevision,
          paneWidth: this.paneWidth, go: this.go })
      }
    }.width('100%').height('100%').backgroundColor($r('app.color.surface'))
  }
}
