const { app, BrowserWindow, Menu, dialog, ipcMain, protocol } = require('electron')
const fs = require('node:fs/promises')
const { mkdirSync } = require('node:fs')
const path = require('node:path')
const { randomUUID } = require('node:crypto')
const { setupUpdates } = require('./updates.cjs')
const { extensions: officeExtensions, formats, importOffice, exportOffice } = require('./office.cjs')
const translations = require('./src/assets/interface-translations.json')

// Keep the existing profile for signatures, recent files, and PDF editor settings.
if (process.platform === 'win32') {
  const profile = path.join(app.getPath('appData'), 'Folio PDF')
  mkdirSync(profile, { recursive: true })
  app.setPath('userData', profile)
}

protocol.registerSchemesAsPrivileged([
  { scheme: 'folio', privileges: { standard: true, secure: true, supportFetchAPI: true, corsEnabled: true, stream: true } }
])

const files = new Map()
const imageExtensions = ['png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp', 'avif']
let window
let dirty = false
let languageChoice
let locale
let systemLocale
let rebuildMenu
let languageAPI
let t = key => key
const languagePath = () => path.join(app.getPath('userData'), 'language.json')
const fileExtension = file => path.extname(file).slice(1).toLowerCase()

ipcMain.handle('language', () => ({ choice: languageChoice, locale, systemLocale }))
ipcMain.handle('set-language', async (_, choice) => {
  if (choice !== languageAPI.systemChoice && !languageAPI.languages.some(([code]) => code === choice)) {
    throw new Error('Invalid language.')
  }
  await fs.mkdir(app.getPath('userData'), { recursive: true })
  await writeAtomically(languagePath(), JSON.stringify(choice))
  const firstSelection = !languageChoice
  languageChoice = choice
  if (firstSelection) {
    locale = languageAPI.resolveLanguage(choice, systemLocale)
    rebuildMenu()
  }
  return locale
})

ipcMain.handle('open-pdf', async () => {
  const result = await dialog.showOpenDialog(window, {
    properties: ['openFile'],
    filters: [
      { name: t('Documents'), extensions: ['pdf', ...officeExtensions] },
      { name: 'PDF', extensions: ['pdf'] }
    ]
  })
  if (!result.canceled) return readDocument(result.filePaths[0])
})

async function readDocument(file) {
  const extension = fileExtension(file)
  if (officeExtensions.includes(extension)) {
    return { bytes: await importOffice(file), token: null, name: path.parse(file).name + '.pdf' }
  }
  if (extension !== 'pdf') throw new Error(t('This document format is not supported.'))
  const bytes = await fs.readFile(file)
  const token = randomUUID()
  files.set(token, file)
  return { bytes, token, name: path.basename(file) }
}

ipcMain.handle('open-recent', async (_, fileToken) => {
  const recentPath = (await recentFiles())[fileToken]
  if (recentPath) return readDocument(recentPath)
})

async function recentFiles() {
  try {
    return JSON.parse(await fs.readFile(path.join(app.getPath('userData'), 'recent.json'), 'utf8'))
  } catch {
    return []
  }
}

ipcMain.handle('recent', async () => (await recentFiles()).map(file => ({
  name: path.basename(file), folder: path.dirname(file)
})))
ipcMain.handle('remember', async (_, token) => {
  const file = files.get(token)
  if (!file) return
  const recent = [file, ...(await recentFiles()).filter(previous => previous !== file)].slice(0, 8)
  await fs.mkdir(app.getPath('userData'), { recursive: true })
  await fs.writeFile(path.join(app.getPath('userData'), 'recent.json'), JSON.stringify(recent))
})
ipcMain.handle('import-asset', async (_, signature) => {
  const filters = [{ name: 'Images', extensions: signature ? [...imageExtensions, 'pdf', 'psd'] : imageExtensions }]
  const result = await dialog.showOpenDialog(window, { properties: ['openFile'], filters })
  if (result.canceled) return
  const file = result.filePaths[0]
  return { bytes: await fs.readFile(file), extension: path.extname(file).slice(1).toLowerCase() }
})
ipcMain.handle('save-pdf', async (_, { token, name, bytes }) => {
  let file = files.get(token)
  if (!file) {
    const result = await dialog.showSaveDialog(window, {
      defaultPath: path.join(app.getPath('documents'), path.basename(name)),
      filters: [{ name: 'PDF', extensions: ['pdf'] }]
    })
    if (result.canceled) return
    file = path.extname(result.filePath).toLowerCase() === '.pdf' ? result.filePath : result.filePath + '.pdf'
  }
  await writeAtomically(file, bytes)
  const fileToken = token || randomUUID()
  files.set(fileToken, file)
  return { token: fileToken, name: path.basename(file) }
})
async function writeAtomically(file, data) {
  const temporary = path.join(path.dirname(file), '.' + randomUUID() + '.tmp')
  try {
    await fs.writeFile(temporary, data, { flag: 'wx' })
    await fs.rename(temporary, file)
  } finally {
    await fs.rm(temporary, { force: true })
  }
}

ipcMain.handle('export-document', async (_, { extension, name, pages }) => {
  if (!officeExtensions.includes(extension) || typeof name !== 'string') throw new Error('Invalid export request.')
  const format = formats[extension]
  const result = await dialog.showSaveDialog(window, {
    title: t('Export As'),
    defaultPath: path.join(app.getPath('documents'), path.parse(path.basename(name)).name + '.' + extension),
    filters: [{ name: t(format.label).replace(/…$/u, ''), extensions: [extension] }]
  })
  if (result.canceled || !result.filePath) return
  const file = fileExtension(result.filePath) === extension ? result.filePath : result.filePath + '.' + extension
  await writeAtomically(file, await exportOffice(extension, pages))
  return path.basename(file)
})

