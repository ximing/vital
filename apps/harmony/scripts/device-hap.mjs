// Mate 80 test package. The store bundle stays plus.aimo.vitalos in source.
// This script only rewrites a temporary copy, then signs it with the test profile.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

export const STORE_BUNDLE = 'plus.aimo.vitalos'
export const TEST_BUNDLE = 'plus.aimo.vitalos.test'
// AppGallery Connect shows this as the test application's Client ID. It is not the store app id.
export const TEST_CLIENT_ID = '6917625518071384956'
export const PUSH_SERVICE = 'com.huawei.service.push.base_service'
const CALENDAR = 'ohos.permission.READ_WHOLE_CALENDAR'

const here = dirname(fileURLToPath(import.meta.url))
export const harmonyRoot = resolve(here, '..')

function editJson(path, edit) {
  const json = JSON.parse(readFileSync(path, 'utf8'))
  edit(json)
  writeFileSync(path, JSON.stringify(json, null, 2) + '\n')
}

export function profileAcceptsPush(profile) {
  const bundle = profile?.['bundle-info']?.['bundle-name']
  const services = profile?.['app-services-capabilities'] ?? {}
  assert.equal(profile?.type, 'debug', 'Test installs need a debug profile')
  assert.equal(bundle, TEST_BUNDLE, 'Profile bundle does not match the test package')
  assert.equal(profile?.['bundle-info']?.['app-identifier'], TEST_CLIENT_ID, 'Profile app id does not match the test Client ID')
  assert.ok(Object.prototype.hasOwnProperty.call(services, PUSH_SERVICE), 'Profile has no Push Kit service')
  const acls = profile?.acls?.['allowed-acls'] ?? []
  assert.ok(!acls.includes(CALENDAR), 'This test profile cannot grant calendar access')
  return profile
}

export function prepareDeviceProject(root, project, versionCode) {
  assert.ok(Number.isInteger(versionCode) && versionCode > 0, 'versionCode must be a positive integer')
  for (const name of [
    'hvigor/hvigor-config.json5', 'hvigorfile.ts', 'oh-package.json5', 'scripts/build.sh',
    'AppScope/app.json5', 'AppScope/resources', 'entry/src', 'entry/build-profile.json5',
    'entry/oh-package.json5', 'entry/hvigorfile.ts',
  ]) {
    cpSync(join(root, name), join(project, name), {
      recursive: true,
      filter: file => !/\.(p12|p7b|key|cer|pem|env|jks)$/i.test(file),
    })
  }
  const buildProfile = JSON.parse(readFileSync(join(root, 'build-profile.json5'), 'utf8'))
  buildProfile.app.signingConfigs = []
  for (const product of buildProfile.app.products) delete product.signingConfig
  writeFileSync(join(project, 'build-profile.json5'), JSON.stringify(buildProfile, null, 2) + '\n')

  editJson(join(project, 'AppScope/app.json5'), ({ app }) => {
    assert.equal(app.bundleName, STORE_BUNDLE)
    app.bundleName = TEST_BUNDLE
    app.versionCode = versionCode
  })
  editJson(join(project, 'entry/src/main/resources/base/profile/shortcuts_config.json'), (config) => {
    const wants = config.shortcuts.flatMap(item => item.wants ?? [])
    assert.ok(wants.length > 0, 'Missing shortcuts')
    for (const want of wants) {
      assert.equal(want.bundleName, STORE_BUNDLE)
      want.bundleName = TEST_BUNDLE
    }
  })
  editJson(join(project, 'entry/src/main/module.json5'), ({ module }) => {
    module.metadata = [{ name: 'client_id', value: TEST_CLIENT_ID }]
    module.requestPermissions = module.requestPermissions.filter(item => item.name !== CALENDAR)
    assert.ok(!JSON.stringify(module).includes(CALENDAR))
    const schemes = module.abilities.flatMap(ability => ability.skills ?? []).flatMap(skill => skill.uris ?? [])
    assert.ok(schemes.some(uri => uri.scheme === 'vital'), 'Keep the store login scheme')
  })
  const source = JSON.parse(readFileSync(join(root, 'AppScope/app.json5'), 'utf8'))
  assert.equal(source.app.bundleName, STORE_BUNDLE, 'Source bundle must stay the store package')
  return project
}

