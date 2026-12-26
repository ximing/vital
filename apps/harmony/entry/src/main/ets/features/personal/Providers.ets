import { VScroll } from '../../design/Scrolling'
import { VType, VSpace, VRadius, VSize } from '../../design/Tokens'
import { VAction } from '../../design/Controls'
import { api } from '../../core/Api'
import { Obj, obj, str, rows, flag } from '../../core/Json'
import { Caption, Heading, SectionTitle, InputLine, TimeChoice, Feedback, RequestState, strings, confirmChange } from './Controls'
import { ProviderDraft, PriceTier, parseSettings, catalogMatches } from './Models'
import { configuredModels, invalidRoutes, providerChanges, routeUpdate } from './Settings'
import { ROUTES, ROUTE_HINTS, RATES } from './Copy'

@Component
export struct Providers {
  @Prop @Watch('syncSettings') revision: number
  @Prop paneWidth: number
  @State refreshing: boolean = false
  @State limit: number = 20
  track: (dirty: () => boolean, busy: () => boolean) => void = () => {}
  private original: string = ''
  @State phase: RequestState = new RequestState()
  @State settings: Obj = {}
  @State catalog: Obj[] = []
  @State draft: ProviderDraft = new ProviderDraft()
  @State editing: boolean = false
  @State routingKey: string = ''
  @State selectedModel: string = ''
  @State tuning: string = ''
  @State prices: PriceTier = new PriceTier()
  @State periods: PriceTier[] = []
  @State filter: string = ''
  private previous: Obj = {}
  private scroll: Scroller = new Scroller()

  aboutToAppear(): void {
    this.syncSettings()
    this.track(() => this.editing && (!!this.selectedModel || JSON.stringify(this.draft) !== this.original),
      () => this.phase.saving)
    this.load()
  }

  private syncSettings(): void {
    if (!this.phase.saving) this.settings = configuredModels(obj(api.user, 'llm'), this.settings)
  }

  private load(): void {
    this.phase.load(() => Promise.all([api.get('/llm/catalog')]), (responses: Obj[]) => {
      this.catalog = rows(responses[0], 'providers')
    })
  }

  private async refresh(): Promise<void> {
    try {
      if (this.phase.saving || this.editing) return
      await this.phase.load(() => Promise.all([api.get('/auth/me')]), (result: Obj[]) => {
        this.settings = configuredModels(obj(result[0], 'llm'), this.settings)
      })
      if (!this.phase.loadError) this.load()
    } finally {
      this.refreshing = false
    }
  }

  private edit(provider: Obj): void {
    const draft = new ProviderDraft()
    draft.id = str(provider, 'id')
    draft.kind = str(provider, 'providerId', 'custom')
    draft.label = str(provider, 'label')
    draft.base = str(provider, 'baseUrl')
    draft.models = strings(provider, 'models').join(', ')
    draft.parameters = JSON.stringify(obj(provider, 'modelParameters'), null, 2)
    draft.pricing = JSON.stringify(obj(provider, 'modelPricing'), null, 2)
    this.previous = provider
    this.draft = draft
    this.original = JSON.stringify(draft)
    this.selectedModel = ''
    this.filter = ''
    this.limit = 20
    this.editing = true
    this.phase.clear()
    this.scroll.scrollEdge(Edge.Top)
  }

  private pickProvider(): void {
    const titles = ['自定义'].concat(this.catalog.map((item: Obj) => str(item, 'name')))
    const current = this.catalog.findIndex((item: Obj) => str(item, 'id') === this.draft.kind)
    this.getUIContext().showTextPickerDialog({
      range: titles, selected: current + 1,
      onAccept: (result: TextPickerResult) => {
        if (typeof result.index === 'number') {
          if (result.index === 0) this.choose({})
          else if (result.index <= this.catalog.length) this.choose(this.catalog[result.index - 1])
        }
      }
    })
  }

  private providerTitle(): string {
    const provider = this.catalog.find((item: Obj) => str(item, 'id') === this.draft.kind)
    return provider ? str(provider, 'name') : '自定义'
  }

  private choose(item: Obj): void {
    if (str(item, 'id', 'custom') === this.draft.kind) return
    if (this.draft.key || this.draft.models || this.draft.base) {
      confirmChange(this.getUIContext(), '切换服务商会清空当前 API Key、地址和模型选择。', '切换', () => this.switchTo(item))
    } else this.switchTo(item)
  }

