const { createHash, createPrivateKey, createPublicKey, sign } = require('node:crypto')
const { execFileSync } = require('node:child_process')
const fs = require('node:fs/promises')
const path = require('node:path')
const { homedir, tmpdir } = require('node:os')

const mac = path.resolve(__dirname, '..')
const updateKey = 'hcHReVqheSMqFR78QGFF7KwRS2MpaI9ndvMwOvzPdqU'
const [version, windowsPath] = process.argv.slice(2)

function run(tool, args, options = {}) {
  execFileSync(tool, args, { stdio: 'inherit', ...options })
}

function plist(file, key) {
  return execFileSync('/usr/libexec/PlistBuddy', ['-c', 'Print :' + key, file], { encoding: 'utf8' }).trim()
}

async function metadata(folder, localFile, file, extra = {}) {
  const bytes = await fs.readFile(path.join(folder, localFile))
  return { version, file, size: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex'), ...extra }
}

async function prepare() {
  if (!/^\d{1,7}\.\d{1,7}\.\d{1,7}$/.test(version || '') || !windowsPath) {
    throw new Error('Usage: node scripts/prepare-release.cjs 1.1.0 "/path/to/SioPDF win"')
  }
  const windows = path.resolve(windowsPath)
  const plistFile = path.join(mac, 'Info.plist')
  const winPackage = JSON.parse(await fs.readFile(path.join(windows, 'package.json'), 'utf8'))
  if (plist(plistFile, 'CFBundleShortVersionString') !== version || plist(plistFile, 'CFBundleVersion') !== version || winPackage.version !== version) {
    throw new Error('Set both version fields in macOS Info.plist and the Windows package version to ' + version + '.')
  }
  const keyFile = path.join(homedir(), '.config', 'folio-pdf', 'release-key.pem')
  const key = createPrivateKey(await fs.readFile(keyFile))
  if (createPublicKey(key).export({ format: 'jwk' }).x !== updateKey) throw new Error('The release key does not match the public key in SioPDF.')
  const tag = 'v' + version
  const releases = path.join(mac, 'release')
  const destination = path.join(releases, tag)
  await fs.mkdir(releases, { recursive: true })
  if (await fs.stat(destination).catch(() => null)) throw new Error(destination + ' already exists. Use a new version number or move that local folder aside.')
  const stage = await fs.mkdtemp(path.join(releases, '.preparing-'))
  const bundleOutput = path.join(stage, 'mac-build')
  try {
    run(path.join(mac, 'scripts', 'build-app'), [], {
      env: { ...process.env, FOLIO_OUTPUT_DIR: bundleOutput, FOLIO_MAC_ARCHS: 'arm64,x86_64' }
    })
    // Older versions of the updater require the original archive entry name.
    const app = path.join(bundleOutput, 'Folio PDF.app')
    await fs.rename(path.join(bundleOutput, 'SioPDF.app'), app)
    run('/usr/bin/codesign', ['--verify', '--deep', '--strict', app])
    run('/usr/bin/ditto', ['-c', '-k', '--norsrc', '--noextattr', '--keepParent', app, path.join(stage, 'SioPDF-macOS.zip')])
    await fs.rm(bundleOutput, { recursive: true })
    const extracted = await fs.mkdtemp(path.join(tmpdir(), 'folio-release-check-'))
    try {
      run('/usr/bin/ditto', ['-x', '-k', '--norsrc', '--noextattr', path.join(stage, 'SioPDF-macOS.zip'), extracted])
      run('/usr/bin/codesign', ['--verify', '--deep', '--strict', path.join(extracted, 'Folio PDF.app')])
    } finally {
      await fs.rm(extracted, { recursive: true, force: true })
    }

    run('npm', ['run', 'package:windows'], { cwd: windows })
    const electron = JSON.parse(await fs.readFile(path.join(windows, 'node_modules', 'electron', 'package.json'), 'utf8')).version
    const winBuild = path.join(windows, 'dist')
    await fs.copyFile(path.join(winBuild, 'SioPDF-Windows-x64-Setup.exe'), path.join(stage, 'SioPDF-Windows-x64-Setup.exe'))
    await fs.copyFile(path.join(winBuild, 'SioPDF-Windows-x64.asar'), path.join(stage, 'SioPDF-Windows-x64.asar'))
    const targets = {
      macos: await metadata(stage, 'SioPDF-macOS.zip', 'Folio-PDF-macOS.zip'),
      'windows-x64': await metadata(stage, 'SioPDF-Windows-x64.asar', 'Folio-PDF-Windows-x64.asar', { electron })
    }
    const payload = Buffer.from(JSON.stringify({ tag, targets }))
    const envelope = { payload: payload.toString('base64'), signature: sign(null, payload, key).toString('base64') }
    await fs.writeFile(path.join(stage, 'SioPDF-updates.json'), JSON.stringify(envelope) + '\n')
    await fs.rename(stage, destination)
    console.log('Release files saved to ' + destination)
  } finally {
    await fs.rm(stage, { recursive: true, force: true })
  }
}

prepare().catch(error => {
  console.error(error.message)
  process.exitCode = 1
})
