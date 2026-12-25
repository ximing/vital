import { api } from '../../core/Api'
import { Obj, obj, str, rows } from '../../core/Json'
import { Action, Caption, Heading, InputLine, TimeChoice, Feedback, RequestState, strings, confirmChange } from './Controls'
import { ProviderDraft, PriceTier, parseSettings } from './Models'
import { ROUTES, RATES } from './Copy'

@Component
export struct Providers {
  track: (dirty: () => boolean) => void = () => {}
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
  private previousBase: string = ''
  private scroll: Scroller = new Scroller()

  aboutToAppear(): void {
    this.settings = obj(api.user, 'llm')
    this.track(() => this.editing && (!!this.selectedModel || JSON.stringify(this.draft) !== this.original))
    this.load()
  }

  private load(): void {
    this.phase.load(() => Promise.all([api.get('/llm/catalog')]), (responses: Obj[]) => {
      this.catalog = rows(responses[0], 'providers')
    })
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
    this.previousBase = draft.base
    this.draft = draft
    this.original = JSON.stringify(draft)
    this.selectedModel = ''
    this.filter = ''
    this.editing = true
    this.phase.clear()
    this.scroll.scrollEdge(Edge.Top)
  }

  private choose(item: Obj): void {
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
    const term = this.filter.toLowerCase().trim()
    return rows(provider, 'models').filter((model: Obj) =>
      (str(model, 'name') + ' ' + str(model, 'id')).toLowerCase().includes(term)).slice(0, 20)
  }

  private toggle(model: string): void {
    const ids = this.draft.modelIds()
    this.draft.models = (ids.includes(model) ? ids.filter((id: string) => id !== model) : ids.concat(model)).join(', ')
  }

