const { createHash, createPublicKey, verify } = require('node:crypto')
const fs = require('node:fs/promises')
const path = require('node:path')

const publicKeyValue = 'hcHReVqheSMqFR78QGFF7KwRS2MpaI9ndvMwOvzPdqU'
const publicKey = createPublicKey({
  format: 'jwk', key: { kty: 'OKP', crv: 'Ed25519', x: publicKeyValue }
})

const feeds = [
  {
    manifest: 'siopdf-updates.json',
    macArchive: 'SioPDF-macOS.zip',
    macBundle: 'SioPDF.app',
    winArchive: 'SioPDF-Windows-x64.asar'
  },
  {
    manifest: 'folio-updates.json',
    macArchive: 'Folio-PDF-macOS.zip',
    macBundle: 'Folio PDF.app',
    winArchive: 'Folio-PDF-Windows-x64.asar'
  }
]

const digest = bytes => createHash('sha256').update(bytes).digest('hex')
const dmgName = version => `SioPDF.${version}.Installer.dmg`
const setup = 'SioPDF-Windows-x64-Setup.exe'
const webSetup = 'SioPDF-Windows-x64-Web-Setup.exe'
const repairSetup = 'SioPDF-Windows-x64-Updater-Repair.exe'

async function verifyFeeds(folder, version, layouts = feeds, localNames = {}) {
  for (const feed of layouts) {
    const envelope = JSON.parse(await fs.readFile(path.join(folder, localNames[feed.manifest] ?? feed.manifest), 'utf8'))
    const bytes = Buffer.from(envelope.payload, 'base64')
    const signature = Buffer.from(envelope.signature, 'base64')
    if (!verify(null, bytes, publicKey, signature)) throw new Error('Invalid signature in ' + feed.manifest)
    const payload = JSON.parse(bytes)
    if (payload.tag !== 'v' + version) throw new Error('Unexpected release tag in ' + feed.manifest)
    for (const [platform, filename] of [
      ['macos', feed.macArchive], ['windows-x64', feed.winArchive]
    ]) {
      const asset = payload.targets[platform]
      const data = await fs.readFile(path.join(folder, localNames[filename] ?? filename))
      const limit = platform === 'macos' ? 200_000_000 : 64_000_000
      if (asset.version !== version || asset.file !== filename || asset.size !== data.length ||
          data.length < 1 || data.length > limit || asset.sha256 !== digest(data)) {
        throw new Error(feed.manifest + ' does not match ' + filename)
      }
      if (platform === 'windows-x64' && !/^\d{1,7}\.\d{1,7}\.\d{1,7}$/.test(asset.electron || '')) {
        throw new Error('Invalid Electron version in ' + feed.manifest)
      }
      if (platform === 'windows-x64' && asset.repair !== undefined) {
        const repair = asset.repair
        const versions = /^\d{1,7}\.\d{1,7}\.\d{1,7}$/
        const isOlder = candidate => {
          if (typeof candidate !== 'string' || !versions.test(candidate)) return false
          const source = candidate.split('.').map(Number)
          const target = version.split('.').map(Number)
          const difference = source.findIndex((part, index) => part !== target[index])
          return difference >= 0 && source[difference] < target[difference]
        }
        if (!repair || repair.file !== repairSetup || !Array.isArray(repair.from)
          || repair.from.length === 0 || !repair.from.every(isOlder)
          || !Number.isSafeInteger(repair.size) || repair.size < 1 || repair.size > 20_000_000) {
          throw new Error('Invalid repair metadata in ' + feed.manifest)
        }
        const contents = await fs.readFile(path.join(folder, repairSetup))
        if (repair.size !== contents.length || repair.sha256 !== digest(contents)) {
          throw new Error(feed.manifest + ' does not match ' + repairSetup)
        }
      }
    }
  }
}

module.exports = { feeds, publicKeyValue, digest, dmgName, setup, webSetup, repairSetup, verifyFeeds }