  private switchTo(item: Obj): void {
    this.limit = 20
    this.draft.kind = str(item, 'id', 'custom')
    this.draft.label = str(item, 'name')
    this.draft.base = ''
    this.draft.models = ''
    this.draft.key = ''
    this.draft.parameters = ''
    this.draft.pricing = ''
    this.filter = ''
  }

  private visibleModels(): Obj[] {
    const provider = this.catalog.find((p: Obj) => str(p, 'id') === this.draft.kind)
    if (!provider) return []
    return catalogMatches(rows(provider, 'models'), this.filter)
  }

  private toggle(model: string): void {
    const ids = this.draft.modelIds()
    this.phase.clear()
    if (!ids.includes(model) && ids.length >= 50) {
      this.phase.error = '每个服务商最多启用 50 个模型'
      return
    }
    this.draft.models = (ids.includes(model) ? ids.filter((id: string) => id !== model) : ids.concat(model)).join(', ')
  }

  private modelDetails(model: Obj): string {
    const details: string[] = []
    const id = str(model, 'id')
    if (str(model, 'name') !== id) details.push(id)
    if (flag(model, 'reasoning')) details.push('支持推理')
    const costs = obj(model, 'cost')
    if (Number(costs['input']) > 0 || Number(costs['output']) > 0) {
      details.push('输入 ' + String(costs['input'] || 0) + ' / 输出 ' + String(costs['output'] || 0))
    }
    return details.join(' · ')
  }

  private save(): void {
    this.phase.save(async () => {
      const body = this.draft.payload()
      if (this.draft.id && this.draft.kind === 'custom' && this.draft.base.trim() !== str(this.previous, 'baseUrl') && !this.draft.key.trim()) {
        throw new Error('更换服务地址时请重新输入 API Key')
      }
      if (this.draft.id) {
        const patch = providerChanges(this.previous, body)
        if (Object.keys(patch).length) this.settings = await api.patch('/llm/providers/' + this.draft.id, patch)
      } else {
        this.settings = await api.post('/llm/providers', body)
      }
      this.previous = {}
      this.draft = new ProviderDraft()
      this.editing = false
    })
  }

  private test(provider: Obj, model: string): void {
    this.phase.save(async () => {
      const key = str(provider, 'id')
      await api.post('/llm/providers/' + key + '/test', { providerId: key, model: model })
    }, model + ' 连接成功')
  }

  private routeTitle(capability: string): string {
    const active = obj(obj(this.settings, 'routing'), capability)
    const model = str(active, 'model')
    const provider = rows(this.settings, 'providers').find((p: Obj) => str(p, 'id') === str(active, 'providerId'))
    if (!model) return capability === 'default' ? '未配置' : '跟随默认模型'
    if (!provider || !strings(provider, 'models').includes(model)) return '模型已移除，请重新分配'
    if (!flag(provider, 'apiKeySet')) return '请先配置服务商密钥'
    return str(provider, 'label') + ' · ' + model
  }

  private isRoute(key: string, provider: string, model: string): boolean {
    const route = obj(obj(this.settings, 'routing'), key)
    return str(route, 'model') === model && str(route, 'providerId') === provider
  }

  private brokenRoutes(): string[] {
    return invalidRoutes(obj(this.settings, 'routing'), rows(this.settings, 'providers'))
  }

  private setRoute(provider: string, model: string, cleanup: boolean = false): void {
    const key = cleanup ? '' : this.routingKey
    if (!cleanup && this.isRoute(key, provider, model)) {
      this.routingKey = ''
      return
    }
    const invalid = this.brokenRoutes().filter((field: string) => field !== key)
    const apply = (): void => {
      this.phase.save(async () => {
        const current = this.brokenRoutes().filter((field: string) => invalid.includes(field))
        const routing = routeUpdate(obj(this.settings, 'routing'), current, key, provider, model)
        this.settings = await api.put('/llm/routing', { routing: routing })
        this.routingKey = ''
      })
    }
    if (invalid.length) {
      const affected = invalid.map((field: string) => ROUTES[field] || field).join('、')
      confirmChange(this.getUIContext(), '以下功能的模型已被移除，保存时将清除失效的分配。\n' + affected,
        '清除并保存', apply)
    } else if (!cleanup) apply()
  }

