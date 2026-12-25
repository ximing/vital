import { api } from '../../core/Api'
import { Obj, rows, flag, str, num } from '../../core/Json'
import { guard } from '../../core/Guard'
import { allowLeave, Action, Caption, Heading, Feedback, RequestState, strings, stamp, confirmChange } from './Controls'
import { toggleScope } from './Models'

import { KINDS, SCOPES, LABELS } from './Copy'

function labelOf(key: string): string {
  return LABELS[key] || key
}

function memoryInfo(item: Obj): string {
  const scope = strings(item, 'scope').map((v: string) => SCOPES[v] || v).join('、')
  return (flag(item, 'manual') ? '手动' : '提炼自 ' + num(item, 'sourceCount') + ' 条活动') + '  ·  ' + scope
}

@Component
export struct AssistantPanel {
  @Prop entityId: string
  @Prop @Watch('load') revision: number
  @Prop @Watch('load') memory: boolean
  go: (route: string, id: string) => void = () => {}
  @State phase: RequestState = new RequestState()
  @State items: Obj[] = []
  @State executions: Obj[] = []
  @State schedule: Obj[] = []
  @State area: string = '提议'
  @State editing: boolean = false
  @State keyId: string = ''
  @State kind: string = ''
  @State scopes: string[] = []
  @State content: string = ''
  private scroll: Scroller = new Scroller()

  private original: string = ''

  private draftState(): string {
    return JSON.stringify([this.content, this.kind, this.scopes.join(',')])
  }

  aboutToAppear(): void {
    if (this.memory) {
      guard.set('memory', this.entityId, () =>
        allowLeave(this.getUIContext(), this.editing && this.original !== this.draftState(), this.phase.saving))
    }
    this.load()
  }

  aboutToDisappear(): void {
    if (this.memory) guard.clear('memory', this.entityId)
  }

  private load(): void {
    this.phase.load((): Promise<Obj[]> => {
      if (this.memory) return Promise.all([api.get('/agent/memory')])
      return Promise.all([api.get('/agent/actions?days=7'), api.get('/agent/executions?days=7'), api.get('/agent/schedule')])
    }, (result: Obj[]) => {
      if (this.memory) {
        const order = Object.keys(KINDS)
        this.items = rows(result[0]).sort((a: Obj, b: Obj) =>
          order.indexOf(str(a, 'kind')) - order.indexOf(str(b, 'kind')) ||
          str(b, 'updatedAt').localeCompare(str(a, 'updatedAt')))
      } else {
        this.items = rows(result[0]).sort((a: Obj, b: Obj) =>
          Number(str(b, 'feedback') === 'pending') - Number(str(a, 'feedback') === 'pending'))
        this.executions = rows(result[1])
        this.schedule = rows(result[2])
      }
    })
  }

  private edit(item: Obj): void {
    this.phase.clear()
    this.keyId = str(item, 'id')
    this.kind = str(item, 'kind', 'preference')
    this.scopes = this.keyId ? strings(item, 'scope') : ['all']
    this.content = str(item, 'content')
    this.original = this.draftState()
    this.editing = true
    this.scroll.scrollEdge(Edge.Top)
  }

  private save(): void {
    this.phase.save(async () => {
      if (!this.content.trim()) throw new Error('请输入记忆内容')
      const data: Obj = { kind: this.kind, scope: this.scopes, content: this.content.trim() }
      if (this.keyId) await api.patch('/agent/memory/' + this.keyId, data)
      else await api.post('/agent/memory', data)
      this.editing = false
    })
  }

  private run(capability: string): void {
    this.phase.save(async () => {
      const res = await api.post(capability === 'outcome.cluster' ? '/agent/cluster' : '/agent/memory/distill')
      if (str(res, 'status') !== 'queued') throw new Error('任务未排队，请检查 AI 模型配置')
    }, '已加入队列，可在执行记录中查看进度')
  }

  private decide(item: Obj, state: string): void {
    this.phase.save(async () => {
      await api.post('/agent/actions/' + str(item, 'id') + '/feedback', { feedback: state })
    }, labelOf(state))
  }

  private openTarget(row: Obj): void {
    const target = str(row, 'targetType')
    const route = target === 'outcome' ? 'thread' : target === 'habit' ? 'habits' : target
    if (['thread', 'habits', 'task', 'report'].includes(route)) this.go(route, str(row, 'targetId'))
  }

