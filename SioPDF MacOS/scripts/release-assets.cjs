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
    }
  }
}

module.exports = { feeds, publicKeyValue, digest, dmgName, setup, webSetup, verifyFeeds }
