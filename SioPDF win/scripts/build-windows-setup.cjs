const fs = require('node:fs/promises')
const os = require('node:os')
const path = require('node:path')
const { execFileSync } = require('node:child_process')
const { version } = require('../package.json')

async function uninstallEntries(directory, relative = '') {
  const commands = []
  const entries = await fs.readdir(directory, { withFileTypes: true })
  for (const entry of entries) {
    if (!/^[a-zA-Z0-9_. -]+$/.test(entry.name)) throw new Error('Cannot package this filename: ' + entry.name)
    const target = relative ? relative + '\\' + entry.name : entry.name
    if (entry.isDirectory()) {
      commands.push(...await uninstallEntries(path.join(directory, entry.name), target))
      commands.push('RMDir "$INSTDIR\\' + target + '"')
    } else if (entry.isFile()) {
      commands.push('Delete "$INSTDIR\\' + target + '"')
    } else {
      throw new Error('Unsupported installer payload entry: ' + target)
    }
  }
  return commands
}

async function buildSetup(payload, output) {
  const work = await fs.mkdtemp(path.join(os.tmpdir(), 'folio-nsis-'))
  try {
    await fs.access(path.join(payload, 'SioPDF.exe'))
    await fs.access(path.join(payload, 'resources', 'app.asar'))
    const removeFiles = path.join(work, 'remove-files.nsh')
    await fs.writeFile(removeFiles, (await uninstallEntries(payload)).join('\n') + '\n')
    await fs.mkdir(path.dirname(output), { recursive: true })
    const defs = {
      PAYLOAD: path.resolve(payload),
      SETUP: path.resolve(output),
      VERSION: version,
      ICON: path.resolve(__dirname, '../src/assets/folio.ico'),
      REMOVE_FILES: removeFiles
    }
    const flag = process.platform === 'win32' ? '/D' : '-D'
    execFileSync(process.env.MAKENSIS || 'makensis', [
      ...Object.entries(defs).map(([key, value]) => flag + key + '=' + value),
      path.join(__dirname, 'windows-setup.nsi')
    ], { stdio: 'inherit' })
    return output
  } finally {
    await fs.rm(work, { recursive: true, force: true })
  }
}

module.exports = buildSetup

if (require.main === module) {
  const [payload, output] = process.argv.slice(2)
  if (!payload || !output) {
    console.error('Usage: node scripts/build-windows-setup.cjs <packaged-app-directory> <setup-exe>')
    process.exitCode = 1
  } else buildSetup(payload, output).catch(error => {
    console.error(error.message)
    process.exitCode = 1
  })
}