  private configure(model: string): void {
    const params = obj(parseSettings(this.draft.parameters, '模型参数'), model)
    const rates = obj(parseSettings(this.draft.pricing, '计费'), model)
    this.tuning = JSON.stringify(params, null, 2)
    this.prices = new PriceTier(rates)
    this.periods = rows(rates, 'windows').map((row: Obj) => new PriceTier(row, true))
    this.selectedModel = model
    this.phase.clear()
    this.scroll.scrollEdge(Edge.Top)
  }

  private applyModel(): void {
    try {
      this.draft.setModel(this.selectedModel, this.tuning, this.prices, this.periods)
      this.selectedModel = ''
      this.phase.clear()
      this.scroll.scrollEdge(Edge.Top)
    } catch (err) {
      this.phase.error = (err as Error).message
    }
  }

  private hint(key: string): string {
    const provider = this.catalog.find((p: Obj) => str(p, 'id') === this.draft.kind)
    if (!provider) return '未设置'
    const model = rows(provider, 'models').find((m: Obj) => str(m, 'id') === this.selectedModel)
    if (!model) return '未设置'
    const price = obj(model, 'cost')[key]
    return typeof price === 'number' && price > 0 ? '目录价 ' + String(price) : '未设置'
  }

  @Builder
  RateFields(tier: PriceTier) {
    ForEach(Object.keys(RATES), (key: string) => {
      Row({ space: VSpace.sm }) {
        Text(RATES[key]).fontSize(VType.body).fontColor($r('app.color.ink')).width(70)
        Column() {
          InputLine({
            label: this.hint(key), value: tier.rates[key],
            write: (v: string) => { tier.rates[key] = v }, limit: 24
          })
        }.layoutWeight(1)
      }.width('100%')
    })
  }

  @Builder
  ModelEditor() {
    Heading({ label: this.selectedModel })
    Caption({ label: '模型参数（JSON 对象），例如 {"temperature":0.5}。清空后恢复默认。' })
    TextArea({ text: this.tuning }).fontSize(VType.label).fontColor($r('app.color.ink'))
      .backgroundColor($r('app.color.field')).borderRadius(VRadius.field).height(130).onChange((v: string) => { this.tuning = v })
    Heading({ label: '模型单价' })
    Caption({ label: '单位为美元 / 百万 token。留空沿用模型目录价格。' })
    this.RateFields(this.prices)
    ForEach(this.periods, (tier: PriceTier, index: number) => {
      Column({ space: 10 }) {
        Row() {
          Heading({ label: '时段 ' + (index + 1) })
          Blank()
          VAction({
            label: '移除时段', danger: true,
            tap: () => { this.periods = this.periods.filter((v: PriceTier) => v !== tier) }
          })
        }.width('100%')
        TimeChoice({
          label: '开始', value: tier.start, optional: false,
          write: (v: string) => { tier.start = v; this.periods = this.periods.slice() }
        })
        TimeChoice({
          label: '结束', value: tier.end, optional: false,
          write: (v: string) => { tier.end = v; this.periods = this.periods.slice() }
        })
        this.RateFields(tier)
      }.width('100%').padding(VSpace.md).backgroundColor($r('app.color.secondarySurface')).borderRadius(VRadius.panel)
    })
    if (this.periods.length < 24) {
      VAction({ label: '添加计费时段', tap: () => { this.periods = this.periods.concat(new PriceTier({}, true)) } })
    }
    Caption({ label: '应用后，在服务商页面保存所有配置。' })
    Flex({ wrap: FlexWrap.Wrap }) {
      VAction({ label: '应用', mode: 'primary', tap: () => this.applyModel() })
      VAction({ mode: 'plain', label: '取消', tap: () => { this.selectedModel = ''; this.phase.clear() } })
    }
  }