function readProfile(path) {
  const raw = execFileSync('openssl', ['cms', '-inform', 'DER', '-in', path, '-verify', '-noverify'], {
    stdio: ['ignore', 'pipe', 'ignore'],
  })
  const text = raw.toString('utf8')
  return JSON.parse(text.slice(text.indexOf('{'), text.lastIndexOf('}') + 1))
}

function sign(unsigned, output, profilePath) {
  profileAcceptsPush(readProfile(profilePath))
  const keys = join(homedir(), '.config/aimo/harmony-debug')
  const ide = process.env.DEVECO_HOME || '/Applications/DevEco-Studio.app/Contents'
  const java = join(ide, 'jbr/Contents/Home/bin/java')
  const jar = join(process.env.DEVECO_SDK_HOME || join(ide, 'sdk'), 'default/openharmony/toolchains/lib/hap-sign-tool.jar')
  const password = readFileSync(join(keys, '.p12-pass'), 'utf8').replace(/\r?\n$/, '')
  assert.ok(password && !/[\r\n\0]/.test(password), 'Expected a single-line debug keystore password')
  const work = mkdtempSync(join(tmpdir(), 'vital-device-sign-'))
  try {
    const args = [
      '-jar', jar, 'sign-app', '-mode', 'localSign', '-keyAlias', 'aimo-debug',
      '-keyPwd', password, '-appCertFile', join(keys, 'aimo-debug-chain.cer'),
      '-profileFile', profilePath, '-inFile', unsigned, '-signAlg', 'SHA256withECDSA',
      '-keystoreFile', join(keys, 'aimo-debug.p12'), '-keystorePwd', password,
      '-outFile', join(work, 'out.hap'), '-compatibleVersion', '20',
    ]
    const argFile = join(work, 'sign.args')
    writeFileSync(argFile, args.map(value => JSON.stringify(value)).join('\n'), { mode: 0o600 })
    execFileSync(java, ['@' + argFile], { stdio: 'inherit' })
    execFileSync(java, ['-jar', jar, 'verify-app', '-inFile', join(work, 'out.hap'),
      '-outCertChain', join(work, 'verified.cer'), '-outProfile', join(work, 'verified.p7b')], { stdio: 'inherit' })
    const packed = execFileSync('unzip', ['-p', join(work, 'out.hap'), 'module.json'])
    const { app, module } = JSON.parse(packed.toString('utf8'))
    assert.equal(app.bundleName, TEST_BUNDLE)
    const client = (module.metadata ?? []).find(item => item.name === 'client_id')
    assert.equal(client?.value, TEST_CLIENT_ID)
    assert.ok(!(module.requestPermissions ?? []).some(item => item.name === CALENDAR))
    mkdirSync(dirname(output), { recursive: true })
    cpSync(join(work, 'out.hap'), output)
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
}

function main() {
  const args = process.argv.slice(2)
  const versionFlag = args.indexOf('--version-code')
  assert.ok(versionFlag >= 0 && args[versionFlag + 1], 'Usage: node scripts/device-hap.mjs --version-code <n> [--prepare-only]')
  const versionCode = Number(args[versionFlag + 1])
  const prepareOnly = args.includes('--prepare-only')
  const project = mkdtempSync(join(tmpdir(), 'vital-device-'))
  prepareDeviceProject(harmonyRoot, project, versionCode)
  if (prepareOnly) {
    console.log(project)
    return
  }
  try {
    execFileSync('bash', ['scripts/build.sh'], {
      cwd: project, stdio: 'inherit', env: { ...process.env, BUILD_MODE: 'debug' },
    })
    const unsigned = join(project, 'entry/build/default/outputs/default/entry-default-unsigned.hap')
    const profile = process.env.VITAL_TEST_PROFILE
      || join(homedir(), '.config/aimo/harmony-debug/device-test/plus.aimo.vitalos.test.p7b')
    const output = join(harmonyRoot, 'release/Mate80', `Vital-${versionCode}-Mate80.hap`)
    sign(unsigned, output, profile)
    console.log(output)
  } finally {
    rmSync(project, { recursive: true, force: true })
  }
}

if (resolve(process.argv[1] ?? '') === fileURLToPath(import.meta.url)) main()
