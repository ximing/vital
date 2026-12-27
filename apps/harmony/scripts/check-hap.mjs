import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { readdirSync, readFileSync } from 'node:fs'

const out = 'entry/build/default/outputs/default'
const path = process.argv[2] || out + '/' + readdirSync(out).find(name => name.endsWith('.hap'))
const read = file => execFileSync('unzip', ['-p', path, file], { maxBuffer: 32 * 1024 * 1024 })
const { app, module } = JSON.parse(read('module.json'))
const expected = JSON.parse(readFileSync('AppScope/app.json5', 'utf8')).app
assert.equal(app.bundleName, 'plus.aimo.vitalos')
assert.equal(app.bundleName, expected.bundleName)
assert.equal(app.versionName, expected.versionName)
assert.equal(app.versionCode, expected.versionCode)
assert.equal(app.configuration, expected.configuration)
assert.deepEqual(JSON.parse(read('resources/base/profile/configuration.json')),
  JSON.parse(readFileSync('AppScope/resources/base/profile/configuration.json', 'utf8')))
assert.equal(app.minAPIVersion % 100, 20)
assert.equal(module.type, 'entry')
assert.equal(module.mainElement, 'EntryAbility')
assert.deepEqual([...module.deviceTypes].sort(), ['phone', 'tablet'])
const ability = module.abilities.find(a => a.name === module.mainElement)
assert.equal(ability.launchType, 'singleton')
const push = ability.skills.find(s => s.actions.includes(''))
assert.deepEqual(push.uris.filter(u => u.scheme === 'vital').map(u => u.host).sort(), ['day', 'task', 'today'])
assert.ok(!ability.skills.find(s => s.actions.includes('ohos.want.action.home')).uris?.length)
assert.ok(!ability.orientation || ability.orientation === 'unspecified')
assert.deepEqual(module.requestPermissions.map(p => p.name).sort(), [
  'ohos.permission.APPROXIMATELY_LOCATION',
  'ohos.permission.INTERNET',
  'ohos.permission.KEEP_BACKGROUND_RUNNING',
  'ohos.permission.READ_WHOLE_CALENDAR'
])
assert.deepEqual(JSON.parse(read('resources/base/profile/main_pages.json')).src, ['pages/Index'])
const abc = read('ets/modules.abc')
const origin = readFileSync('entry/src/main/ets/core/Api.ets', 'utf8')
  .match(/export const origin: string = '([^']+)'/)?.[1]
assert.ok(origin && abc.includes(origin), 'Bundle does not contain the configured API origin')
if (app.buildMode === 'release') {
  assert.equal(new URL(origin).protocol, 'https:', 'Release builds must use HTTPS')
}
if (process.env.VITAL_EXPECT_ORIGIN) {
  assert.equal(origin, process.env.VITAL_EXPECT_ORIGIN, 'Unexpected API origin for this build')
}
const entries = execFileSync('unzip', ['-Z1', path], { encoding: 'utf8' }).split('\n')
assert.ok(!entries.some(file => /\.(p12|p7b|key|cer|pem|pwd|csr|jks|env|apk)$|(?:^|\/)(?:agconnect-services|account)\.json$/i.test(file)))
console.log(path, app.versionName, app.buildMode, module.deviceTypes.join('/'), 'OK')
