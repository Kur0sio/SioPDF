const path = require('node:path')
const fs = require('node:fs/promises')
const os = require('node:os')
const buildSetup = require('./build-windows-setup.cjs')

const project = path.resolve(__dirname, '..')
const output = path.join(project, 'dist')
const runtimeFiles = {
  'pdfjs-dist': ['LICENSE', 'build/pdf.mjs', 'build/pdf.worker.mjs', 'cmaps', 'iccs', 'standard_fonts', 'wasm'],
  'pdf-lib': ['LICENSE.md', 'dist/pdf-lib.min.js'],
  'ag-psd': ['LICENSE', 'dist/bundle.js']
}

async function setWindowsIcon(executable) {
  const { NtExecutable, NtExecutableResource, Data, Resource } = await import('resedit')
  const binary = NtExecutable.from(await fs.readFile(executable), { ignoreCert: true })
  const resources = NtExecutableResource.from(binary)
  const icon = Data.IconFile.from(await fs.readFile(path.join(project, 'src/assets/folio.ico')))
  Resource.IconGroupEntry.replaceIconsForResource(resources.entries, 1, 1033, icon.icons.map(entry => entry.data))
  for (const version of Resource.VersionInfo.fromEntries(resources.entries)) {
    const language = { lang: 1033, codepage: 1200 }
    version.setStringValues(language, {
      CompanyName: 'SioPDF', FileDescription: 'SioPDF',
      ProductName: 'SioPDF', InternalName: 'SioPDF',
      OriginalFilename: 'SioPDF.exe'
    })
    version.setFileVersion(require('../package.json').version, 1033)
    version.setProductVersion(require('../package.json').version, 1033)
    version.outputToResourceEntries(resources.entries)
  }
  resources.outputResource(binary)
  await fs.writeFile(executable, Buffer.from(binary.generate()))
}

async function build() {
  const { packager } = await import('@electron/packager')
  const stage = await fs.mkdtemp(path.join(os.tmpdir(), 'folio-windows-'))
  try {
    const metadata = require('../package.json')
    await fs.writeFile(path.join(stage, 'package.json'), JSON.stringify({
      name: metadata.name, version: metadata.version, main: metadata.main,
      productName: metadata.productName, description: metadata.description
    }))
    for (const filename of ['main.cjs', 'preload.cjs', 'office.cjs', 'updates.cjs', 'src']) {
      await fs.cp(path.join(project, filename), path.join(stage, filename), { recursive: true })
    }
    for (const [dependency, filenames] of Object.entries(runtimeFiles)) {
      for (const filename of filenames) {
        const relative = path.join('node_modules', dependency, filename)
        await fs.mkdir(path.dirname(path.join(stage, relative)), { recursive: true })
        await fs.cp(path.join(project, relative), path.join(stage, relative), { recursive: true })
      }
    }
    const [folder] = await packager({
      dir: stage, name: 'SioPDF', platform: 'win32', arch: 'x64',
      electronVersion: require('electron/package.json').version, out: output,
      prune: false, asar: true, overwrite: true
    })
    await setWindowsIcon(path.join(folder, 'SioPDF.exe'))
    const setup = await buildSetup(folder, path.join(output, 'SioPDF-Windows-x64-Setup.exe'))
    await fs.copyFile(path.join(folder, 'resources', 'app.asar'), path.join(output, 'SioPDF-Windows-x64.asar'))
    console.log(setup)
  } finally {
    await fs.rm(stage, { recursive: true, force: true })
  }
}

build().catch(error => {
  console.error(error)
  process.exitCode = 1
})
