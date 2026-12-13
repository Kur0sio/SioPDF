const { contextBridge, ipcRenderer } = require('electron')

contextBridge.exposeInMainWorld('folio', {
  language: () => ipcRenderer.invoke('language'),
  setLanguage: choice => ipcRenderer.invoke('set-language', choice),
  export: request => ipcRenderer.invoke('export-document', request),
  open: () => ipcRenderer.invoke('open-pdf'),
  recent: () => ipcRenderer.invoke('recent'),
  openRecent: index => ipcRenderer.invoke('open-recent', index),
  remember: token => ipcRenderer.invoke('remember', token),
  importAsset: signature => ipcRenderer.invoke('import-asset', signature),
  save: request => ipcRenderer.invoke('save-pdf', request),
  state: (name, changed) => ipcRenderer.send('document-state', name, changed),
  onCommand: callback => ipcRenderer.on('command', (_, command) => callback(command)),
  onOpen: callback => ipcRenderer.on('open-file', (_, file) => callback(file)),
  signatures: () => ipcRenderer.invoke('signatures'),
  saveSignatures: entries => ipcRenderer.invoke('save-signatures', entries),
  preparedForUpdate: clean => ipcRenderer.send('update-prepared', clean),
  close: () => ipcRenderer.send('close-window')
})
