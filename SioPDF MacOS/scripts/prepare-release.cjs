const { createPrivateKey, createPublicKey, sign } = require('node:crypto')
const { execFileSync } = require('node:child_process')
const fs = require('node:fs/promises')
const path = require('node:path')
const { homedir, tmpdir } = require('node:os')
const { feeds, publicKeyValue, digest, dmgName, setup, webSetup, verifyFeeds } = require('./release-assets.cjs')

const mac = path.resolve(__dirname, '..')
const [version, windowsPath, releaseRoot] = process.argv.slice(2)

function run(tool, args, options = {}) {
  execFileSync(tool, args, { stdio: 'inherit', ...options })
}

function plist(file, key) {
  return execFileSync('/usr/libexec/PlistBuddy', ['-c', 'Print :' + key, file], { encoding: 'utf8' }).trim()
}

async function metadata(folder, filename, extra = {}) {
  const bytes = await fs.readFile(path.join(folder, filename))
  return { version, file: filename, size: bytes.length, sha256: digest(bytes), ...extra }
}

async function packageMac(stage) {
  const bundleOutput = path.join(stage, 'mac-build')
  run(path.join(mac, 'scripts', 'build-app'), [], {
    env: {
      ...process.env, FOLIO_OUTPUT_DIR: bundleOutput, FOLIO_BUILD_DIR: path.join(stage, 'swift-build'),
      FOLIO_MAC_ARCHS: 'arm64,x86_64'
    }
  })
  const app = path.join(bundleOutput, 'SioPDF.app')
  run('/usr/bin/codesign', ['--verify', '--deep', '--strict', app])
  const imageContent = path.join(stage, 'dmg-content')
  await fs.mkdir(imageContent)
  run('/usr/bin/ditto', [app, path.join(imageContent, 'SioPDF.app')])
  await fs.symlink('/Applications', path.join(imageContent, 'Applications'))
  run('/usr/bin/hdiutil', ['create', '-volname', 'SioPDF ' + version, '-srcfolder', imageContent,
    '-format', 'UDZO', '-imagekey', 'zlib-level=9', path.join(stage, dmgName(version))])
  await fs.rm(imageContent, { recursive: true })

  for (const feed of feeds) {
    const bundle = path.join(bundleOutput, feed.macBundle)
    if (bundle !== app) run('/usr/bin/ditto', [app, bundle])
    const archive = path.join(stage, feed.macArchive)
    run('/usr/bin/ditto', ['-c', '-k', '--norsrc', '--noextattr', '--keepParent', bundle, archive])
    const extracted = await fs.mkdtemp(path.join(tmpdir(), 'siopdf-release-check-'))
    try {
      run('/usr/bin/ditto', ['-x', '-k', '--norsrc', '--noextattr', archive, extracted])
      const unpacked = path.join(extracted, feed.macBundle)
      run('/usr/bin/codesign', ['--verify', '--deep', '--strict', unpacked])
      if (plist(path.join(unpacked, 'Contents', 'Info.plist'), 'CFBundleShortVersionString') !== version) {
        throw new Error('Unexpected bundle version in ' + feed.macArchive)
      }
    } finally {
      await fs.rm(extracted, { recursive: true, force: true })
    }
  }
  await fs.rm(bundleOutput, { recursive: true })
  await fs.rm(path.join(stage, 'swift-build'), { recursive: true })
}

async function packageWindows(stage, windows) {
  run('npm', ['run', 'package:windows'], { cwd: windows })
  const electron = JSON.parse(await fs.readFile(path.join(windows, 'node_modules', 'electron', 'package.json'), 'utf8')).version
  const winBuild = path.join(windows, 'dist')
  await fs.copyFile(path.join(winBuild, setup), path.join(stage, setup))
  run(process.execPath, [path.join(windows, 'scripts', 'build-windows-web-setup.cjs'),
    path.join(stage, setup), path.join(stage, webSetup)])
  for (const feed of feeds) {
    await fs.copyFile(path.join(winBuild, 'SioPDF-Windows-x64.asar'), path.join(stage, feed.winArchive))
  }
  return electron
}

async function prepare() {
  if (!/^\d{1,7}\.\d{1,7}\.\d{1,7}$/.test(version || '') || !windowsPath) {
    throw new Error('Usage: node scripts/prepare-release.cjs 1.3.0 "/path/to/SioPDF win" [release-root]')
  }
  const windows = path.resolve(windowsPath)
  const plistFile = path.join(mac, 'Info.plist')
  const winPackage = JSON.parse(await fs.readFile(path.join(windows, 'package.json'), 'utf8'))
  if (plist(plistFile, 'CFBundleShortVersionString') !== version || plist(plistFile, 'CFBundleVersion') !== version || winPackage.version !== version) {
    throw new Error('Set both version fields in macOS Info.plist and the Windows package version to ' + version + '.')
  }
  const keyFile = path.join(homedir(), '.config', 'folio-pdf', 'release-key.pem')
  const key = createPrivateKey(await fs.readFile(keyFile))
  if (createPublicKey(key).export({ format: 'jwk' }).x !== publicKeyValue) {
    throw new Error('The release key does not match the public key in SioPDF.')
  }
  const tag = 'v' + version
  const releases = releaseRoot ? path.resolve(releaseRoot) : path.join(mac, '..', 'release')
  const destination = path.join(releases, tag)
  await fs.mkdir(releases, { recursive: true })
  if (await fs.stat(destination).catch(error => {
    if (error.code !== 'ENOENT') throw error
  })) {
    throw new Error(destination + ' already exists. Choose an empty release root or move the previous build aside.')
  }
  const stage = await fs.mkdtemp(path.join(releases, '.preparing-'))
  try {
    await packageMac(stage)
    const electron = await packageWindows(stage, windows)
    for (const feed of feeds) {
      const targets = {
        macos: await metadata(stage, feed.macArchive),
        'windows-x64': await metadata(stage, feed.winArchive, { electron })
      }
      const payload = Buffer.from(JSON.stringify({ tag, targets }))
      const envelope = { payload: payload.toString('base64'), signature: sign(null, payload, key).toString('base64') }
      await fs.writeFile(path.join(stage, feed.manifest), JSON.stringify(envelope) + '\n')
    }
    await verifyFeeds(stage, version)
    await fs.chmod(stage, 0o755)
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