async function signatures() {
  try {
    return JSON.parse(await fs.readFile(path.join(app.getPath('userData'), 'signatures.json'), 'utf8'))
  } catch (error) {
    if (error.code === 'ENOENT') return []
    throw error
  }
}
ipcMain.handle('signatures', signatures)
ipcMain.handle('save-signatures', async (_, entries) => {
  if (!Array.isArray(entries) || !entries.every(entry => typeof entry.name === 'string' &&
    typeof entry.src === 'string' && entry.src.startsWith('data:image/png;base64,'))) {
    throw new Error('Invalid signature data.')
  }
  await fs.mkdir(app.getPath('userData'), { recursive: true })
  const directory = app.getPath('userData')
  const temporary = path.join(directory, randomUUID() + '.tmp')
  try {
    await fs.writeFile(temporary, JSON.stringify(entries), { flag: 'wx' })
    await fs.rename(temporary, path.join(directory, 'signatures.json'))
  } finally {
    await fs.rm(temporary, { force: true })
  }
})

ipcMain.on('document-state', (_, name, changed) => {
  dirty = changed === true
  window.setTitle(name ? `${name}${dirty ? ' •' : ''} — SioPDF` : 'SioPDF')
})

app.whenReady().then(async () => {
  languageAPI = await import('./src/language.mjs')
  systemLocale = app.getLocale()
  const savedLanguage = await fs.readFile(languagePath(), 'utf8').then(JSON.parse).catch(() => null)
  languageChoice = savedLanguage === languageAPI.systemChoice ||
    languageAPI.languages.some(([code]) => code === savedLanguage) ? savedLanguage : null
  locale = languageAPI.resolveLanguage(languageChoice, systemLocale)
  t = key => languageAPI.translate(translations, locale, key)

  protocol.registerSource('folio', {
    routes: [
      { match: { host: 'app', path: '/src/' }, source: { type: 'directory', root: path.join(__dirname, 'src') } },
      { match: { host: 'app', path: '/node_modules/' }, source: { type: 'directory', root: path.join(__dirname, 'node_modules') } }
    ]
  })
  let updates
  const action = (label, command, accelerator) => ({
    label: t(label), accelerator, click: () => window.webContents.send('command', command)
  })
  rebuildMenu = () => Menu.setApplicationMenu(Menu.buildFromTemplate([
    { label: t('File'), submenu: [
      action('New PDF', 'new', 'CmdOrCtrl+N'), action('Open File…', 'open', 'CmdOrCtrl+O'),
      action('Save', 'save', 'CmdOrCtrl+S'), action('Save As…', 'save-as', 'CmdOrCtrl+Shift+S'),
      { label: t('Export As'), submenu: officeExtensions.map(extension => action(formats[extension].label, 'export-' + extension)) },
      { type: 'separator' }, { role: 'quit', label: t('Quit SioPDF') }
    ] },
    { label: t('Edit'), submenu: [
      action('Undo', 'undo', 'CmdOrCtrl+Z'), action('Redo', 'redo', 'CmdOrCtrl+Shift+Z'),
      { type: 'separator' }, { role: 'cut', label: t('Cut') }, { role: 'copy', label: t('Copy') }, { role: 'paste', label: t('Paste') }, { role: 'selectAll', label: t('Select All') },
      action('Find in PDF', 'search', 'CmdOrCtrl+F')
    ] },
    { label: t('View'), submenu: [
      action('Fit to Window', 'fit', 'CmdOrCtrl+0'), action('Zoom In', 'zoom-in', 'CmdOrCtrl+='),
      action('Zoom Out', 'zoom-out', 'CmdOrCtrl+-'), { role: 'togglefullscreen', label: t('Enter Full Screen') }
    ] },
    { label: t('Page'), submenu: [
      action('New Page', 'add-page'), action('Delete Page', 'delete-page'),
      action('Move Page Up', 'page-up'), action('Move Page Down', 'page-down'),
      action('Rotate Page', 'rotate')
    ] },
    { label: t('Language'), submenu: [action('Choose your language', 'language')] },
    { label: t('Help'), submenu: [
      { label: t('Check for Updates…'), click: () => updates?.check() }
    ] }
  ]))
  rebuildMenu()
  window = new BrowserWindow({
    width: 1260, height: 890, minWidth: 940, minHeight: 540, title: 'SioPDF',
    backgroundColor: '#191b20', icon: path.join(__dirname, 'src/assets/folio.png'),
    webPreferences: { contextIsolation: true, sandbox: true, nodeIntegration: false, preload: path.join(__dirname, 'preload.cjs') }
  })
  window.webContents.on('will-navigate', event => event.preventDefault())
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  window.on('close', event => {
    if (!dirty) return
    const choice = dialog.showMessageBoxSync(window, {
      type: 'warning', message: t('Save your changes before closing?'), buttons: ['Save', 'Discard', 'Cancel'].map(t),
      defaultId: 0, cancelId: 2, noLink: true
    })
    if (choice === 1) return
    event.preventDefault()
    if (choice === 0) window.webContents.send('command', 'save-and-close')
  })
  updates = setupUpdates(window, ipcMain)
  window.loadURL('folio://app/src/index.html')
  const opening = process.argv.slice(app.isPackaged ? 1 : 2).find(argument => ['pdf', ...officeExtensions].includes(fileExtension(argument)))
  if (opening) {
    window.webContents.once('did-finish-load', async () => {
      try {
        window.webContents.send('open-file', await readDocument(opening))
      } catch (error) {
        dialog.showErrorBox(t('Could not open document'), error.message)
      }
    })
  }
})
ipcMain.on('close-window', () => window.close())
app.on('window-all-closed', () => app.quit())
