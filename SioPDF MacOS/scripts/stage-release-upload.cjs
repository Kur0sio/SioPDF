const fs = require('node:fs/promises')
const { tmpdir } = require('node:os')
const path = require('node:path')
const { feeds, dmgName, setup, webSetup, repairSetup, verifyFeeds } = require('./release-assets.cjs')

async function stage(version) {
  if (!/^\d{1,7}\.\d{1,7}\.\d{1,7}$/.test(version || '')) {
    throw new Error('Usage: node scripts/stage-release-upload.cjs 1.3.0')
  }
  const release = path.resolve(__dirname, '..', '..', 'release', 'v' + version)
  const present = await fs.readdir(release)
  const legacyOnly = !present.includes(feeds[0].manifest)
  const layouts = legacyOnly ? feeds.slice(1) : feeds
  const localNames = legacyOnly ? {
    [feeds[1].manifest]: 'SioPDF-updates.json',
    [feeds[1].macArchive]: feeds[0].macArchive,
    [feeds[1].winArchive]: feeds[0].winArchive,
    [dmgName(version)]: `SioPDF ${version} Installer.dmg`
  } : {}
  await verifyFeeds(release, version, layouts, localNames)
  const names = [setup, ...[dmgName(version), webSetup, repairSetup].filter(name => present.includes(localNames[name] ?? name)),
    ...layouts.flatMap(feed => [feed.manifest, feed.macArchive, feed.winArchive])]
  const upload = await fs.mkdtemp(path.join(tmpdir(), 'SioPDF-GitHub-'))
  try {
    for (const name of names) await fs.copyFile(path.join(release, localNames[name] ?? name), path.join(upload, name))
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
