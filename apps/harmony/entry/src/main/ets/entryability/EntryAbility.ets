import { UIAbility, Want } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'

export default class EntryAbility extends UIAbility {
  onCreate(want: Want): void {
    this.receive(want)
  }

  onNewWant(want: Want): void {
    this.receive(want)
  }

  private receive(want: Want): void {
    if (want.uri) AppStorage.setOrCreate('vital.link', want.uri)
  }

  async onWindowStageCreate(stage: window.WindowStage): Promise<void> {
    try {
      await stage.getMainWindowSync().setWindowLayoutFullScreen(false)
    } catch {
      // Some window modes control their own insets. The page must still be loaded.
    }
    try {
      await stage.loadContent('pages/Index')
    } catch {
      console.error('Vital could not load the main page')
    }
  }
}
