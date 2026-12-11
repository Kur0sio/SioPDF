const fs = require('node:fs/promises')
const { createHash } = require('node:crypto')
const { tmpdir } = require('node:os')
const path = require('node:path')

async function stage(version) {
  if (!/^\d{1,7}\.\d{1,7}\.\d{1,7}$/.test(version || '')) {
    throw new Error('Usage: node scripts/stage-release-upload.cjs 1.2.0')
  }
  const release = path.resolve(__dirname, '..', 'release', 'v' + version)
  const manifest = 'SioPDF-updates.json'
  const envelope = JSON.parse(await fs.readFile(path.join(release, manifest), 'utf8'))
  const payload = JSON.parse(Buffer.from(envelope.payload, 'base64'))
  if (payload.tag !== 'v' + version) throw new Error('The manifest tag does not match the release version.')

  const updaterAssets = [
    ['macos', 'SioPDF-macOS.zip', 'Folio-PDF-macOS.zip'],
    ['windows-x64', 'SioPDF-Windows-x64.asar', 'Folio-PDF-Windows-x64.asar']
  ]
  for (const [platform, local, remote] of updaterAssets) {
    const data = await fs.readFile(path.join(release, local))
    const asset = payload.targets[platform]
    if (asset.file !== remote || asset.version !== version || data.length !== asset.size
      || createHash('sha256').update(data).digest('hex') !== asset.sha256) {
      throw new Error('The signed manifest does not match ' + local + '.')
    }
  }

  const upload = await fs.mkdtemp(path.join(tmpdir(), 'SioPDF-GitHub-'))
  try {
    const setup = 'SioPDF-Windows-x64-Setup.exe'
    const dmg = `SioPDF ${version} Installer.dmg`
    const names = updaterAssets.map(([, local, remote]) => [local, remote])
    names.push([manifest, 'folio-updates.json'], [setup, setup])
    if ((await fs.readdir(release)).includes(dmg)) names.push([dmg, dmg])
    for (const [local, remote] of names) {
      await fs.copyFile(path.join(release, local), path.join(upload, remote))
    }
    console.log(upload)
  } catch (error) {
    await fs.rm(upload, { recursive: true, force: true })
    throw error
  }
}

stage(process.argv[2]).catch(error => {
  console.error(error.message)
  process.exitCode = 1
})
