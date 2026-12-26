import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

// Export launcher and web formats from the same square artwork. Requires ImageMagick 7.
// The native macOS iconset includes one system-sized margin. Mobile icons stay full bleed.
const root = fileURLToPath(new URL('../../../', import.meta.url));
const source = join(root, 'apps/harmony/AppScope/resources/base/media/logo.png');
const desktop = join(root, 'apps/desktop/src-tauri/icons');
const web = join(root, 'apps/web/public');
const temp = mkdtempSync(join(tmpdir(), 'app-icons-'));
const rounded = join(temp, 'rounded.png');
const magick = (...args) => execFileSync('magick', args);
const png = (file, size, base = rounded) =>
  magick(base, '-resize', size + 'x' + size, '-strip', 'PNG32:' + file);
const ico = (file, sizes) =>
  magick(rounded, '-strip', '-define', 'icon:auto-resize=' + sizes, file);
function svg(file) {
  const icon = magick(rounded, '-resize', '128x128', '-strip', 'PNG32:-').toString('base64');
  writeFileSync(
    file,
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" width="128" height="128"><image width="128" height="128" href="data:image/png;base64,' +
      icon +
      '"/></svg>\n',
  );
}
function mac() {
  const folder = join(temp, 'App.iconset');
  mkdirSync(folder);
  for (const n of [16, 32, 128, 256, 512]) {
    for (const scale of [1, 2]) {
      const s = n * scale;
      const name = 'icon_' + n + 'x' + n + (scale === 2 ? '@2x' : '') + '.png';
      magick(
        rounded,
        '-resize',
        String(Math.round(s * 0.81)),
        '-gravity',
        'center',
        '-background',
        'none',
        '-extent',
        s + 'x' + s,
        '-strip',
        'PNG32:' + join(folder, name),
      );
    }
  }
  execFileSync('iconutil', ['-c', 'icns', '-o', join(desktop, 'icon.icns'), folder]);
}
try {
  magick(
    source,
    '(',
    '-size',
    '1024x1024',
    'xc:none',
    '-fill',
    'white',
    '-draw',
    'roundrectangle 0,0 1023,1023 222,222',
    ')',
    '-alpha',
    'set',
    '-compose',
    'DstIn',
    '-composite',
    '-strip',
    'PNG32:' + rounded,
  );
  for (const name of ['16x16', '32x32', '128x128', '128x128@2x', '256x256', 'icon']) {
    const size = name === 'icon' ? 512 : parseInt(name) * (name.endsWith('@2x') ? 2 : 1);
    png(join(desktop, name + '.png'), size);
  }
  ico(join(desktop, 'icon.ico'), '256,128,96,64,48,32,24,16');
  if (process.platform === 'darwin') mac();
  const mobile = join(root, 'apps/mobile/assets');
  copyFileSync(source, join(mobile, 'icon.png'));
  // Leave the launcher mask and the adaptive icon's motion area to Android.
  magick(
    source,
    '-resize',
    '752x752',
    '-virtual-pixel',
    'edge',
    '-define',
    'distort:viewport=1024x1024-136-136',
    '-distort',
    'SRT',
    '0',
    '+repage',
    '-strip',
    'PNG24:' + join(mobile, 'adaptive-icon.png'),
  );
  png(join(mobile, 'splash-icon.png'), 1024, source);
  ico(join(web, 'favicon.ico'), '48,32,16');
  svg(join(web, 'favicon.svg'));
  png(join(web, 'favicon.png'), 128);
  png(join(web, 'apple-touch-icon.png'), 180, source);
  for (const n of [192, 512]) png(join(web, 'pwa-' + n + '.png'), n, source);
  for (const n of [16, 32, 48, 128]) png(join(root, 'apps/extension/assets/icon-' + n + '.png'), n);
  for (const n of [128, 512])
    png(join(root, 'apps/extension/store-listing/assets/icon-' + n + '.png'), n);
  // Keep the menu bar template monochrome on light and dark systems.
  magick(
    source,
    '-colorspace',
    'gray',
    '-threshold',
    '75%',
    '-negate',
    '-alpha',
    'copy',
    '-channel',
    'RGB',
    '-fill',
    'black',
    '-colorize',
    '100',
    '+channel',
    '-resize',
    '64x64',
    '-strip',
    'PNG32:' + join(desktop, 'tray.png'),
  );
  const fonts = join(web, 'fonts');
  mkdirSync(fonts, { recursive: true });
  for (const file of ['sora-latin-wght-normal.woff2', 'OFL.txt']) {
    copyFileSync(join(root, 'packages/tokens/fonts', file), join(fonts, file));
  }
} finally {
  rmSync(temp, { recursive: true, force: true });
}