  @Builder
  Editor() {
    Heading({ label: this.draft.id ? '编辑服务商' : '新增服务商' })
    if (!this.draft.id) {
      Row({ space: VSpace.sm }) {
        Text(this.providerTitle()).fontColor($r('app.color.ink')).fontSize(VType.body).wordBreak(WordBreak.BREAK_WORD).layoutWeight(1)
        VAction({ mode: 'plain', label: '选择服务商', tap: () => this.pickProvider() })
      }.width('100%')
    }
    InputLine({ label: '显示名称', value: this.draft.label, write: (v: string) => { this.draft.label = v }, limit: 64 })
    if (this.draft.kind === 'custom') {
      InputLine({
        label: '兼容 OpenAI 的 API 地址',
        value: this.draft.base,
        write: (v: string) => { this.draft.base = v },
        limit: 512
      })
    }
    TextInput({ text: this.draft.key, placeholder: this.draft.id ? 'API Key，留空保持不变' : 'API Key' })
      .type(InputType.Password).height(VSize.field).fontSize(VType.body).maxLength(512).borderRadius(VRadius.field)
      .backgroundColor($r('app.color.field')).fontColor($r('app.color.ink'))
      .onChange((v: string) => { this.draft.key = v })
    Caption({ label: '启用的模型 ID，多个以逗号或换行分隔' })
    TextArea({ text: this.draft.models, placeholder: '模型 ID' }).height(96).fontSize(VType.body).borderRadius(VRadius.field)
      .fontColor($r('app.color.ink')).backgroundColor($r('app.color.field'))
      .onChange((v: string) => { this.draft.models = v })
    if (this.draft.kind !== 'custom') {
      Search({ value: this.filter, placeholder: '按名称或 ID 搜索模型' }).height(VSize.field)
        .onChange((v: string) => { this.filter = v; this.limit = 20 })
      Caption({ label: '可选 ' + this.visibleModels().length + ' 项 · 单价为每百万 token 的美元费用' })
      ForEach(this.visibleModels().slice(0, this.limit), (model: Obj) => {
        Row({ space: 10 }) {
          Column({ space: 3 }) {
            Text(str(model, 'name') || str(model, 'id')).fontColor($r('app.color.ink')).fontSize(VType.body)
            if (this.modelDetails(model)) {
              Caption({ label: this.modelDetails(model) })
            }
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          VAction({ label: this.draft.modelIds().includes(str(model, 'id')) ? '已选' : '选择',
            tap: () => this.toggle(str(model, 'id')),
            mode: 'choice', active: this.draft.modelIds().includes(str(model, 'id')) })
        }.width('100%').padding({ left: 12, right: 4, top: 9, bottom: 3 })
          .backgroundColor($r('app.color.surface')).borderRadius(VRadius.panel)
      })
      if (this.limit < this.visibleModels().length) {
        VAction({ label: '显示更多模型', tap: () => { this.limit += 20 } })
      }
    }
    if (this.draft.modelIds().length) {
      Caption({ label: '选择模型以调整参数和分时计费' })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.draft.modelIds(), (id: string) => {
          VAction({ label: id, tap: () => this.configure(id) })
        })
      }
    }
    Row() {
      Blank()
      VAction({
        label: '取消', mode: 'plain',
        tap: () => { this.editing = false; this.draft = new ProviderDraft(); this.phase.clear() }
      })
      VAction({ label: '保存', tap: () => this.save(), mode: 'primary' })
    }.width('100%')
  }

  @Builder
  ProviderCard(provider: Obj) {
    Column({ space: 9 }) {
      Heading({ label: str(provider, 'label') })
      Caption({ label: str(provider, 'baseUrl') || str(provider, 'providerId') })
      Caption({ label: (flag(provider, 'apiKeySet') ? '密钥已配置' : '尚未配置密钥') + ' · ' +
        strings(provider, 'models').length + ' 个模型' })
      ForEach(strings(provider, 'models'), (model: string) => {
        Row({ space: VSpace.sm }) {
          Text(model).fontColor($r('app.color.ink')).fontSize(VType.body).wordBreak(WordBreak.BREAK_WORD).layoutWeight(1)
          if (flag(provider, 'apiKeySet')) {
            VAction({ mode: 'plain', label: '测试', tap: () => this.test(provider, model) })
          }
        }.width('100%')
      })
      Row() {
        Blank()
        VAction({ mode: 'plain', label: '编辑', tap: () => this.edit(provider) })
        VAction({
          label: '移除',
          tap: () => {
            confirmChange(this.getUIContext(), '移除服务商后，对应的模型路由也会失效。确定移除？', '移除', () => {
              this.phase.save(async () => {
                this.settings = await api.del('/llm/providers/' + str(provider, 'id'))
              }, '服务商已移除')
            })
          },
          mode: 'plain',
          danger: true
        })
      }.width('100%')
    }.width('100%').alignItems(HorizontalAlign.Start)
    Divider().color($r('app.color.line'))
  }

  @Builder
  Routes() {
    SectionTitle({ label: '分配模型', icon: $r('sys.symbol.rectangle_stack') })
    if (this.brokenRoutes().length) {
      Text('有 ' + this.brokenRoutes().length + ' 项功能的模型已移除。请重新选择模型，或清除失效的分配。')
        .fontSize(VType.label).lineHeight('22fp').fontColor($r('app.color.danger'))
      VAction({ label: '清除失效分配', tap: () => this.setRoute('', '', true) })
    }
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(Object.keys(ROUTES), (key: string) => {
        Column({ space: 6 }) {
          Row({ space: VSpace.sm }) {
            Column({ space: VSpace.xs }) {
              Text(ROUTES[key]).fontColor($r('app.color.ink')).fontSize(VType.body).fontWeight(FontWeight.Medium)
              Caption({ label: ROUTE_HINTS[key] })
              Text(this.routeTitle(key)).fontColor($r('app.color.deep')).fontSize(VType.control)
                .wordBreak(WordBreak.BREAK_WORD)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            SymbolGlyph(this.routingKey === key ? $r('sys.symbol.chevron_up') : $r('sys.symbol.chevron_down'))
              .fontColor([$r('app.color.subtle')]).fontSize(VType.control)
          }.width('100%').constraintSize({ minHeight: VSize.hit }).focusable(true).accessibilityGroup(true)
            .accessibilityText(ROUTES[key] + '，' + this.routeTitle(key) + (this.routingKey === key ? '，收起' : '，展开选择'))
            .onClick(() => { this.routingKey = this.routingKey === key ? '' : key })
          if (this.routingKey === key) {
            VAction({ label: key === 'default' ? '清除默认模型' : '跟随默认模型', tap: () => this.setRoute('', ''),
              mode: 'choice', active: this.isRoute(key, '', '') })
            ForEach(rows(this.settings, 'providers'), (provider: Obj) => {
              Caption({ label: str(provider, 'label') })
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(strings(provider, 'models'), (model: string) => {
                  VAction({ label: model, tap: () => this.setRoute(str(provider, 'id'), model),
                    mode: 'choice', active: this.isRoute(key, str(provider, 'id'), model) })
                })
              }
            })
          }
          Divider().color($r('app.color.line')).margin({ top: VSpace.xs })
        }.width(this.paneWidth >= 600 ? '50%' : '100%').alignItems(HorizontalAlign.Start)
          .padding({ top: VSpace.sm, bottom: VSpace.xs, right: this.paneWidth >= 600 ? VSpace.md : 0 })
      })
    }.width('100%')
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => {
        if (this.editing) this.load()
        else this.refresh()
      } })
      Refresh({ refreshing: $$this.refreshing }) {
        Scroll(this.scroll) {
          Column({ space: VSpace.md }) {
            if (this.selectedModel) {
              this.ModelEditor()
            } else if (this.editing) {
              this.Editor()
            } else {
              Column({ space: VSpace.sm }) {
                SectionTitle({ label: 'AI 使用说明', icon: $r('sys.symbol.wand_and_stars') })
                Text('使用 AI 功能时，Vital 会将相关的任务、笔记、记忆等必要内容发送给你选择的模型服务商。')
                  .fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.muted'))
                Text('请勿提供密码、验证码或他人隐私。AI 生成的内容可能有误，采纳前请核对。服务商可能按用量收费。')
                  .fontSize(VType.label).lineHeight('21fp').fontColor($r('app.color.muted'))
              }.width('100%').alignItems(HorizontalAlign.Start)
              Divider().color($r('app.color.line'))
              Row() {
                Heading({ label: '服务商' })
                Blank()
                VAction({ label: '新增服务商', tap: () => this.edit({}) })
              }.width('100%')
              ForEach(rows(this.settings, 'providers'), (provider: Obj) => {
                this.ProviderCard(provider)
              })
              if (rows(this.settings, 'providers').length) {
                this.Routes()
              } else {
                Caption({ label: '请添加模型服务商，再为助手选择默认模型。' })
              }
            }
          }.width('100%').constraintSize({ maxWidth: this.editing ? 660 : 900 }).alignItems(HorizontalAlign.Start)
            .padding(this.paneWidth >= 620 ? VSpace.xxl : VSpace.lg).enabled(!this.phase.saving && !this.refreshing)
        }.width('100%').height('100%').align(Alignment.Top).edgeEffect(VScroll.edge, VScroll.page)
      }.layoutWeight(1).width('100%').pullToRefresh(!this.phase.saving && !this.editing)
        .onRefreshing(() => this.refresh())
    }.height('100%').width('100%')
  }
}
