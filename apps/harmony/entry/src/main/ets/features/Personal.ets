import { Routines } from './personal/Routines'
import { Threads } from './personal/Threads'
import { AssistantPanel } from './personal/AssistantPanel'
import { Preferences } from './personal/Preferences'

@Component
export struct Personal {
  @Prop route: string
  @Prop entityId: string
  @Prop revision: number
  @Prop paneWidth: number
  go: (route: string, id: string) => void = () => {}
  back: () => void = () => {}

  build() {
    Column() {
      if (this.route === 'settings') {
        Preferences({ paneWidth: this.paneWidth, entityId: this.entityId, go: this.go })
      } else if (this.route === 'threads' || this.route === 'thread') {
        Threads({ paneWidth: this.paneWidth, detail: this.route === 'thread', entity: this.entityId, revision: this.revision,
          go: this.go, back: this.back })
      } else if (this.route === 'activity' || this.route === 'memory') {
        AssistantPanel({ paneWidth: this.paneWidth, entityId: this.entityId, memory: this.route === 'memory', revision: this.revision, go: this.go })
      } else {
        Routines({ route: this.route, entityId: this.entityId, revision: this.revision,
          paneWidth: this.paneWidth, go: this.go })
      }
    }.width('100%').height('100%')
  }
}
