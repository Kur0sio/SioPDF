const { app, dialog, shell } = require('electron')
const { spawn } = require('node:child_process')
const { createHash, createPublicKey, randomUUID, verify } = require('node:crypto')
const fs = require('node:fs/promises')
const os = require('node:os')
const path = require('node:path')

const releases = 'https://github.com/Kur0sio/SioPDF/releases'
const updateKey = createPublicKey({
  format: 'jwk', key: { kty: 'OKP', crv: 'Ed25519', x: 'hcHReVqheSMqFR78QGFF7KwRS2MpaI9ndvMwOvzPdqU' }
})

function versionParts(version) {
  if (typeof version !== 'string' || !/^\d{1,7}\.\d{1,7}\.\d{1,7}$/.test(version)) return
  return version.split('.').map(Number)
}

function newer(a, b) {
  const one = versionParts(a), two = versionParts(b)
  if (!one || !two) return false
  const index = one.findIndex((part, index) => part !== two[index])
  return index >= 0 && one[index] > two[index]
}

async function readReleaseFile(url, maximum, deadline) {
  const response = await fetch(url, { signal: AbortSignal.timeout(deadline), cache: 'no-store' })
  if (response.status === 404 && url.endsWith('/siopdf-updates.json')) throw new Error('The update feed is not published yet.')
  if (!response.ok || !response.body) throw new Error('The release file could not be downloaded.')
  const chunks = []
  let size = 0
  for await (const chunk of response.body) {
    size += chunk.byteLength
    if (size > maximum) throw new Error('The release file exceeded its expected size.')
    chunks.push(chunk)
  }
  return Buffer.concat(chunks, size)
}

function decodeManifest(bytes) {
  const envelope = JSON.parse(bytes.toString('utf8'))
  const payload = Buffer.from(envelope.payload, 'base64')
  const signature = Buffer.from(envelope.signature, 'base64')
  if (!verify(null, payload, updateKey, signature)) throw new Error('The update signature could not be verified.')
  const release = JSON.parse(payload.toString('utf8'))
  const asset = release.targets?.['windows-x64']
  if (!asset) return
  if (!versionParts(asset.version) || release.tag !== 'v' + asset.version
    || asset.file !== 'SioPDF-Windows-x64.asar'
    || !Number.isSafeInteger(asset.size) || asset.size < 1 || asset.size > 64_000_000
    || !/^[0-9a-f]{64}$/.test(asset.sha256) || !versionParts(asset.electron)) {
    throw new Error('The signed Windows update record is invalid.')
  }
  const repair = asset.repair
  if (repair !== undefined && (!repair || repair.file !== 'SioPDF-Windows-x64-Updater-Repair.exe'
    || !Number.isSafeInteger(repair.size) || repair.size < 1 || repair.size > 20_000_000
    || !/^[0-9a-f]{64}$/.test(repair.sha256)
    || !Array.isArray(repair.from) || repair.from.length === 0
    || repair.from.some(version => !versionParts(version) || !newer(asset.version, version)))) {
    throw new Error('The signed Windows repair record is invalid.')
  }
  return { tag: release.tag, asset }
}

// This function runs in the existing Electron executable in Node mode, outside the ASAR.
async function replaceAfterExit(pid, executable, target, incoming, backup, result, repairDirectory) {
  // Electron's Node mode still treats ASARs as directories through the patched fs API.
  const fs = require('original-fs').promises
  const { spawn } = require('node:child_process')
  const path = require('node:path')
  const wait = require('node:timers/promises').setTimeout
  const relaunch = () => new Promise((resolve, reject) => {
    const env = { ...process.env }
    delete env.ELECTRON_RUN_AS_NODE
    const child = spawn(executable, [], { detached: true, stdio: 'ignore', cwd: path.dirname(executable), env })
    child.once('error', reject)
    child.once('spawn', () => { child.unref(); resolve() })
  })

  try {
    for (let attempts = 0; ; attempts++) {
      try { process.kill(Number(pid), 0) }
      catch (error) { if (error.code === 'ESRCH') break; throw error }
      if (attempts === 120) throw new Error('SioPDF did not exit in time.')
      await wait(500)
    }
    if (repairDirectory) {
      const env = { ...process.env, SIOPDF_REPAIR_INSTALL_DIR: path.dirname(executable) }
      delete env.ELECTRON_RUN_AS_NODE
      try {
        await new Promise((resolve, reject) => {
          const child = spawn(incoming, ['/S'], { stdio: 'ignore', windowsHide: true, env })
          child.once('error', reject)
          child.once('exit', code => {
            if (code === 0) resolve()
            else reject(new Error('The Windows updater repair could not apply the update (code ' + code + ').'))
          })
        })
      } finally {
        await fs.rm(repairDirectory, { recursive: true, force: true }).catch(() => {})
      }
      await relaunch()
      return
    }
    await fs.copyFile(target, backup, fs.constants.COPYFILE_EXCL)
    let replaced = false
    try {
      await fs.rename(incoming, target)
      replaced = true
      await relaunch()
    } catch (error) {
      if (replaced) await fs.rename(backup, target)
      else await fs.rm(backup, { force: true })
      throw error
    }
    await fs.rm(backup, { force: true }).catch(() => {})
  } catch (error) {
    await fs.writeFile(result, error.message).catch(() => {})
    if (repairDirectory) await fs.rm(repairDirectory, { recursive: true, force: true }).catch(() => {})
    else await fs.rm(incoming, { force: true }).catch(() => {})
    await relaunch().catch(() => {})
  }
}

