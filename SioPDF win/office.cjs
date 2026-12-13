const fs = require('node:fs/promises')
const { constants } = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const { pathToFileURL } = require('node:url')
const { execFile } = require('node:child_process')
const { promisify } = require('node:util')

const run = promisify(execFile)
const formats = {
  docx: { label: 'Word Document (.docx)…', filter: 'docx:Office Open XML Text' },
  doc: { label: 'Word 97–2003 (.doc)…', filter: 'doc:MS Word 97' },
  word: { label: 'Word Document with .word Extension…', filter: 'docx:Office Open XML Text' },
  odt: { label: 'OpenDocument Text (.odt)…', filter: 'odt:writer8' },
  rtf: { label: 'Rich Text (.rtf)…' },
  txt: { label: 'Plain Text (.txt)…' }
}
const extensions = Object.keys(formats)
const profileSettings = `<?xml version="1.0" encoding="UTF-8"?>
<oor:items xmlns:oor="http://openoffice.org/2001/registry">
  <item oor:path="/org.openoffice.Office.Common/Security/Scripting">
    <prop oor:name="MacroSecurityLevel" oor:op="fuse"><value>3</value></prop>
  </item>
</oor:items>`

async function executable() {
  const roots = [process.env.ProgramW6432, process.env.ProgramFiles, process.env['ProgramFiles(x86)']]
  const locations = process.platform === 'win32'
    ? roots.filter(Boolean).map(root => path.join(root, 'LibreOffice', 'program', 'soffice.com'))
    : ['/Applications/LibreOffice.app/Contents/MacOS/soffice']
  const name = process.platform === 'win32' ? 'soffice.com' : 'soffice'
  for (const folder of (process.env.PATH || '').split(path.delimiter)) {
    const unquoted = folder.replace(/^"(.*)"$/, '$1')
    if (path.isAbsolute(unquoted)) locations.push(path.join(unquoted, name))
  }
  for (const candidate of locations) {
    try {
      await fs.access(candidate, constants.X_OK)
      if ((await fs.stat(candidate)).isFile()) return candidate
    } catch {}
  }
  throw new Error('Install LibreOffice to convert between PDF, Word, and OpenDocument formats.')
}

async function convert(filter, prepare) {
  const program = await executable()
  const folder = await fs.mkdtemp(path.join(os.tmpdir(), 'SioPDF-conversion-'))
  try {
    const profile = path.join(folder, 'profile')
    const profileUser = path.join(profile, 'user')
    await fs.mkdir(profileUser, { recursive: true })
    await fs.writeFile(path.join(profileUser, 'registrymodifications.xcu'), profileSettings)
    const input = await prepare(folder)
    const extension = filter.split(':')[0]
    const output = path.join(folder, path.parse(input).name + '.' + extension)
    try {
      await run(program, [
        '-env:UserInstallation=' + pathToFileURL(profile).href, '--headless', '--norestore',
        '--convert-to', filter, '--outdir', folder, input
      ], { timeout: 120_000, windowsHide: true })
      const data = await fs.readFile(output)
      if (data.length) return data
    } catch (error) {
      if (error.killed) throw new Error('Document conversion took too long.')
    }
    throw new Error(`LibreOffice could not convert this document to .${extension}.`)
  } finally {
    await fs.rm(folder, { recursive: true, force: true, maxRetries: 4, retryDelay: 200 }).catch(() => {})
  }
}

function importOffice(file) {
  return convert('pdf:writer_pdf_Export', () => path.resolve(file))
}

function rtfEscape(text) {
  // RTF uses signed UTF-16 code units, including pairs for supplementary characters.
  return text.replace(/[\\{}\t\n\r\u007f-\uffff]/g, character => {
    if (character === '\n') return '\\par\n'
    if (character === '\r') return ''
    if (character === '\t') return '\\tab '
    if ('\\{}'.includes(character)) return '\\' + character
    const code = character.charCodeAt(0)
    return '\\u' + (code > 32767 ? code - 65536 : code) + '?'
  })
}

async function exportOffice(extension, pages) {
  if (!extensions.includes(extension) || !Array.isArray(pages) ||
      !pages.every(page => Array.isArray(page) && page.every(text => typeof text === 'string'))) {
    throw new Error('Invalid export request.')
  }
  const text = pages.map(page => page.join('\n')).join('\n\n')
  if (!text.trim()) throw new Error('There is no selectable text or added text to export.')
  if (extension === 'txt') return Buffer.from(text, 'utf8')
  const content = pages.map(page => page.join('\n').split('\n').map(line => {
    const firstLetter = line.match(/\p{L}/u)?.[0] || ''
    const paragraph = /[\p{Script=Arabic}\p{Script=Hebrew}]/u.test(firstLetter) ? '\\rtlpar' : '\\ltrpar'
    return '\\pard' + paragraph + ' ' + rtfEscape(line)
  }).join('\\par\n')).join('\\par\\page\n')
  const rtf = Buffer.from('{\\rtf1\\ansi\\deff0\\uc1{\\fonttbl{\\f0 Arial;}}\\f0\\fs24 ' + content + '}', 'ascii')
  if (!formats[extension].filter) return rtf
  return convert(formats[extension].filter, async folder => {
    const input = path.join(folder, 'document.rtf')
    await fs.writeFile(input, rtf)
    return input
  })
}

module.exports = { extensions, formats, importOffice, exportOffice }