  @Builder
  Editor() {
    Heading({ label: this.keyId ? '编辑记忆' : '新记忆' })
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(Object.keys(KINDS), (key: string) => {
        Action({ label: KINDS[key], tap: () => { this.kind = key }, active: this.kind === key })
      })
    }
    TextArea({ text: this.content, placeholder: '希望助手记住什么？' })
      .height(140).fontColor($r('app.color.ink')).backgroundColor($r('app.color.mutedSurface'))
      .maxLength(300).onChange((text: string) => { this.content = text })
    Caption({ label: '使用范围' })
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(Object.keys(SCOPES), (key: string) => {
        Action({
          label: SCOPES[key],
          tap: () => { this.scopes = toggleScope(this.scopes, key) },
          active: this.scopes.includes(key)
        })
      })
    }
    Row() {
      Action({ label: '保存', tap: () => this.save(), active: true })
      Action({ label: '取消', tap: () => { this.editing = false; this.phase.clear() } })
    }
  }

  @Builder
  Memories() {
    Row() {
      Action({ label: '新建记忆', tap: () => this.edit({}), active: true })
      Action({ label: '提炼记忆', tap: () => this.run('memory.distill') })
    }
    if (this.items.length === 0 && !this.phase.loading) {
      Caption({ label: '添加一条偏好或纠正，让助手了解你的习惯。' })
    }
    ForEach(this.items, (item: Obj) => {
      Column({ space: 9 }) {
        Caption({ label: KINDS[str(item, 'kind')] + ' · ' + memoryInfo(item) })
        Text(str(item, 'content')).fontColor($r('app.color.ink')).fontSize(16).lineHeight(24)
        Row() {
          Action({ label: '编辑', tap: () => this.edit(item) })
          Action({
            label: '删除',
            tap: () => {
              confirmChange(this.getUIContext(), '确定删除这条记忆？', '删除', () => {
                this.phase.save(async () => { await api.del('/agent/memory/' + str(item, 'id')) }, '已删除')
              })
            },
            active: false,
            danger: true
          })
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(18)
        .backgroundColor($r('app.color.surface'))
    })
  }

  @Builder
  Proposals() {
    if (!this.items.length && !this.phase.loading) {
      Caption({ label: '近 7 天没有提议。' })
    }
    ForEach(this.items, (item: Obj) => {
      Column({ space: 9 }) {
        Caption({ label: labelOf(str(item, 'actionType')) + '  ·  ' + stamp(str(item, 'createdAt')) })
        if (str(item, 'targetName')) {
          Text(str(item, 'targetName')).fontColor($r('app.color.deep')).fontSize(16)
            .onClick(() => this.openTarget(item))
        }
        Text(str(item, 'payloadSummary')).fontColor($r('app.color.ink')).fontSize(16).lineHeight(24)
        if (str(item, 'feedback') === 'pending') {
          Row() {
            Action({ label: '采纳', tap: () => this.decide(item, 'accepted'), active: true })
            Action({ label: '忽略', tap: () => this.decide(item, 'dismissed') })
          }
        } else {
          Caption({ label: labelOf(str(item, 'feedback')) })
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(18)
        .backgroundColor($r('app.color.surface'))
    })
  }

  @Builder
  Runs() {
    if (!this.executions.length && !this.phase.loading) {
      Caption({ label: '近 7 天没有执行记录。' })
    }
    ForEach(this.executions, (item: Obj) => {
      Column({ space: 7 }) {
        Heading({ label: labelOf(str(item, 'capability')) + ' · ' + labelOf(str(item, 'status')) })
        Caption({ label: str(item, 'resultSummary') || str(item, 'reason') || '暂无结果摘要' })
        Caption({
          label: stamp(str(item, 'createdAt')) + '  ' + (num(item, 'durationMs') ? num(item, 'durationMs') + ' ms' : '')
        })
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(18)
        .backgroundColor($r('app.color.surface'))
    })
  }

  @Builder
  Schedules() {
    ForEach(this.schedule, (item: Obj) => {
      Column({ space: 8 }) {
        Heading({ label: labelOf(str(item, 'capability')) + ' · ' + labelOf(str(item, 'status')) })
        Caption({
          label: '待处理 ' + num(item, 'pendingCount') + ' · 上次成功 ' + (stamp(str(item, 'lastSucceededAt')) || '无')
        })
        Flex({ wrap: FlexWrap.Wrap }) {
          Action({ label: '立即执行', tap: () => this.run(str(item, 'capability')), active: true })
          if (num(item, 'pendingCount') > 0) {
            Action({
              label: '取消待处理',
              tap: () => {
                confirmChange(this.getUIContext(), '取消这项待处理调度？', '确认', () => {
                  this.phase.save(async () => {
                    await api.post('/agent/schedule/' + str(item, 'capability') + '/cancel')
                  }, '已取消待处理调度')
                })
              },
              active: false,
              danger: true
            })
          }
        }
      }.width('100%').alignItems(HorizontalAlign.Start).padding(14).borderRadius(18)
        .backgroundColor($r('app.color.surface'))
    })
  }

  build() {
    Column() {
      Feedback({ phase: this.phase, retry: () => this.load() })
      Scroll(this.scroll) {
        Column({ space: 12 }) {
          if (this.memory) {
            if (this.editing) {
              this.Editor()
            } else {
              this.Memories()
            }
          } else {
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(['提议', '执行记录', '调度'], (area: string) => {
                Action({ label: area, tap: () => { this.area = area }, active: this.area === area })
              })
            }
            if (this.area === '提议') {
              this.Proposals()
            } else if (this.area === '执行记录') {
              this.Runs()
            } else {
              this.Schedules()
            }
          }
        }.padding(14).width('100%').constraintSize({ maxWidth: 720 })
          .alignItems(HorizontalAlign.Start).enabled(!this.phase.saving)
      }.layoutWeight(1).width('100%').align(Alignment.Top)
    }.width('100%').height('100%')
  }
}