function setupUpdates(window, ipcMain) {
  const supported = process.platform === 'win32' && process.arch === 'x64' && app.isPackaged
  const result = path.join(app.getPath('userData'), 'update-error.txt')
  const lastCheck = path.join(app.getPath('userData'), 'last-update-check')
  let busy = false
  let staged
  let installing = false
  const show = (message, detail) => dialog.showMessageBox(window, { message, detail, type: 'info' })
  const discardStage = stage => stage.repairDirectory
    ? fs.rm(stage.repairDirectory, { recursive: true, force: true })
    : fs.rm(stage.incoming, { force: true })

  if (supported) {
    setTimeout(async () => {
      try {
        const previousError = await fs.readFile(result, 'utf8').catch(() => null)
        if (previousError) {
          await fs.rm(result, { force: true })
          await show('SioPDF couldn’t install the update.', previousError)
          return
        }
        const last = await fs.stat(lastCheck).catch(() => null)
        if (last && Date.now() - last.mtimeMs < 86_400_000) return
        await fs.mkdir(path.dirname(lastCheck), { recursive: true })
        await fs.writeFile(lastCheck, '')
        await check(false)
      } catch (error) {
        console.warn('SioPDF update check:', error.message)
      }
    }, 4000).unref()
  }

  async function check(manual = true) {
    if (busy || installing || staged) return
    if (!supported) {
      if (manual) await show('Updates are available in the packaged Windows x64 version of SioPDF.')
      return
    }
    busy = true
    let chosen = false
    try {
      const release = decodeManifest(await readReleaseFile(releases + '/latest/download/siopdf-updates.json', 32768, 20000))
      if (!release || !newer(release.asset.version, app.getVersion())) {
        if (manual) await show('SioPDF is up to date.', 'Installed version ' + app.getVersion() + '.')
        return
      }
      const { tag, asset } = release
      const compatible = asset.electron === process.versions.electron
      const repair = compatible && asset.repair?.from.includes(app.getVersion()) ? asset.repair : undefined
      const { response } = await dialog.showMessageBox(window, {
        type: 'info', message: 'SioPDF ' + asset.version + ' is available',
        detail: compatible ? (repair ? 'Repair the updater, apply the update, and reopen SioPDF.' : 'Install the update and reopen SioPDF.') : 'This version includes a new Windows runtime. Download and run Windows Setup to upgrade.',
        buttons: [compatible ? 'Install Update' : 'Open Release', 'Later'], defaultId: 0, cancelId: 1
      })
      if (response !== 0) return
      chosen = true
      if (!compatible) {
        await shell.openExternal(releases + '/tag/' + tag)
        return
      }
      const download = repair ?? asset
      const file = await readReleaseFile(releases + '/download/' + tag + '/' + download.file, download.size, 180000)
      if (file.length !== download.size || createHash('sha256').update(file).digest('hex') !== download.sha256) {
        throw new Error('The download did not match the signed update.')
      }
      const target = path.join(process.resourcesPath, 'app.asar')
      const repairDirectory = repair ? await fs.mkdtemp(path.join(os.tmpdir(), 'siopdf-repair-')) : undefined
      const incoming = repairDirectory ? path.join(repairDirectory, repair.file)
        : path.join(process.resourcesPath, '.siopdf-next-' + randomUUID())
      const stage = { target, incoming, backup: incoming + '.previous', repairDirectory }
      try {
        await fs.writeFile(incoming, file, { flag: 'wx' })
      } catch (error) {
        await discardStage(stage).catch(() => {})
        throw error
      }
      staged = stage
      window.webContents.send('command', 'prepare-update')
    } catch (error) {
      if (chosen || manual) await show('SioPDF couldn’t check or install the update.', error.message)
    } finally {
      busy = false
    }
  }

  ipcMain.on('update-prepared', async (event, clean) => {
    if (event.sender !== window.webContents || !staged || installing) return
    if (clean !== true) {
      await discardStage(staged).catch(() => {})
      staged = undefined
      await show('Save your open PDF first.', 'Then check for updates again to install the new version.')
      return
    }
    installing = true
    // The normal quit path still checks for dirty documents.
    app.quit()
  })

  app.on('will-quit', () => {
    if (!staged) return
    const { target, incoming, backup, repairDirectory } = staged
    const cleanup = () => {
      try { require('node:fs').rmSync(repairDirectory ?? incoming, { recursive: Boolean(repairDirectory), force: true }) }
      catch (error) { console.warn('SioPDF update cleanup:', error.message) }
    }
    if (!installing) {
      cleanup()
      return
    }
    const args = ['-e', '(' + replaceAfterExit.toString() + ')(...process.argv.slice(1))',
      String(process.pid), process.execPath, target, incoming, backup, result, repairDirectory ?? '']
    const child = spawn(process.execPath, args, {
      env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' },
      cwd: path.dirname(process.execPath), detached: true, stdio: 'ignore', windowsHide: true
    })
    child.on('error', error => {
      require('node:fs').writeFileSync(result, error.message)
      cleanup()
    })
    child.unref()
  })

  return { check }
}

module.exports = { setupUpdates, decodeManifest, newer, replaceAfterExit }
