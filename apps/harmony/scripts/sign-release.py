"""Local DevEco release signing and verification. Run via scripts/sign-release.sh."""

import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import zipfile
from email.utils import parsedate_to_datetime
from pathlib import Path

BUNDLE = 'plus.aimo.vitalos'
APP_ID = '6917625475823718320'
ORIGIN = 'https://vital.aimo.plus'
CALENDAR = 'ohos.permission.READ_WHOLE_CALENDAR'
ALIAS = 'vital-release'
ENTRY = 'entry-default.hap'
UNSIGNED = Path('build/outputs/default/harmony-default-unsigned.app')
JAVA = Path(os.environ['JAVA_HOME']) / 'bin'
JAR = Path(os.environ['DEVECO_SDK_HOME']) / 'default/openharmony/toolchains/lib/hap-sign-tool.jar'
CERT = re.compile(rb'-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----', re.S)


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def run(command, message, data=b''):
    # Never forward tool output. SDK diagnostics can include raw command options or profile content.
    result = subprocess.run(command, input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    require(result.returncode == 0, message)
    return result.stdout


def signer(command, *args):
    # The JDK reads its argument file from a pipe. No password in argv, environment or a disk file.
    values = ['-jar', JAR, command, *args]
    options = ''.join(json.dumps(str(arg), ensure_ascii=False) + '\n' for arg in values)
    run([JAVA / 'java', '@/dev/stdin'], 'DevEco ' + command + ' failed. Check the selected release material.', options.encode())


def certificates(data):
    chunks = CERT.findall(data)
    if not chunks:
        chunks = [data]
    return [base64.b64decode(b''.join(c.split()), altchars=b'-_', validate=True) for c in chunks]


def public_key(der):
    return run(['/usr/bin/openssl', 'x509', '-inform', 'DER', '-pubkey', '-noout'],
               'Invalid release certificate.', der)


class Release:
    def __init__(self, temp, signing):
        self.temp = temp
        keys = Path(os.getenv('VITAL_RELEASE_KEYS', '~/.config/vital/harmony/release')).expanduser().resolve()
        # The app-specific Profile always stays in the Vital release directory. A developer
        # can bind it to an existing team certificate without copying the key or its password.
        signer_dir = Path(os.getenv('VITAL_SIGNER_DIR', str(keys))).expanduser().resolve()
        for directory in {keys, signer_dir}:
            require(Path.cwd().parent.parent not in [directory, *directory.parents],
                    'Store signing material outside the repository.')
            require(directory.is_dir() and directory.stat().st_uid == os.getuid() and not directory.stat().st_mode & 0o077,
                    'Release directory missing or not private. Use mode 700.')
        self.alias = os.getenv('VITAL_SIGNER_ALIAS', ALIAS)
        require(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.-]{0,98}', self.alias), 'Invalid release alias.')
        cert_name = os.getenv('VITAL_SIGNER_CERT', self.alias + '.cer')
        pass_name = os.getenv('VITAL_SIGNER_PASSFILE', self.alias + '.pwd')
        for name in (cert_name, pass_name):
            require(name not in ('', '.', '..') and Path(name).name == name, 'Use filenames relative to the signer directory.')
        certificate = signer_dir / cert_name
        password_file = signer_dir / pass_name
        self.store = signer_dir / (self.alias + '.p12')
        app_profile = keys / (ALIAS + '.p7b')
        files = [app_profile, certificate]
        if signing:
            files.extend([self.store, password_file])
        for file in files:
            require(file.is_file() and not file.is_symlink() and file.stat().st_size, 'Invalid or missing ' + file.name)
            if file in (self.store, password_file):
                require(file.stat().st_uid == os.getuid() and not file.stat().st_mode & 0o077,
                        'Use mode 600 for the keystore and password file.')

        # Snapshot the public material so both signatures use the exact profile we checked.
        self.profile = temp / 'release.p7b'
        self.cert = temp / 'release.cer'
        self.profile.write_bytes(app_profile.read_bytes())
        self.cert.write_bytes(certificate.read_bytes())
        self.chain = certificates(self.cert.read_bytes())
        self.check_profile()
        if signing:
            self.password = re.sub(r'\r?\n\Z', '', password_file.read_bytes().decode())
            require(self.password and not re.search(r'[\x00-\x1f]', self.password),
                    'The release password must be one nonempty line.')
            local_cert = run([JAVA / 'keytool', '-exportcert', '-alias', self.alias, '-storetype', 'PKCS12',
                              '-keystore', self.store, '-storepass:file', password_file],
                             'Cannot read the configured signing key. Check the alias and keystore password.')
            # The P12 may still contain the self-signed CSR certificate. Match its public key.
            require(public_key(local_cert) == public_key(self.chain[0]), 'Release key and certificate do not match.')

    def check_profile(self):
        report = self.temp / 'profile.json'
        signer('verify-profile', '-inFile', self.profile, '-outFile', report)
        result = json.loads(report.read_bytes())
        require(result.get('verifiedPassed') is True, 'Invalid profile signature.')
        profile = result['content']
        require(profile.get('type') == 'release' and profile.get('app-distribution-type') == 'app_gallery',
                'Expected an AppGallery release profile.')
        info = profile['bundle-info']
        require(info.get('bundle-name') == BUNDLE and info.get('app-identifier') == APP_ID,
                'Profile bundle name or App ID differs from Vital.')
        permissions = profile.get('acls', {}).get('allowed-acls')
        require(isinstance(permissions, list) and CALENDAR in permissions, 'Profile lacks READ_WHOLE_CALENDAR.')
        validity = profile['validity']
        require(validity['not-before'] <= time.time() < validity['not-after'], 'Profile is not currently valid.')
        # Downloads may run from root to leaf. Normalize just this temporary copy.
        leaf = certificates(info['distribution-certificate'].encode())[0]
        if leaf != self.chain[0] and leaf == self.chain[-1]:
            self.chain.reverse()
            self.cert.write_bytes(b''.join(
                b'-----BEGIN CERTIFICATE-----\n' + base64.encodebytes(item) + b'-----END CERTIFICATE-----\n'
                for item in self.chain))
        require(leaf == self.chain[0], 'Release profile and distribution certificate do not match.')
        dates = run(['/usr/bin/openssl', 'x509', '-inform', 'DER', '-dates', '-noout'],
                    'Invalid certificate.', self.chain[0]).decode().splitlines()
        start, end = [parsedate_to_datetime(line.split('=', 1)[1]).timestamp() for line in dates]
        require(start <= time.time() < end, 'Release certificate is not currently valid.')

    def sign(self, source, target):
        signer('sign-app', '-mode', 'localSign', '-keyAlias', self.alias, '-keyPwd', self.password,
               '-appCertFile', self.cert, '-profileFile', self.profile, '-profileSigned', '1',
               '-inFile', source, '-signAlg', 'SHA256withECDSA', '-keystoreFile', self.store,
               '-keystorePwd', self.password, '-outFile', target, '-compatibleVersion', '20', '-signCode', '1')

    def verify(self, target):
        embedded = self.temp / (target.name + '.p7b')
        chain = self.temp / (target.name + '.cer')
        signer('verify-app', '-inFile', target, '-outCertChain', chain, '-outProfile', embedded)
        require(embedded.read_bytes() == self.profile.read_bytes(), 'Unexpected embedded profile.')
        # The verifier can return the chain in a different order from the input PEM.
        require(set(certificates(chain.read_bytes())) == set(self.chain), 'Unexpected package certificate chain.')


def inspect_package(path, hap, expected, signed):
    with zipfile.ZipFile(path) as app:
        names = app.namelist()
        require(sorted(names) == sorted([ENTRY, 'pack.info', 'pac.json']), 'Expected the single Vital entry App Pack.')
        require(sum(part.file_size for part in app.infolist()) < 256 * 1024 * 1024, 'Unexpected App Pack size.')
        index = app.read('pack.info')
        summary = json.loads(index)['summary']
        version = summary['app']['version']
        require(summary['app']['bundleName'] == BUNDLE and version['name'] == expected['versionName']
                and version['code'] == expected['versionCode'], 'App Pack version or bundle name mismatch.')
        require(len(summary['modules']) == 1 and summary['modules'][0]['distro']['moduleName'] == 'entry',
                'Unexpected module in pack.info.')
        hap.write_bytes(app.read(ENTRY))
    with zipfile.ZipFile(hap) as entry:
        names = entry.namelist()
        require(len(names) == len(set(names)) and entry.read('pack.info') == index,
                'Invalid HAP or inconsistent pack.info.')
        config = json.loads(entry.read('module.json'))['app']
        require(config.get('debug') is False and config.get('buildMode') == 'release'
                and config.get('apiReleaseType') == 'Release', 'Expected a release-mode HAP.')
        require(('.pages.info' in names) == signed, 'Unexpected HAP code signing state.')
        if signed:
            require(entry.getinfo('.pages.info').file_size > 0, 'Missing HAP code signature metadata.')
    os.environ['VITAL_EXPECT_ORIGIN'] = ORIGIN
    run(['node', 'scripts/check-hap.mjs', hap],
        'HAP validation failed. Check the API origin, bundle, version, capabilities and calendar permission.')


def build_signed(source, hap, target, release, expected):
    # assembleApp embeds a HAP with the project-wide pack.info. The standalone HAP is different.
    signed_hap = release.temp / 'signed.hap'
    release.sign(hap, signed_hap)
    staged = release.temp / 'staged.app'
    with zipfile.ZipFile(source) as original, zipfile.ZipFile(staged, 'w') as output:
        for item in original.infolist():
            output.writestr(item, signed_hap.read_bytes() if item.filename == ENTRY else original.read(item))
    result = release.temp / 'signed.app'
    release.sign(staged, result)
    final_hap = release.temp / 'embedded.hap'
    inspect_package(result, final_hap, expected, True)
    require(final_hap.read_bytes() == signed_hap.read_bytes(), 'Signed HAP changed during packing.')
    release.verify(final_hap)
    release.verify(result)
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    require(target.parent.resolve() == target.parent.absolute(), 'Release output must not be a symlink.')
    with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as part:
        try:
            part.write(result.read_bytes())
            part.flush()
            os.replace(part.name, target)
        finally:
            Path(part.name).unlink(missing_ok=True)


def main():
    os.umask(0o077)
    args = sys.argv[1:]
    mode = args.pop(0) if args and args[0].startswith('-') else 'sign'
    require(mode in ('sign', '--check', '--verify') and len(args) <= 1, 'See scripts/sign-release.sh --help.')
    expected = json.loads(Path('AppScope/app.json5').read_bytes())['app']
    version = expected['versionName']
    require(expected['bundleName'] == BUNDLE and re.fullmatch(r'\d+\.\d+\.\d+', version), 'Invalid Vital manifest.')
    market = Path('release/market') / ('Vital-' + version + '-signed.app')
    source = Path(args[0]) if args else (market if mode == '--verify' else UNSIGNED)
    require(source.is_file() and source.suffix == '.app', 'Missing .app. Use scripts/sign-release.sh --build.')
    with tempfile.TemporaryDirectory(prefix='vital-market-', dir='/private/tmp') as directory:
        temp = Path(directory)
        bundle = temp / 'input.app'
        bundle.write_bytes(source.read_bytes())
        hap = temp / 'input.hap'
        inspect_package(bundle, hap, expected, mode == '--verify')
        if mode == '--check':
            print('Unsigned Vital App Pack checked:', BUNDLE, version, ORIGIN)
            return
        release = Release(temp, mode == 'sign')
        if mode == '--verify':
            release.verify(bundle)
            release.verify(hap)
        else:
            build_signed(bundle, hap, market, release, expected)
            source = market
        print('Verified AppGallery release APP and HAP:', BUNDLE, APP_ID, version, ORIGIN)
        print('SHA-256', hashlib.sha256(source.read_bytes()).hexdigest())
        if mode == 'sign':
            print(market)


if __name__ == '__main__':
    try:
        main()
    except Exception:
        # No tracebacks here. Malformed content and tool failures can contain signing material.
        sys.exit('Cannot process the release package. Check SDK paths, certificate format and App Pack metadata.')