  private save(): void {
    this.phase.save(async () => {
      const body = this.draft.payload()
      if (this.draft.id && this.draft.kind === 'custom' && this.draft.base.trim() !== this.previousBase && !this.draft.key.trim()) {
        throw new Error('更换服务地址时请重新输入 API Key')
      }
      this.settings = this.draft.id ? await api.patch('/llm/providers/' + this.draft.id, body) :
        await api.post('/llm/providers', body)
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
    if (!model || !provider) return capability === 'default' ? '未配置' : '跟随默认模型'
    return str(provider, 'label') + ' · ' + model
  }

  private setRoute(provider: string, model: string): void {
    this.phase.save(async () => {
      const routing = JSON.parse(JSON.stringify(obj(this.settings, 'routing'))) as Obj
      const target: Obj = { providerId: provider, model: model }
      routing[this.routingKey] = model ? target : null
      this.settings = await api.put('/llm/routing', { routing: routing })
      this.routingKey = ''
    })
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
      Row({ space: 8 }) {
        Text(RATES[key]).fontSize(15).fontColor($r('app.color.ink')).width(70)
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
    TextArea({ text: this.tuning }).fontSize(14).fontColor($r('app.color.ink'))
      .backgroundColor($r('app.color.mutedSurface')).height(130).onChange((v: string) => { this.tuning = v })
    Heading({ label: '模型单价' })
    Caption({ label: '单位为美元 / 百万 token。留空沿用模型目录价格。' })
    this.RateFields(this.prices)
    ForEach(this.periods, (tier: PriceTier, index: number) => {
      Column({ space: 10 }) {
        Row() {
          Heading({ label: '时段 ' + (index + 1) })
          Blank()
          Action({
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
      }.width('100%').padding(12).backgroundColor($r('app.color.surface')).borderRadius(14)
    })
    if (this.periods.length < 24) {
      Action({ label: '添加计费时段', tap: () => { this.periods = this.periods.concat(new PriceTier({}, true)) } })
    }
    Caption({ label: '应用后，在服务商页面保存所有配置。' })
    Flex({ wrap: FlexWrap.Wrap }) {
      Action({ label: '应用', active: true, tap: () => this.applyModel() })
      Action({ label: '取消', tap: () => { this.selectedModel = ''; this.phase.clear() } })
    }
  }

  @Builder
  Editor() {
    Heading({ label: this.draft.id ? '编辑服务商' : '新增服务商' })
    if (!this.draft.id) {
      Flex({ wrap: FlexWrap.Wrap }) {
        Action({ label: '自定义', tap: () => this.choose({}), active: this.draft.kind === 'custom' })
        ForEach(this.catalog, (provider: Obj) => {
          Action({
            label: str(provider, 'name'),
            tap: () => this.choose(provider),
            active: this.draft.kind === str(provider, 'id')
          })
        })
      }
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
      .type(InputType.Password).maxLength(512).borderRadius(12)
      .backgroundColor($r('app.color.mutedSurface')).fontColor($r('app.color.ink'))
      .onChange((v: string) => { this.draft.key = v })
    Caption({ label: '启用的模型 ID，多个以逗号或换行分隔' })
    TextArea({ text: this.draft.models, placeholder: '模型 ID' }).height(96)
      .fontColor($r('app.color.ink')).backgroundColor($r('app.color.mutedSurface'))
      .onChange((v: string) => { this.draft.models = v })
    if (this.draft.kind !== 'custom') {
      InputLine({ label: '搜索可选模型，显示前 20 项', value: this.filter, write: (v: string) => { this.filter = v } })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.visibleModels(), (model: Obj) => {
          Action({
            label: str(model, 'id'),
            tap: () => this.toggle(str(model, 'id')),
            active: this.draft.modelIds().includes(str(model, 'id'))
          })
        })
      }
    }
    if (this.draft.modelIds().length) {
      Caption({ label: '选择模型以调整参数和分时计费' })
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.draft.modelIds(), (id: string) => {
          Action({ label: id, tap: () => this.configure(id) })
        })
      }
    }
    Row() {
      Action({ label: '保存', tap: () => this.save(), active: true })
      Action({
        label: '取消',
        tap: () => { this.editing = false; this.draft = new ProviderDraft(); this.phase.clear() }
      })
    }
  }

  @Builder
  ProviderCard(provider: Obj) {
    Column({ space: 9 }) {
      Heading({ label: str(provider, 'label') })
      Caption({ label: str(provider, 'baseUrl') || str(provider, 'providerId') })
      ForEach(strings(provider, 'models'), (model: string) => {
        Row({ space: 8 }) {
          Text(model).fontColor($r('app.color.ink')).fontSize(15).layoutWeight(1)
          Action({ label: '测试', tap: () => this.test(provider, model) })
        }.width('100%')
      })
      Row() {
        Action({ label: '编辑', tap: () => this.edit(provider) })
        Action({
          label: '移除',
          tap: () => {
            confirmChange(this.getUIContext(), '移除服务商后，对应的模型路由也会失效。确定移除？', '移除', () => {
              this.phase.save(async () => {
                this.settings = await api.del('/llm/providers/' + str(provider, 'id'))
              }, '服务商已移除')
            })
          },
          active: false,
          danger: true
        })
      }
    }.width('100%').padding(14).backgroundColor($r('app.color.surface')).borderRadius(16)
      .alignItems(HorizontalAlign.Start)
  }

  @Builder
  Routes() {
    Heading({ label: '分配模型' })
    ForEach(Object.keys(ROUTES), (key: string) => {
      Column({ space: 6 }) {
        Column({ space: 6 }) {
          Text(ROUTES[key]).fontColor($r('app.color.ink')).fontSize(16).fontWeight(FontWeight.Medium)
          Caption({ label: this.routeTitle(key) })
        }.width('100%').alignItems(HorizontalAlign.Start)
          .onClick(() => { this.routingKey = this.routingKey === key ? '' : key })
        if (this.routingKey === key) {
          Action({ label: key === 'default' ? '清除默认模型' : '跟随默认模型', tap: () => this.setRoute('', '') })
          ForEach(rows(this.settings, 'providers'), (provider: Obj) => {
            Caption({ label: str(provider, 'label') })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(strings(provider, 'models'), (model: string) => {
                Action({ label: model, tap: () => this.setRoute(str(provider, 'id'), model) })
              })
            }
          })
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14)
        .backgroundColor($r('app.color.surface')).borderRadius(16)
    })
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Scroll(this.scroll) {
        Column({ space: 13 }) {
          if (this.selectedModel) {
            this.ModelEditor()
          } else if (this.editing) {
            this.Editor()
          } else {
            Action({ label: '新增服务商', tap: () => this.edit({}), active: true })
            ForEach(rows(this.settings, 'providers'), (provider: Obj) => {
              this.ProviderCard(provider)
            })
            if (rows(this.settings, 'providers').length) {
              this.Routes()
            } else {
              Caption({ label: '请添加模型服务商，再为助手选择默认模型。' })
            }
          }
        }.width('100%').constraintSize({ maxWidth: 640 }).alignItems(HorizontalAlign.Start)
          .padding(14).enabled(!this.phase.saving)
      }.width('100%').layoutWeight(1).align(Alignment.Top)
    }.height('100%').width('100%')
  }
}
