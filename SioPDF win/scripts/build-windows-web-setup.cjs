const fs = require('node:fs/promises')
const { createReadStream } = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { createHash } = require('node:crypto')
const { execFileSync } = require('node:child_process')
const { version } = require('../package.json')

async function build(fullSetup, output) {
  if (!fullSetup || path.basename(fullSetup) !== 'SioPDF-Windows-x64-Setup.exe') {
    throw new Error('Usage: node scripts/build-windows-web-setup.cjs <path/SioPDF-Windows-x64-Setup.exe> [output.exe]')
  }
  if (!/^\d{1,4}\.\d{1,4}\.\d{1,4}$/.test(version)) throw new Error('Invalid setup version.')
  const hash = createHash('sha256')
  let size = 0
  for await (const part of createReadStream(fullSetup)) {
    hash.update(part)
    size += part.length
  }
  if (size < 25_000_000) throw new Error('Expected the full Windows setup EXE.')
  const destination = path.resolve(output || path.join(path.dirname(fullSetup), 'SioPDF-Windows-x64-Web-Setup.exe'))
  if (destination === path.resolve(fullSetup)) throw new Error('The output path must differ from the full setup path.')
  const temporary = await fs.mkdtemp(path.join(os.tmpdir(), 'siopdf-web-setup-'))
  const intermediate = path.join(temporary, 'SioPDF-Windows-x64-Web-Setup.exe')

  try {
    const prefix = process.platform === 'win32' ? '/D' : '-D'
    const definitions = {
      SETUP: intermediate,
      VERSION: version,
      DOWNLOAD_MB: Math.ceil(size / 1_000_000),
      SHA256: hash.digest('hex'),
      ICON: path.resolve(__dirname, '../src/assets/folio.ico')
    }
    execFileSync(process.env.MAKENSIS || 'makensis', [
      ...Object.entries(definitions).map(([name, value]) => prefix + name + '=' + value),
      path.join(__dirname, 'windows-web-setup.nsi')
    ], { stdio: 'inherit' })
    if ((await fs.stat(intermediate)).size >= 25_000_000) throw new Error('The web installer exceeded 25 MB.')
    await fs.copyFile(intermediate, destination)
    console.log(destination)
  } finally {
    await fs.rm(temporary, { recursive: true, force: true })
  }
}

build(...process.argv.slice(2)).catch(error => {
  console.error(error.message)
  process.exitCode = 1
})
