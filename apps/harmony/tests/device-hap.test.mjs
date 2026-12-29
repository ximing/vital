import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  STORE_BUNDLE, TEST_BUNDLE, TEST_CLIENT_ID, prepareDeviceProject, profileAcceptsPush, harmonyRoot,
} from '../scripts/device-hap.mjs'

test('the device copy takes the test bundle and Client ID without editing the store source', () => {
  const project = mkdtempSync(join(tmpdir(), 'vital-device-id-'))
  try {
    prepareDeviceProject(harmonyRoot, project, 108)
    const app = JSON.parse(readFileSync(join(project, 'AppScope/app.json5'), 'utf8')).app
    assert.equal(app.bundleName, TEST_BUNDLE)
    assert.equal(app.versionCode, 108)
    const shortcuts = JSON.parse(readFileSync(join(project, 'entry/src/main/resources/base/profile/shortcuts_config.json'), 'utf8'))
    const names = shortcuts.shortcuts.flatMap(item => item.wants.map(want => want.bundleName))
    assert.ok(names.length >= 4)
    assert.ok(names.every(name => name === TEST_BUNDLE))
    const { module } = JSON.parse(readFileSync(join(project, 'entry/src/main/module.json5'), 'utf8'))
    assert.deepEqual(module.metadata, [{ name: 'client_id', value: TEST_CLIENT_ID }])
    assert.ok(!module.requestPermissions.some(item => item.name === 'ohos.permission.READ_WHOLE_CALENDAR'))
    const store = JSON.parse(readFileSync(join(harmonyRoot, 'AppScope/app.json5'), 'utf8')).app
    assert.equal(store.bundleName, STORE_BUNDLE)
    assert.equal(store.versionCode, 100)
  } finally {
    rmSync(project, { recursive: true, force: true })
  }
})

test('a test profile must carry Push Kit and must not grant calendar access', () => {
  const profile = {
    type: 'debug',
    'bundle-info': { 'bundle-name': TEST_BUNDLE, 'app-identifier': TEST_CLIENT_ID },
    'app-services-capabilities': { 'com.huawei.service.push.base_service': {}, 'com.huawei.service.iap': {} },
    acls: {},
  }
  assert.equal(profileAcceptsPush(profile)['bundle-info']['bundle-name'], TEST_BUNDLE)
  assert.throws(() => profileAcceptsPush({
    ...profile,
    'app-services-capabilities': { 'com.huawei.service.iap': {} },
  }))
})
