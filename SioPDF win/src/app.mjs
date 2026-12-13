import { $, element, button, toggle, showFloating, modal, ask, setInterfaceLanguage, t } from './ui.mjs'
import { languages, systemChoice, resolveLanguage, translate } from './language.mjs'
import {
  pdfjs, loadPDF, openDocument, saveDocument, defaultStyle, fonts, blankPage, uid, viewSize,
  wrapLines, itemHeight, pointsBounds, inRect, inkContains, glyphAnswers, pageTextItems,
  scaleCanvas, imageFrom, writingMargin
} from './pdf.mjs'
import { printedAnswerAt } from './answers.mjs'

const viewport = $('#viewport'), pagesNode = $('#pages'), thumbs = $('#thumbs')
const palette = $('#palette'), context = $('#context')
const colors = ['#15171b', '#2475cc', '#ffd524', '#ff9f18', '#ef493e', '#f93966', '#b852ed', '#039cf1', '#34b74d']
const views = new Map()
const state = {
  pages: [], source: null, pdf: null, name: '', token: null, scale: 1, fit: true,
  page: 0, mode: 'select', tool: '', color: { pen: '#039cf1', highlight: '#ffd524' },
  penWidth: 3, eraseDrag: false, style: { ...defaultStyle }, past: [], future: [], lastSaved: null,
  pending: null, selected: null, editing: null, gesture: null, writing: null, readOnly: false
}
let pageObserver, thumbObserver, toastTimer, searchState, lastTextTap, openSequence = 0, saving = false
const exportExtensions = ['docx', 'doc', 'word', 'odt', 'rtf', 'txt']
let languageSettings
let translations = {}
const current = () => state.pages[state.page]
const selectedItem = () => views.get(state.selected?.page)?.model.items.find(item => item.id === state.selected.id)
const snapshot = () => structuredClone(state.pages)
const dirty = () => state.lastSaved !== JSON.stringify(state.pages)
const notify = message => {
  const text = typeof message === 'string' ? message : message.message
  $('#toast').textContent = t(text.replace(/^Error invoking remote method '[^']+': Error: /u, ''))
  $('#toast').hidden = false
  clearTimeout(toastTimer)
  toastTimer = setTimeout(() => { $('#toast').hidden = true }, 4500)
}

function documentChanged() {
  window.folio.state(state.name, dirty())
  $('[data-action="undo"]').disabled = !state.past.length
  $('[data-action="redo"]').disabled = !state.future.length
}

function remember(before = snapshot()) {
  state.past.push(before)
  if (state.past.length > 45) state.past.shift()
  state.future.length = 0
}

function change(callback) {
  remember()
  callback()
  documentChanged()
}

function undo(redo) {
  if (state.editing || state.writing) {
    document.execCommand(redo ? 'redo' : 'undo')
    return
  }
  const from = redo ? state.future : state.past
  if (!from.length) return
  const to = redo ? state.past : state.future
  to.push(snapshot())
  const id = current()?.id
  state.pages = from.pop()
  state.selected = null
  const target = state.pages.findIndex(page => page.id === id)
  buildPages(target < 0 ? Math.min(state.page, state.pages.length - 1) : target)
  documentChanged()
}

function updateTools() {
  for (const node of document.querySelectorAll('[data-tool],[data-mode]')) {
    if (node.tagName !== 'BUTTON') continue
    toggle(node, node.dataset.tool === (state.pending ? 'photo' : state.tool)
      || node.dataset.mode === state.mode)
  }
  for (const view of views.values()) view.node.dataset.tool = state.pending ? 'place' : state.tool
  $('[data-action="delete-page"]').disabled = state.pages.length < 2 || state.readOnly
  $('[data-action="add-page"]').disabled = state.readOnly
  $('#status').textContent = t(state.readOnly ? 'Password-protected PDF · read only' : state.pending ? 'Click the page to place the image. Esc cancels.'
    : state.tool === 'highlight' ? 'Drag to select text to highlight.'
    : state.mode === 'edit' ? 'Click original text or a text box to edit.'
    : 'Select text or click a printed answer box or circle to mark it.')
}

function toolbar() {
  const fileTools = [['Open File', 'open'], ['Save PDF', 'save'], ['Show or Hide Sidebar', 'sidebar'], ['Undo', 'undo'], ['Redo', 'redo']]
  $('#file-tools').append(...fileTools.map(([title, id]) => button(title, id, id)))
  const group = $('#markup-tools')
  const tools = [['Highlight','highlight'], ['Pen','pen'], ['Erase','erase'], ['Text','text'], ['Add Photo','photo'], ['Signature','signature']]
  for (const [title, id] of tools) {
    const node = button(title, id, id)
    node.dataset.tool = id
    group.append(node)
  }
  for (const id of ['select', 'note', 'edit']) {
    const node = button(id[0].toUpperCase() + id.slice(1), id)
    node.dataset.mode = id
    group.append(node)
  }
  group.append(button('Page Actions', 'more', 'more'))
  makeFormat($('#format'))
}

function styleTarget() {
  return state.editing?.item?.style ?? selectedItem()?.style
    ?? (state.writing && (state.writing.view.model.writingStyle || defaultStyle))
    ?? state.style
}

function setStyle(changeStyle) {
  const item = state.editing?.item || selectedItem()
  if (item?.style) {
    if (!state.editing) remember()
    item.style = { ...item.style, ...changeStyle }
    item.h = itemHeight(item)
    if (state.editing) applyEditorStyle()
    else {
      paintObjects(views.get(state.selected.page))
      documentChanged()
    }
  } else if (state.writing) {
    const { view, input, before } = state.writing
    if (!state.writing.recorded) {
      remember(before)
      state.writing.recorded = true
    }
    view.model.writingStyle = { ...styleTarget(), ...changeStyle }
    applyTextStyle(input, view.model.writingStyle, state.scale)
    documentChanged()
  } else {
    Object.assign(state.style, changeStyle)
  }
  syncFormats()
}

function makeFormat(container, popup = false) {
  container.classList.add('format')
  const group = (...children) => element('div', { className: 'format-group' }, ...children)
  function choices(label, key, entries) {
    const control = element('select', { ariaLabel: t(label), title: t(label) })
    control.dataset.format = key
    for (const [value, name] of entries) control.append(element('option', { value, textContent: key === 'font' ? name : t(name) }))
    control.addEventListener('change', () => {
      if (key === 'preset') {
        const preset = { normal: [14, false], title: [30, true], heading: [22, true], subheading: [17, true] }[control.value]
        setStyle({ size: preset[0], bold: preset[1], preset: control.value })
      } else setStyle({ [key]: control.value })
    })
    return control
  }
  const size = element('input', { type: 'number', min: '6', max: '144', ariaLabel: t('Font Size'), title: t('Font Size') })
  size.dataset.format = 'size'
  size.addEventListener('change', () => setStyle({ size: Math.max(6, Math.min(144, Number(size.value) || 14)), preset: 'normal' }))
  const fontOptions = [
    choices('Text Style', 'preset', [['normal','Normal Text'], ['title','Title'], ['heading','Heading 1'], ['subheading','Heading 2']]),
    choices('Font Family', 'font', fonts.map(font => [font, font])), size
  ]
  if (popup) {
    const color = element('input', { type: 'color', ariaLabel: 'Text color' })
    color.dataset.format = 'color'
    color.addEventListener('change', () => setStyle({ color: color.value }))
    const step = (label, delta) => localButton(label, () => setStyle({ size: Math.max(6, Math.min(144, styleTarget().size + delta)) }), null, delta > 0 ? '＋' : '−')
    fontOptions.push(step('Decrease font size', -1), step('Increase font size', 1), color)
  }
  function setting(label, key, value, icon, text) {
    const control = localButton(label, () => {
      const style = styleTarget()
      setStyle({ [key]: typeof value === 'boolean' ? !style[key] : key === 'list' && style.list === value ? '' : value })
    }, icon, text)
    control.dataset.format = key
    control.dataset.value = value
    return control
  }
  const emphasis = [['Bold','bold','B'], ['Italic','italic','I'], ['Underline','underline','U'], ['Strikethrough','strike','S']]
    .map(([title, key, label]) => {
      const node = setting(title, key, true, null, label)
      node.classList.add(key)
      return node
    })
  container.append(
    group(...fontOptions), group(...emphasis),
    group(...['left','center','right','justify'].map(align => setting(align === 'justify' ? 'Justify' : 'Align ' + align[0].toUpperCase() + align.slice(1), 'align', align, align))),
    group(setting('Bulleted List', 'list', 'bullet', 'bullet'), setting('Numbered List', 'list', 'number', 'number'))
  )
  syncFormats(container)
}

function syncFormats(container = document) {
  const style = styleTarget()
  for (const node of container.querySelectorAll('[data-format]')) {
    const key = node.dataset.format
    if (node.tagName === 'BUTTON') toggle(node, String(style[key]) === node.dataset.value)
    else if (document.activeElement !== node) node.value = style[key] || (key === 'preset' ? 'normal' : '')
  }
}

function localButton(label, callback, icon, text, localize = true) {
  const node = button(label, null, icon, text, localize)
  node.addEventListener('pointerdown', event => event.preventDefault())
  node.addEventListener('click', () => Promise.resolve(callback()).catch(notify))
  return node
}

function showPalette(tool, anchor) {
  if (palette.dataset.tool === tool && !palette.hidden) {
    palette.hidden = true
    return
  }
  palette.dataset.tool = tool
  palette.replaceChildren()
  if (tool === 'erase') {
    for (const [label, drag] of [['Erase by Click', false], ['Erase by Drag', true]]) {
      const control = localButton(label, () => {
        state.eraseDrag = drag
        palette.hidden = true
      })
      toggle(control, state.eraseDrag === drag)
      palette.append(control)
    }
  } else {
    const swatches = element('div', { className: 'swatches' })
    const color = () => tool === 'text' ? styleTarget().color : state.color[tool]
    let refreshPreview = () => {}
    for (const hex of colors) {
      const swatch = localButton(hex, () => {
        if (tool === 'text') setStyle({ color: hex })
        else state.color[tool] = hex
        for (const child of swatches.children) toggle(child, child === swatch)
        refreshPreview()
        if (tool !== 'pen') palette.hidden = true
      }, null, '')
      swatch.className = 'swatch'
      swatch.style.setProperty('--swatch', hex)
      toggle(swatch, color() === hex)
      swatches.append(swatch)
    }
    palette.append(swatches)
    if (tool === 'pen') {
      const slider = element('input', { type:'range', min: '.5', max: '18', step: '.5', value: state.penWidth, ariaLabel: 'Pen width' })
      const dot = element('span')
      refreshPreview = () => {
        const size = state.penWidth * state.scale
        Object.assign(dot.style, { width: size + 'px', height: size + 'px', borderRadius:'50%', background: color(), flex:'none' })
      }
      slider.addEventListener('input', () => {
        state.penWidth = Number(slider.value)
        refreshPreview()
      })
      palette.append(element('div', { className: 'floating-row' }, slider, element('span', { className: 'width-preview' }, dot)))
      refreshPreview()
    }
  }
  const rect = anchor.getBoundingClientRect()
  showFloating(palette, rect.left, rect.bottom + 5)
}

function selectTool(tool, anchor) {
  if (state.readOnly) return notify('This document is open read only.')
  commitEditors()
  state.pending = null
  state.tool = state.tool === tool ? '' : tool
  state.mode = 'select'
  context.hidden = true
  if (state.tool && anchor && tool !== 'note') showPalette(tool, anchor)
  else palette.hidden = true
  updateTools()
}

function selection(view, item) {
  const previous = views.get(state.selected?.page)
  state.selected = item ? { page: view.model.id, id: item.id } : null
  if (previous && previous !== view) paintObjects(previous)
  if (view) paintObjects(view)
  syncFormats()
}

async function refreshRecent() {
  const recent = await window.folio.recent()
  $('#recent-wrap').hidden = !recent.length
  $('#recent').replaceChildren(...recent.map(({ name, folder }, index) => localButton(name, async () => {
    const file = await window.folio.openRecent(index)
    if (file) await openFile(file)
  }, null, name, false)))
  for (const [index, child] of [...$('#recent').children].entries()) {
    child.append(element('small', { textContent: recent[index].folder }))
  }
}

async function openFile(file) {
  if (!file || !(await canLeave())) return
  const task = ++openSequence
  $('#status').textContent = 'Opening ' + file.name
  let documentModel
  let password
  try {
    documentModel = await openDocument(file.bytes)
  } catch (error) {
    if (error.name !== 'PasswordException') throw error
    password = await ask('Password required', 'Enter the password for this PDF.', { type:'password', buttonText:'Open' })
    if (password === null) return
    try {
      documentModel = await openDocument(file.bytes, password)
    } catch {
      return notify('Could not open this PDF with that password.')
    }
  }
  if (task !== openSequence) return
  setDocument({ ...documentModel, token: file.token, name: file.name, readOnly: Boolean(password) })
  if (file.token) await window.folio.remember(file.token)
}

async function canLeave() {
  commitEditors()
  if (!state.pages.length || !dirty()) return true
  const result = await new Promise(resolve => {
    const actions = ['Cancel', 'Discard', 'Save'].map(text => element('button', { value: text, textContent: t(text), className: text === 'Save' ? 'primary' : '' }))
    const dialog = modal('Save changes?', [element('p', { textContent: t('Your document has unsaved changes.') })], actions)
    dialog.returnValue = 'Cancel'
    dialog.addEventListener('close', () => resolve(dialog.returnValue), { once: true })
  })
  return result === 'Discard' || (result === 'Save' && await save())
}

function setDocument({ pdf = null, source = null, token = null, name, pages, readOnly = false }) {
  state.pdf?.loadingTask.destroy().catch(() => {})
  seenTutorial.clear()
  Object.assign(state, { pdf, source, token, name, pages, readOnly, mode:'select', tool:'', fit:true, selected:null, past:[], future:[], pending:null, editing:null, writing:null, gesture:null })
  searchState = null
  state.lastSaved = JSON.stringify(token ? pages : [])
  $('#welcome').hidden = true
  $('#workspace').hidden = false
  context.hidden = palette.hidden = true
  buildPages(0)
  documentChanged()
  if (!pdf && !token) startWriting(views.get(pages[0].id), null, true)
}

async function save(copy = false) {
  if (!state.pages.length || saving || state.readOnly) return false
  commitEditors()
  saving = true
  try {
    const pages = snapshot()
    const data = await saveDocument(state.source, state.pdf, pages)
    const result = await window.folio.save({ token: copy ? null : state.token, name: state.name, bytes: data })
    if (!result) return false
    state.token = result.token
    state.name = result.name
    state.lastSaved = JSON.stringify(pages)
    documentChanged()
    await window.folio.remember(result.token)
    notify('Saved ' + result.name)
    return true
  } catch (error) {
    notify('Could not save PDF. ' + error.message)
    return false
  } finally {
    saving = false
  }
}

async function exportDocument(extension) {
  if (!state.pages.length || saving) return
  commitEditors()
  saving = true
  try {
    const { pdf, name } = state
    const permissions = await pdf?.getPermissions()
    if (permissions && !permissions.includes(pdfjs.PermissionFlag.COPY)) {
      throw new Error('This PDF does not allow text extraction.')
    }
    const pages = []
    for (const model of snapshot()) {
      const blocks = []
      const replacements = model.items.filter(item => item.kind === 'replacement')
      const inserted = new Set()
      if (model.sourceIndex) {
        const page = await pdf.getPage(model.sourceIndex)
        const content = await page.getTextContent()
        const items = pageTextItems(content, page.getViewport({ scale: 1, rotation: model.rotation }))
        let line = ''
        for (const item of items) {
          const replacement = replacements.find(mark => inRect({ x: item.x + item.w / 2, y: item.y + item.h / 2 }, mark.original))
          if (!replacement) {
            line += (line && !/\s$/u.test(line) && !/^\s/u.test(item.text) ? ' ' : '') + item.text
          } else if (!inserted.has(replacement)) {
            if (line) blocks.push(line.trimEnd())
            line = replacement.text
            inserted.add(replacement)
          }
          if (item.hasEOL && line) {
            blocks.push(line.trimEnd())
            line = ''
          }
        }
        if (line) blocks.push(line.trimEnd())
      }
      if (model.writing) blocks.push(model.writing)
      for (const item of model.items) {
        if (['text', 'widget', 'replacement'].includes(item.kind) && item.text && !inserted.has(item)) {
          blocks.push(item.text)
        }
      }
      pages.push(blocks)
    }
    if (!pages.some(page => page.some(text => text.trim()))) {
      throw new Error('There is no selectable text or added text to export.')
    }
    const exported = await window.folio.export({ extension, name, pages })
    if (exported) notify(t('Exported {name}').replace('{name}', exported))
  } finally {
    saving = false
  }
}

function fitScale(model) {
  const size = viewSize(model)
  return Math.max(.15, Math.min(3, (viewport.clientWidth - 54) / size.width, (viewport.clientHeight - 49) / size.height))
}

function buildPages(target = state.page) {
  pageObserver?.disconnect()
  thumbObserver?.disconnect()
  for (const view of views.values()) view.task?.cancel()
  views.clear()
  pagesNode.replaceChildren()
  thumbs.replaceChildren()
  target = Math.max(0, Math.min(state.pages.length - 1, target))
  state.page = target
  if (state.fit) state.scale = fitScale(state.pages[target])
  pageObserver = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue
      const view = views.get(entry.target.dataset.id)
      if (view?.node === entry.target) renderPage(view).catch(error => {
        if (error.name !== 'RenderingCancelledException' && views.get(view.model.id) === view) notify(error)
      })
    }
  }, { root: viewport, rootMargin: '260px 0px' })
  thumbObserver = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (entry.isIntersecting) {
        thumbObserver.unobserve(entry.target)
        const view = views.get(entry.target.dataset.id)
        if (view?.thumb === entry.target) renderThumbnail(view).catch(console.warn)
      }
    }
  }, { root: $('#sidebar'), rootMargin: '150px' })

  for (const [index, model] of state.pages.entries()) {
    const size = viewSize(model)
    const pageLabel = t('Page %ld').replace('%ld', String(index + 1))
    const node = element('section', { className:'page', ariaLabel:pageLabel })
    node.dataset.id = model.id
    node.dataset.tool = state.pending ? 'place' : state.tool
    node.style.width = size.width * state.scale + 'px'
    node.style.height = size.height * state.scale + 'px'
    const surface = element('canvas', { className:'surface' })
    surface.width = surface.height = 0
    const textLayer = element('div', { className:'textLayer' })
    const objects = element('div', { className:'objects' })
    node.append(surface, textLayer, objects)
    const thumbnail = scaleCanvas(90, 90 * size.height / size.width)
    const thumb = localButton(pageLabel, () => goTo(index), null, '', false)
    thumb.className = 'thumb'
    thumb.dataset.id = model.id
    thumb.draggable = true
    thumb.append(thumbnail, element('span', { textContent:pageLabel }))
    thumb.addEventListener('dragstart', event => event.dataTransfer.setData('text/plain', model.id))
    thumb.addEventListener('dragover', event => {
      if (state.readOnly) return
      event.preventDefault()
      thumb.classList.add('drag-over')
    })
    thumb.addEventListener('dragleave', () => thumb.classList.remove('drag-over'))
    thumb.addEventListener('drop', event => {
      event.preventDefault()
      thumb.classList.remove('drag-over')
      const from = state.pages.findIndex(page => page.id === event.dataTransfer.getData('text/plain'))
      if (from >= 0) movePage(from, index)
    })
    const view = { model, size, node, surface, textLayer, objects, thumbnail, thumb, scale: state.scale, text: [], answers: [], widgets: [] }
    views.set(model.id, view)
    pagesNode.append(node)
    thumbs.append(thumb)
    paintObjects(view)
    pageObserver.observe(node)
    thumbObserver.observe(thumb)
  }
  $('#zoom').value = Math.round(state.scale * 100) + '%'
  updateTools()
  goTo(target, false)
  observeCurrent()
}

async function renderThumbnail(view) {
  if (!view.model.sourceIndex) return
  const page = await state.pdf.getPage(view.model.sourceIndex)
  const viewport = page.getViewport({ scale: 90 / view.size.width, rotation: view.model.rotation })
  await page.render({ canvas: view.thumbnail, viewport }).promise
}

async function renderPage(view) {
  if (view.started || !view.model.sourceIndex) return
  view.started = true
  const page = await state.pdf.getPage(view.model.sourceIndex)
  if (views.get(view.model.id) !== view) return
  const display = page.getViewport({ scale: view.scale, rotation: view.model.rotation })
  const base = page.getViewport({ scale: 1, rotation: view.model.rotation })
  const pixelScale = Math.max(.75, Math.min(devicePixelRatio, 3000 / Math.max(display.width, display.height)))
  view.surface.width = Math.ceil(display.width * pixelScale)
  view.surface.height = Math.ceil(display.height * pixelScale)
  view.task = page.render({
    canvas: view.surface, viewport: display,
    transform: [pixelScale, 0, 0, pixelScale, 0, 0],
    annotationMode: pdfjs.AnnotationMode.ENABLE
  })
  const [content, annotations] = await Promise.all([page.getTextContent(), page.getAnnotations({ intent: 'display' }), view.task.promise])
  if (views.get(view.model.id) !== view) return
  view.text = pageTextItems(content, base)
  view.answers = glyphAnswers(view.text)
  view.widgets = annotations.filter(annotation => annotation.subtype === 'Widget' && annotation.fieldName
    && (annotation.fieldType === 'Tx' || annotation.checkBox) && !annotation.readOnly).map(annotation => {
    const rect = base.convertToViewportRectangle(annotation.rect)
    return { ...annotation, x: Math.min(rect[0], rect[2]), y: Math.min(rect[1], rect[3]), w: Math.abs(rect[2] - rect[0]), h: Math.abs(rect[3] - rect[1]) }
  })
  view.textLayer.style.setProperty('--scale-factor', view.scale)
  view.textLayer.style.setProperty('--total-scale-factor', view.scale)
  await new pdfjs.TextLayer({ textContentSource: content, container: view.textLayer, viewport: display }).render()
  if (view.answers.length || view.widgets.some(widget => widget.checkBox)) maybeTutorial('answers')
}

function setCurrent(index) {
  state.page = index
  $('#page-number').value = index + 1
  $('#page-count').textContent = t('of %ld').replace('%ld', String(state.pages.length))
  for (const view of views.values()) toggle(view.thumb, view.model === current())
}

function observeCurrent() {
  let scheduled = false
  viewport.onscroll = () => {
    if (scheduled) return
    scheduled = true
    requestAnimationFrame(() => {
      scheduled = false
      const area = viewport.getBoundingClientRect()
      const line = area.top + Math.min(area.height / 2, 220)
      const index = state.pages.findIndex(page => {
        const rect = views.get(page.id).node.getBoundingClientRect()
        return rect.top <= line && rect.bottom > line
      })
      if (index >= 0 && index !== state.page) setCurrent(index)
    })
  }
}

function goTo(index, commit = true) {
  if (!state.pages.length) return
  index = Math.max(0, Math.min(state.pages.length - 1, index))
  if (commit) commitEditors()
  const view = views.get(state.pages[index].id)
  if (!view) return
  viewport.scrollTop += view.node.getBoundingClientRect().top - viewport.getBoundingClientRect().top - 16
  setCurrent(index)
  view.thumb.scrollIntoView({ block:'nearest', inline:'nearest' })
}

function addPage(write = true) {
  if (!current() || state.readOnly) return
  commitEditors()
  const target = state.page + 1
  const model = blankPage(current().width, current().height)
  change(() => state.pages.splice(target, 0, model))
  buildPages(target)
  if (write) startWriting(views.get(model.id), null, true)
  return model
}

function deletePage() {
  if (state.pages.length < 2 || state.readOnly) return
  commitEditors()
  const { page } = state
  change(() => state.pages.splice(page, 1))
  state.selected = null
  buildPages(Math.min(page, state.pages.length - 1))
}

function movePage(from, to) {
  if (state.readOnly || from === to || from < 0 || to < 0 || to >= state.pages.length) return
  commitEditors()
  change(() => state.pages.splice(to, 0, ...state.pages.splice(from, 1)))
  buildPages(to)
}

function setZoom(factor, fit = false) {
  if (!current()) return
  commitEditors()
  state.fit = fit
  state.scale = Math.max(.2, Math.min(5, factor))
  buildPages()
}

function position(node, bounds, scale) {
  Object.assign(node.style, {
    left: bounds.x * scale + 'px', top: bounds.y * scale + 'px',
    width: bounds.w * scale + 'px', height: bounds.h * scale + 'px'
  })
}

function applyTextStyle(node, style, scale) {
  Object.assign(node.style, {
    color:style.color, fontFamily:`"${style.font}", sans-serif`, fontSize: style.size * scale + 'px',
    fontWeight: style.bold ? '700' : '400', fontStyle: style.italic ? 'italic' : 'normal',
    textDecoration: [style.underline && 'underline', style.strike && 'line-through'].filter(Boolean).join(' ') || 'none',
    textAlign: style.align
  })
  node.dir = 'auto'
}

function prose(text, style, className, scale) {
  const content = element('div', { className, textContent: style.list
    ? text.split('\n').map((line, index) => (style.list === 'bullet' ? '•  ' : `${index + 1}.  `) + line).join('\n')
    : text })
  applyTextStyle(content, style, scale)
  return content
}

function svgNode(tag, attributes) {
  const node = document.createElementNS('http://www.w3.org/2000/svg', tag)
  Object.entries(attributes).forEach(([key, value]) => node.setAttribute(key, value))
  return node
}

function paintObjects(view) {
  if (!view) return
  const { model, objects, scale, size } = view
  objects.replaceChildren()
  if (model.writing && state.writing?.view !== view) {
    const copy = element('div', { className:'annotation writing-copy' }, prose(model.writing, model.writingStyle || defaultStyle, 'text-content', scale))
    position(copy, { x: writingMargin, y: writingMargin, w: size.width - 2 * writingMargin, h: size.height - 2 * writingMargin }, scale)
    objects.append(copy)
  }
  for (const item of model.items) {
    if (item.kind === 'highlight') {
      for (const rect of item.rects) {
        const stripe = element('div', { className:'annotation ink' })
        position(stripe, rect, scale)
        stripe.style.background = item.color
        stripe.style.opacity = '.42'
        objects.append(stripe)
      }
      continue
    }
    if (item.kind === 'replacement') {
      const patch = element('div', { className:'annotation ink replacement' })
      position(patch, item.original, scale)
      objects.append(patch)
    }
    if (state.editing?.item?.id === item.id) continue
    if (item.kind === 'widget' && item.checked === undefined && item.text === undefined) continue
    const node = element('div', { className: 'annotation ' + item.kind })
    node.dataset.item = item.id
    position(node, item, scale)
    if (item.kind === 'pen' || item.kind === 'mark') {
      node.classList.add('ink')
      const svg = svgNode('svg', { viewBox: `0 0 ${item.w} ${item.h}` })
      if (item.kind === 'pen') {
        const points = item.points.map(point => [point.x - item.x, point.y - item.y])
        svg.append(points.length > 1 ? svgNode('polyline', {
          points: points.map(point => point.join(',')).join(' '), fill:'none', stroke:item.color,
          'stroke-width':item.width, 'stroke-linecap':'round', 'stroke-linejoin':'round'
        }) : svgNode('circle', { cx:points[0][0], cy:points[0][1], r:item.width / 2, fill:item.color }))
      } else {
        svg.append(item.circle ? svgNode('ellipse', {
          cx:item.w / 2, cy:item.h / 2, rx:item.w * .32, ry:item.h * .32, fill:item.color
        }) : svgNode('polyline', {
          points: `${item.w * .15},${item.h * .52} ${item.w * .4},${item.h * .76} ${item.w * .86},${item.h * .13}`,
          fill:'none', stroke:item.color, 'stroke-width':Math.max(1, item.w / 7), 'stroke-linecap':'round', 'stroke-linejoin':'round'
        }))
      }
      node.append(svg)
    } else if (item.kind === 'image') {
      node.append(element('img', { src:item.src, alt:item.signature ? 'Signature' : 'Photo', draggable:false }))
    } else if (item.kind === 'note') {
      node.textContent = '≡'
      node.title = item.text
      node.style.fontSize = item.h * scale * .8 + 'px'
    } else if (item.kind === 'widget') {
      node.style.background = 'white'
      if (item.checked) node.textContent = '✓'
      else if (item.text) node.append(prose(item.text, item.style, 'text-content', scale))
      node.classList.add('ink')
    } else {
      node.append(prose(item.text, item.style, 'text-content', scale))
    }
    if (state.selected?.id === item.id) {
      node.classList.add('selected')
      if (item.kind === 'image') {
        const options = localButton('Photo options', () => {
          const rect = options.getBoundingClientRect()
          photoMenu(view, item, rect.left, rect.bottom + 5)
        }, null, '•••')
        options.className = 'photo-menu'
        node.append(options)
      }
      if (['image','text','replacement'].includes(item.kind)) {
        const handle = button('Resize', null, null, '')
        handle.className = 'handle'
        handle.dataset.resize = 'corner'
        node.append(handle)
        if (item.kind !== 'image') {
          const width = button('Change text width', null, null, '')
          width.className = 'handle width'
          width.dataset.resize = 'width'
          node.append(width)
        }
      }
    }
    objects.append(node)
  }
}

const pointAt = (view, event) => {
  const rect = view.node.getBoundingClientRect()
  return { x:(event.clientX - rect.left) / view.scale, y:(event.clientY - rect.top) / view.scale }
}
const viewAt = target => views.get(target.closest('.page')?.dataset.id)

function textAt(view, point) {
  const hit = view.text.filter(item => Math.abs(item.angle) < .15 && inRect(point, item, 1.5))
    .sort((a, b) => a.w - b.w)[0]
  if (!hit) return
  const candidates = view.text.filter(item => Math.abs(item.angle) < .15
    && Math.abs(item.y - hit.y) < Math.min(hit.h, item.h) * .39).sort((a, b) => a.x - b.x)
  let left = candidates.indexOf(hit), right = left
  const close = (a, b) => b.x - a.x - a.w <= Math.max(3, Math.min(a.fontSize, b.fontSize) * .57)
  while (left > 0 && close(candidates[left - 1], candidates[left])) left--
  while (right < candidates.length - 1 && close(candidates[right], candidates[right + 1])) right++
  const group = candidates.slice(left, right + 1).flatMap(item => {
    // Some PDFs embed a wide gap as literal spaces inside one text run.
    const parts = item.text.split(/( {3,}|\t+)/u)
    if (parts.length === 1) return [item]
    const context = document.createElement('canvas').getContext('2d')
    context.font = `${item.fontSize}px ${item.family}`
    const full = context.measureText(item.text).width || 1
    let offset = 0
    return parts.flatMap((text, index) => {
      const width = context.measureText(text).width * item.w / full
      const x = item.x + offset
      offset += width
      return index % 2 ? [{ gap: true, x }] : [{ ...item, text, x, w: width }]
    })
  })
  const segments = [[]]
  for (const item of group) {
    if (item.gap) segments.push([])
    else segments.at(-1).push(item)
  }
  const segment = segments.find(part => part.some(item => inRect(point, item, 1.5))) || segments.find(part => part.length)
  if (!segment) return
  const x = Math.min(...segment.map(item => item.x))
  const y = Math.min(...segment.map(item => item.y))
  const w = Math.max(...segment.map(item => item.x + item.w)) - x
  const h = Math.max(...segment.map(item => item.y + item.h)) - y
  const font = /serif/i.test(hit.family) && !/sans/i.test(hit.family) ? 'Times New Roman' : 'Arial'
  return { x, y, w, h, text: segment.map(item => item.text.trim()).join(' '), size: hit.fontSize, font }
}

function beginOriginal(view, point) {
  const block = textAt(view, point)
  if (!block) return false
  const prior = view.model.items.find(item => item.kind === 'replacement' && inRect(point, item.original))
  if (prior) {
    beginInline(view, prior, true)
    return true
  }
  beginInline(view, {
    id: uid(), kind:'replacement', x:block.x, y:block.y, w:Math.min(view.size.width - block.x, Math.max(block.w + 10, 95)),
    h:block.h, original:{ x:block.x - .5, y:block.y - .5, w:block.w + 1, h:block.h + 1 },
    text:block.text, style:{ ...defaultStyle, font:block.font, size:block.size }
  }, false)
  return true
}

function beginInline(view, item, existing) {
  commitEditors()
  selection(view, existing ? item : null)
  const input = element('textarea', { className:'editor inline', value:item.text, wrap:'soft', spellcheck:false, ariaLabel:'Edit text' })
  state.editing = { view, item, input, existing, before:snapshot() }
  view.node.append(input)
  paintObjects(view)
  applyEditorStyle()
  input.addEventListener('input', () => {
    item.text = input.value
    applyEditorStyle()
  })
  input.addEventListener('keydown', event => {
    if (event.isComposing) return
    if (event.key === 'Escape') {
      event.preventDefault()
      finishInline(true)
    }
    if (event.key === 'Enter' && !event.shiftKey) {
      event.preventDefault()
      finishInline()
    }
  })
  input.focus({ preventScroll:true })
  if (input.value) input.select()
  syncFormats()
}

function applyEditorStyle() {
  const { view, item, input } = state.editing
  applyTextStyle(input, item.style, view.scale)
  position(input, { ...item, h:Math.min(view.size.height - item.y, Math.max(itemHeight(item) + 4, item.style.size * 1.4)) }, view.scale)
}

function finishInline(cancel = false) {
  const session = state.editing
  if (!session) return
  state.editing = null
  const { view, item, before, existing, input } = session
  input.remove()
  const original = before.find(page => page.id === view.model.id)?.items.find(mark => mark.id === item.id)
  let keep = existing
  if (cancel) {
    if (original) Object.assign(item, original)
  } else {
    item.text = input.value.trimEnd()
    item.h = itemHeight(item)
    if (!item.text.trim() && item.kind !== 'replacement') {
      if (existing) {
        remember(before)
        view.model.items = view.model.items.filter(mark => mark.id !== item.id)
      }
      keep = false
    } else if (!existing || JSON.stringify(item) !== JSON.stringify(original)) {
      remember(before)
      if (!existing) view.model.items.push(item)
      keep = true
    }
  }
  selection(view, keep ? item : null)
  documentChanged()
}

function startWriting(view, point, end = false) {
  if (!view || state.readOnly || state.writing?.view === view) return
  commitEditors()
  selection(view, null)
  const model = view.model
  const style = model.writingStyle || { ...state.style }
  const input = element('textarea', { className:'editor writing', value:model.writing, spellcheck:false, ariaLabel:'Write on PDF page' })
  const bounds = { x:writingMargin, y:writingMargin, w:view.size.width - 2 * writingMargin, h:view.size.height - 2 * writingMargin }
  const overflow = value => wrapLines(value, model.writingStyle || style, bounds.w).length * (model.writingStyle || style).size * 1.2 > bounds.h + .1
  state.writing = { view, input, before:snapshot(), recorded:false, lastValue:model.writing }
  applyTextStyle(input, style, view.scale)
  position(input, bounds, view.scale)
  view.node.append(input)
  paintObjects(view)
  input.focus({ preventScroll:true })
  if (end || !point) input.setSelectionRange(input.value.length, input.value.length)
  else {
    const line = Math.floor((point.y - writingMargin) / (style.size * 1.2))
    const paragraphs = input.value.split('\n')
    const offset = paragraphs.slice(0, Math.max(0, line)).reduce((sum, text) => sum + text.length + 1, 0)
    const column = Math.round((point.x - writingMargin) / (style.size * .56))
    const caret = Math.min(input.value.length, offset + Math.max(0, Math.min(paragraphs[line]?.length || 0, column)))
    input.setSelectionRange(caret, caret)
  }
  function writeValue(value) {
    const session = state.writing
    if (value !== model.writing) {
      if (!session.recorded) {
        remember(session.before)
        session.recorded = true
      }
      model.writing = value
      model.writingStyle ||= style
      session.lastValue = value
      documentChanged()
    }
  }
  input.addEventListener('input', event => {
    if (event.isComposing) return
    if (overflow(input.value)) {
      input.value = state.writing.lastValue
      notify('This page is full. Press Enter at the end to continue on a new page.')
      return
    }
    writeValue(input.value)
    followWritingCaret(view, input)
  })
  input.addEventListener('keydown', event => {
    if (event.isComposing) return
    if (event.key === 'Escape') {
      event.preventDefault()
      finishWriting()
    }
    if (event.key === 'Enter' && input.selectionEnd === input.value.length
      && input.selectionStart === input.selectionEnd && overflow(input.value + '\n')) {
      event.preventDefault()
      setCurrent(state.pages.indexOf(view.model))
      addPage()
    }
  })
  syncFormats()
}

function followWritingCaret(view, input) {
  const style = view.model.writingStyle || defaultStyle
  const lines = wrapLines(input.value.slice(0, input.selectionEnd), style, view.size.width - 2 * writingMargin)
  const lineHeight = style.size * 1.2 * view.scale
  const caret = view.node.getBoundingClientRect().top + writingMargin * view.scale + lines.length * lineHeight
  const area = viewport.getBoundingClientRect()
  if (caret > area.bottom - lineHeight) viewport.scrollTop += Math.max(3 * lineHeight, caret - area.bottom + lineHeight)
  else if (caret < area.top) viewport.scrollTop -= area.top - caret + lineHeight * 2
  input.scrollTop = 0
}

function finishWriting() {
  if (!state.writing) return
  const { input, view } = state.writing
  state.writing = null
  input.remove()
  paintObjects(view)
  syncFormats()
}

function commitEditors() {
  finishInline()
  finishWriting()
}

function removeItem(view, item) {
  if (state.readOnly) return
  if (item.id === state.editing?.item.id) finishInline(true)
  if (view.model.items.includes(item)) change(() => { view.model.items = view.model.items.filter(mark => mark.id !== item.id) })
  if (state.selected?.id === item.id) state.selected = null
  paintObjects(view)
}

function eraseAt(view, point, gesture = null) {
  const item = view.model.items.findLast(item => {
    if (['image','replacement','widget'].includes(item.kind)) return false
    if (item.kind === 'pen') return inkContains(item, point)
    if (item.kind === 'highlight') return item.rects.some(rect => inRect(point, rect, 2))
    return inRect(point, item, 3)
  })
  if (!item) return
  if (gesture) {
    gesture.changed = true
    view.model.items = view.model.items.filter(mark => mark.id !== item.id)
    if (state.selected?.id === item.id) state.selected = null
    paintObjects(view)
  } else removeItem(view, item)
}

function togglePrint(view, point) {
  const existing = view.model.items.find(item => item.kind === 'mark' && inRect(point, item, 2))
  if (existing) {
    removeItem(view, existing)
    return true
  }
  const glyph = view.answers.find(item => inRect(point, item, 2))
  const candidate = printedAnswerAt(view.surface, point, view.size.width) || glyph
  if (!candidate) return false
  change(() => view.model.items.push({ ...candidate, kind:'mark', id:uid(), color:'#2167c4' }))
  paintObjects(view)
  maybeTutorial('answers')
  return true
}

function startGesture(view, event, data) {
  event.preventDefault()
  state.gesture = { view, start:pointAt(view, event), before:snapshot(), ...data }
  view.node.setPointerCapture(event.pointerId)
}

function pointerDown(event) {
  if (event.button !== 0 || event.target.closest('button:not([data-resize]),textarea')) return
  const view = viewAt(event.target)
  if (!view) return
  setCurrent(state.pages.indexOf(view.model))
  const point = pointAt(view, event)
  if (state.readOnly) return
  if (state.pending) {
    event.preventDefault()
    commitEditors()
    const item = makePhoto(view, point, state.pending)
    const photo = !state.pending.signature
    state.pending = null
    change(() => view.model.items.push(item))
    selection(view, item)
    updateTools()
    if (photo) maybeTutorial('photo')
    return
  }
  if (state.tool === 'erase') {
    commitEditors()
    if (state.eraseDrag) {
      startGesture(view, event, { type:'erase', changed:false })
      eraseAt(view, point, state.gesture)
    } else eraseAt(view, point)
    return
  }
  if (state.tool === 'pen') {
    commitEditors()
    const stroke = { kind:'pen', id:uid(), points:[point], width:state.penWidth, color:state.color.pen }
    startGesture(view, event, { type:'pen', stroke })
    Object.assign(stroke, pointsBounds(stroke.points, stroke.width / 2 + .35))
    view.model.items.push(stroke)
    paintObjects(view)
    return
  }
  if (state.mode === 'note') {
    event.preventDefault()
    addNote(view, point).catch(notify)
    return
  }
  const item = view.model.items.find(mark => mark.id === event.target.closest('[data-item]')?.dataset.item)
  if (item && item.kind !== 'note' && state.tool !== 'highlight') {
    if (state.editing?.item !== item) commitEditors()
    const repeatTap = lastTextTap?.id === item.id && Date.now() - lastTextTap.time < 460
      && Math.hypot(point.x - lastTextTap.point.x, point.y - lastTextTap.point.y) < 8
    lastTextTap = { id: item.id, time: Date.now(), point }
    if (item.style && !event.target.dataset.resize && (repeatTap || state.mode === 'edit')) {
      event.preventDefault()
      lastTextTap = null
      beginInline(view, item, true)
      return
    }
    const resize = event.target.dataset.resize
    startGesture(view, event, { type:resize || 'move', item, original:{ ...item } })
    selection(view, item)
    return
  }
  commitEditors()
  selection(view, null)
  lastTextTap = null
  if (state.tool === 'text') {
    event.preventDefault()
    const x = Math.min(view.size.width - 50, point.x), y = Math.min(view.size.height - state.style.size * 1.5, point.y)
    beginInline(view, { id:uid(), kind:'text', x, y, w:Math.min(225, view.size.width - x), h:state.style.size * 1.2, text:'', style:{ ...state.style } }, false)
  } else if (!state.tool && modelWritable(view.model)) {
    event.preventDefault()
    startWriting(view, point)
  } else if (state.mode === 'edit') {
    if (editWidget(view, point, false) || beginOriginal(view, point)) event.preventDefault()
  } else if (!state.tool) {
    state.gesture = { view, start:point, type:'answer' }
  }
}

function modelWritable(model) {
  return typeof model.writing === 'string'
}

function pointerMove(event) {
  const gesture = state.gesture
  if (!gesture || !event.buttons) return
  const { view, type, item, original, start } = gesture
  const point = pointAt(view, event)
  const dx = point.x - start.x, dy = point.y - start.y
  switch (type) {
    case 'pen':
      gesture.stroke.points.push(point)
      Object.assign(gesture.stroke, pointsBounds(gesture.stroke.points, gesture.stroke.width / 2 + .35))
      break
    case 'erase':
      eraseAt(view, point, gesture)
      return
    case 'move':
      item.x = Math.max(0, Math.min(view.size.width - item.w, original.x + dx))
      item.y = Math.max(0, Math.min(view.size.height - item.h, original.y + dy))
      break
    case 'width':
      item.w = Math.max(28, Math.min(view.size.width - item.x, original.w + dx))
      item.h = itemHeight(item)
      break
    case 'corner': {
      const factor = Math.max(.2, Math.min((view.size.width - item.x) / original.w, (view.size.height - item.y) / original.h,
        1 + (Math.abs(dx) >= Math.abs(dy) ? dx / original.w : dy / original.h)))
      item.w = original.w * factor
      item.h = original.h * factor
      if (item.style) {
        item.style = { ...item.style, size: Math.max(6, Math.min(144, original.style.size * factor)) }
        item.h = itemHeight(item)
      }
      break
    }
    default:
      return
  }
  paintObjects(view)
}

function pointerUp(event) {
  const gesture = state.gesture
  state.gesture = null
  if (gesture) {
    const { view, start, type } = gesture
    if (type === 'answer') {
      const end = pointAt(view, event)
      const selected = window.getSelection()
      if (Math.hypot(end.x - start.x, end.y - start.y) < 3 && !selected?.toString()) {
        if (editWidget(view, start, true) || togglePrint(view, start)) selected?.removeAllRanges()
      }
      return
    }
    if (JSON.stringify(gesture.before) !== JSON.stringify(state.pages)) {
      remember(gesture.before)
      documentChanged()
      syncFormats()
    }
  }
  if (state.tool !== 'highlight') return
  const active = window.getSelection()
  if (!active?.toString().trim() || !active.rangeCount) return
  const range = active.getRangeAt(0)
  const clientRects = [...range.getClientRects()]
  const marks = []
  for (const view of views.values()) {
    const pageRect = view.node.getBoundingClientRect()
    const rects = clientRects.filter(rect => rect.width > 1 && rect.height > 2 && rect.width < pageRect.width + 1
      && rect.left >= pageRect.left - 1 && rect.right <= pageRect.right + 1 && rect.top >= pageRect.top - 1 && rect.bottom <= pageRect.bottom + 1)
      .map(rect => ({ x:(rect.left - pageRect.left) / view.scale, y:(rect.top - pageRect.top) / view.scale, w:rect.width / view.scale, h:rect.height / view.scale }))
    if (rects.length) marks.push({ view, rects })
  }
  if (marks.length) change(() => marks.forEach(({ view, rects }) => {
    view.model.items.push({ id:uid(), kind:'highlight', color:state.color.highlight, rects })
    paintObjects(view)
  }))
  active.removeAllRanges()
}

async function addNote(view, point, existing) {
  const text = await ask(existing ? 'Edit note' : 'Add note', 'Write a note for this page.', { type:'textarea', value:existing?.text || '', buttonText:'Save' })
  if (text === null) return
  if (!text.trim()) {
    if (existing) removeItem(view, existing)
    return
  }
  const item = existing || { id:uid(), kind:'note', ...point, w:17, h:17 }
  change(() => {
    item.text = text
    if (!existing) view.model.items.push(item)
  })
  paintObjects(view)
}

function editWidget(view, point, checkOnly) {
  const widget = view.widgets.find(item => inRect(point, item))
  if (!widget || (!widget.checkBox && checkOnly)) return false
  const old = view.model.items.find(item => item.kind === 'widget' && item.fieldName === widget.fieldName)
  const item = old || { id:uid(), kind:'widget', fieldName:widget.fieldName, x:widget.x, y:widget.y, w:widget.w, h:widget.h,
    style:{ ...defaultStyle, size:Math.max(7, Math.min(18, widget.h * .7)) } }
  const apply = changes => {
    change(() => {
      Object.assign(item, changes)
      if (!old) view.model.items.push(item)
    })
    paintObjects(view)
  }
  if (widget.checkBox) apply({ checked: !(old?.checked ?? (widget.fieldValue === widget.exportValue)) })
  else ask('Edit PDF field', widget.fieldName, { value:old?.text ?? widget.fieldValue ?? '', buttonText:'Apply' })
    .then(text => { if (text !== null) apply({ text }) }).catch(notify)
  return true
}

function photoMenu(view, item, x, y) {
  context.replaceChildren(
    localButton('Edit Photo', () => { context.hidden = true; return editPhoto(view, item) }),
    localButton(item.signature ? 'Delete Signature' : 'Delete Photo', () => { context.hidden = true; removeItem(view, item) })
  )
  showFloating(context, x, y)
}

function openTextMenu(view, item, x, y) {
  if (item && state.editing?.item !== item) selection(view, item)
  const format = element('div')
  const row = element('div', { className:'floating-row' })
  const edit = () => {
    if (!state.editing && item) beginInline(view, item, true)
    return state.editing
  }
  const onClipboard = async action => {
    if (action !== 'paste') {
      const session = state.editing
      const content = session ? session.input.value.slice(session.input.selectionStart, session.input.selectionEnd) || session.input.value : item?.text || ''
      if (content) await navigator.clipboard.writeText(content)
      if (action === 'cut' && edit()) {
        const input = state.editing.input
        if (input.selectionStart === input.selectionEnd) input.select()
        input.setRangeText('', input.selectionStart, input.selectionEnd, 'end')
        input.dispatchEvent(new Event('input'))
        finishInline()
      }
    } else {
      const content = await navigator.clipboard.readText()
      if (content && edit()) {
        const input = state.editing.input
        input.setRangeText(content, input.selectionStart, input.selectionEnd, 'end')
        input.dispatchEvent(new Event('input'))
      }
    }
    context.hidden = true
  }
  for (const [label, id] of [['Cut','cut'], ['Copy','copy'], ['Paste','paste']]) row.append(localButton(label, () => onClipboard(id), id))
  row.append(localButton('Signatures', signaturesMenu, 'signature'))
  if (item && !state.editing) {
    row.append(localButton('Edit text', () => { context.hidden = true; beginInline(view, item, true) }, 'text'))
    if (item.kind === 'text') row.append(localButton('Delete text', () => { context.hidden = true; removeItem(view, item) }, null, 'Delete'))
  }
  context.replaceChildren(format, row)
  makeFormat(format, true)
  showFloating(context, x, y)
}

function contextMenu(event) {
  const view = viewAt(event.target)
  if (!view || state.readOnly) return
  event.preventDefault()
  palette.hidden = true
  const { clientX:x, clientY:y } = event
  const point = pointAt(view, event)
  const item = view.model.items.find(mark => mark.id === event.target.closest('[data-item]')?.dataset.item)
  if (item?.kind === 'image') {
    selection(view, item)
    photoMenu(view, item, x, y)
  } else if (item?.style || (state.editing?.view === view && event.target === state.editing.input)) {
    openTextMenu(view, item || state.editing.item, x, y)
  } else if (state.mode === 'edit' && beginOriginal(view, point)) {
    openTextMenu(view, state.editing.item, x, y)
  } else if (item?.kind === 'note') {
    context.replaceChildren(localButton('Edit note', () => { context.hidden = true; return addNote(view, point, item) }),
      localButton('Delete note', () => { context.hidden = true; removeItem(view, item) }))
    showFloating(context, x, y)
  } else {
    context.replaceChildren(localButton('Insert Signature', signaturesMenu, 'signature'))
    showFloating(context, x, y)
  }
}

function makePhoto(view, point, asset) {
  const factor = Math.min(1, (asset.signature ? 170 : 290) / asset.width, 230 / asset.height,
    (view.size.width - 4) / asset.width, (view.size.height - 4) / asset.height)
  const w = asset.width * factor, h = asset.height * factor
  return {
    id:uid(), kind:'image', src:asset.src, signature:!!asset.signature, w, h,
    x:Math.max(0, Math.min(view.size.width - w, point.x)),
    y:Math.max(0, Math.min(view.size.height - h, point.y))
  }
}

function pendingImage(asset) {
  commitEditors()
  context.hidden = palette.hidden = true
  Object.assign(state, { tool:'', mode:'select', pending:asset })
  updateTools()
}

const mediaTypes = { png:'image/png', jpg:'image/jpeg', jpeg:'image/jpeg', bmp:'image/bmp', tiff:'image/tiff', tif:'image/tiff', webp:'image/webp', gif:'image/gif', avif:'image/avif' }
async function importAsset(signature) {
  const file = await window.folio.importAsset(signature)
  if (!file) return null
  if (file.extension === 'pdf') {
    const pdf = await loadPDF(file.bytes)
    try {
      let index = 1
      if (pdf.numPages > 1) {
        const input = await ask('Choose PDF page', `Enter the page containing the signature (1–${pdf.numPages}).`, { type:'number', value:'1' })
        if (input === null) return null
        index = Number(input)
        if (!Number.isInteger(index) || index < 1 || index > pdf.numPages) throw new Error('That page number is outside the PDF.')
      }
      const page = await pdf.getPage(index)
      const base = page.getViewport({ scale:1 })
      const viewport = page.getViewport({ scale:Math.min(3, 1800 / Math.max(base.width, base.height)) })
      const canvas = scaleCanvas(viewport.width, viewport.height)
      await page.render({ canvas, viewport }).promise
      return assetFrom(canvas)
    } finally {
      await pdf.loadingTask.destroy()
    }
  }
  if (file.extension === 'psd') {
    const result = window.agPsd.readPsd(new Uint8Array(file.bytes), { skipLayerImageData:true, skipThumbnail:true })
    if (!result.canvas) throw new Error('Save a composite preview in Photoshop before importing this PSD.')
    return assetFrom(result.canvas)
  }
  const src = URL.createObjectURL(new Blob([file.bytes], { type: mediaTypes[file.extension] }))
  try {
    const image = await imageFrom(src)
    const ratio = Math.min(1, 2400 / Math.max(image.naturalWidth, image.naturalHeight))
    const canvas = scaleCanvas(image.naturalWidth * ratio, image.naturalHeight * ratio)
    canvas.getContext('2d').drawImage(image, 0, 0, canvas.width, canvas.height)
    return assetFrom(canvas)
  } finally {
    URL.revokeObjectURL(src)
  }
}

function assetFrom(canvas) {
  return { src:canvas.toDataURL('image/png'), width:canvas.width, height:canvas.height }
}

function canvasPoint(canvas, event) {
  const area = canvas.getBoundingClientRect()
  return { x:(event.clientX - area.left) * canvas.width / area.width, y:(event.clientY - area.top) * canvas.height / area.height }
}

function removeBackground(canvas, color, tolerance = 66) {
  const graphics = canvas.getContext('2d')
  const pixels = graphics.getImageData(0, 0, canvas.width, canvas.height)
  const [r, g, b] = color || pixels.data.slice(0, 3)
  for (let i = 0; i < pixels.data.length; i += 4) {
    const distance = Math.hypot(pixels.data[i] - r, pixels.data[i + 1] - g, pixels.data[i + 2] - b)
    if (distance <= tolerance) pixels.data[i + 3] *= Math.max(0, (distance - tolerance * .45) / (tolerance * .55))
  }
  graphics.putImageData(pixels, 0, 0)
}

async function photoWorkshop(asset, signature = false) {
  const source = await imageFrom(asset.src)
  let working = scaleCanvas(asset.width, asset.height)
  working.getContext('2d').drawImage(source, 0, 0)
  const preview = scaleCanvas(working.width, working.height)
  preview.className = 'photo-preview'
  const caption = element('p', { textContent:'Drag across the preview to select a crop. Choose Remove Background to make pixels matching a background color transparent.' })
  let crop = null, origin = null, sampling = false
  function update() {
    preview.width = working.width
    preview.height = working.height
    preview.style.maxWidth = (340 * working.width / working.height) + 'px'
    preview.style.justifySelf = 'center'
    const graphics = preview.getContext('2d')
    graphics.drawImage(working, 0, 0)
    if (crop) {
      graphics.strokeStyle = '#1681fa'
      graphics.lineWidth = Math.max(2, preview.width / 230)
      graphics.strokeRect(crop.x, crop.y, crop.w, crop.h)
    }
  }
  function cropWorking() {
    if (!crop || Math.min(crop.w, crop.h) < 3) return
    const cropped = scaleCanvas(crop.w, crop.h)
    cropped.getContext('2d').drawImage(working, crop.x, crop.y, crop.w, crop.h, 0, 0, cropped.width, cropped.height)
    working = cropped
    crop = null
    update()
  }
  preview.addEventListener('pointerdown', event => {
    const point = canvasPoint(preview, event)
    if (sampling) {
      const color = working.getContext('2d').getImageData(Math.floor(point.x), Math.floor(point.y), 1, 1).data
      removeBackground(working, color)
      sampling = false
      caption.textContent = 'Background removed. Drag to crop or reset to try again.'
      update()
      return
    }
    preview.setPointerCapture(event.pointerId)
    origin = point
    crop = null
    update()
  })
  preview.addEventListener('pointermove', event => {
    if (!origin) return
    const point = canvasPoint(preview, event)
    point.x = Math.max(0, Math.min(preview.width, point.x))
    point.y = Math.max(0, Math.min(preview.height, point.y))
    crop = { x:Math.min(origin.x, point.x), y:Math.min(origin.y, point.y), w:Math.abs(origin.x - point.x), h:Math.abs(origin.y - point.y) }
    update()
  })
  preview.addEventListener('pointerup', () => { origin = null })
  preview.addEventListener('pointercancel', () => { origin = null })
  const tools = element('div', { className:'floating-row' },
    localButton('Crop', cropWorking),
    localButton('Remove Background', () => { sampling = true; caption.textContent = 'Click the background color you want to remove from the image.' }),
    localButton('Reset', () => {
      working = scaleCanvas(asset.width, asset.height)
      working.getContext('2d').drawImage(source, 0, 0)
      crop = null
      sampling = false
      update()
    })
  )
  update()
  const cancel = element('button', { value:'cancel', textContent:t('Cancel') })
  const apply = element('button', { value:'apply', textContent:t(signature ? 'Continue' : 'Apply'), className:'primary' })
  return new Promise(resolve => {
    const dialog = modal(signature ? 'Prepare signature' : 'Edit Photo', [caption, preview, tools], [cancel, apply])
    dialog.returnValue = 'cancel'
    dialog.addEventListener('close', () => {
      if (dialog.returnValue !== 'apply') return resolve(null)
      cropWorking()
      resolve(assetFrom(working))
    }, { once:true })
  })
}

async function editPhoto(view, item) {
  const original = await imageFrom(item.src)
  const asset = await photoWorkshop({ src:item.src, width:original.naturalWidth, height:original.naturalHeight })
  if (!asset) return
  change(() => {
    item.src = asset.src
    item.w = Math.min(item.w, view.size.width - item.x, (view.size.height - item.y) * asset.width / asset.height)
    item.h = item.w * asset.height / asset.width
  })
  paintObjects(view)
}

async function saveSignature(asset) {
  const name = await ask('Name your signature', 'Choose the name shown in the signature menu.', { buttonText:'Save Signature' })
  if (!name?.trim()) return
  const entries = await window.folio.signatures()
  if (entries.some(entry => entry.name.toLowerCase() === name.trim().toLowerCase())) {
    notify('A signature with that name already exists.')
    return saveSignature(asset)
  }
  await window.folio.saveSignatures([...entries, { ...asset, name:name.trim(), signature:true, id:uid() }])
  notify('Saved signature ' + name.trim())
}

function drawSignature() {
  const canvas = scaleCanvas(720, 250)
  canvas.className = 'signature-paper'
  const graphics = canvas.getContext('2d')
  let previous
  let drawn = false
  graphics.lineWidth = 3.5
  graphics.strokeStyle = '#15171b'
  graphics.lineCap = graphics.lineJoin = 'round'
  canvas.addEventListener('pointerdown', event => {
    canvas.setPointerCapture(event.pointerId)
    previous = canvasPoint(canvas, event)
  })
  canvas.addEventListener('pointermove', event => {
    if (!previous) return
    const point = canvasPoint(canvas, event)
    graphics.beginPath()
    graphics.moveTo(previous.x, previous.y)
    graphics.lineTo(point.x, point.y)
    graphics.stroke()
    previous = point
    drawn = true
  })
  canvas.addEventListener('pointerup', () => { previous = null })
  canvas.addEventListener('pointercancel', () => { previous = null })
  const clear = localButton('Clear', () => { graphics.clearRect(0, 0, canvas.width, canvas.height); drawn = false })
  const next = localButton('Continue', async () => {
    if (!drawn) return
    const dialog = $('#dialog')
    dialog.close()
    const prepared = await photoWorkshop(assetFrom(canvas), true)
    if (prepared) await saveSignature(prepared)
  })
  next.className = 'primary'
  modal('Draw signature', [element('p', { textContent:'Sign with your mouse, touchpad, or stylus.' }), canvas], [clear, next])
}

async function signaturesMenu() {
  if (!state.pages.length || state.readOnly) return
  context.hidden = true
  const entries = await window.folio.signatures()
  const actions = [
    localButton('Draw Signature', drawSignature),
    localButton('Import Signature', async () => {
      $('#dialog').close()
      const image = await importAsset(true)
      if (!image) return
      const edited = await photoWorkshop(image, true)
      if (edited) await saveSignature(edited)
    })
  ]
  const list = entries.map(entry => element('div', { className:'signature-row' },
    element('img', { src:entry.src, alt:'' }),
    localButton(entry.name, () => { $('#dialog').close(); pendingImage(entry) }, null, entry.name, false),
    localButton('Delete ' + entry.name, async () => {
      const confirmed = await new Promise(resolve => {
        const cancel = element('button', { value:'cancel', textContent:t('Cancel') })
        const remove = element('button', { value:'delete', textContent:t('Delete') })
        const dialog = modal('Delete saved signature?', [element('p', { textContent:`Remove “${entry.name}” from the signature menu?` })], [cancel, remove])
        dialog.returnValue = 'cancel'
        dialog.addEventListener('close', () => resolve(dialog.returnValue === 'delete'), { once:true })
      })
      if (confirmed) await window.folio.saveSignatures(entries.filter(signature => signature.id !== entry.id))
      await signaturesMenu()
    }, null, '×')
  ))
  modal('Signatures', [...list, element('div', { className:'floating-row' }, ...actions)])
}

const tutorialTitles = { photo:'Editing photos', answers:'Marking printed answers' }
const seenTutorial = new Set()
function maybeTutorial(kind) {
  if (localStorage.getItem('tutorial-' + kind) || seenTutorial.has(kind) || state.readOnly) return
  if ($('#dialog').open || state.editing || state.writing) return
  seenTutorial.add(kind)
  const video = element('video', { controls:true, autoplay:true, src: kind === 'photo' ? './assets/PhotoEditingTutorial.mp4' : './assets/PrintedAnswersTutorial.mp4' })
  const skip = element('input', { type:'checkbox' })
  const label = element('label', {}, skip, ' ' + t('Don’t show this again'))
  const close = element('button', { value:'close', className:'primary', textContent:t('Done') })
  const dialog = modal(tutorialTitles[kind], [video, label], [close])
  dialog.addEventListener('close', () => {
    video.pause()
    if (skip.checked) localStorage.setItem('tutorial-' + kind, '1')
    if (kind === 'photo' && !skip.checked) seenTutorial.delete(kind)
  }, { once:true })
}

async function search() {
  const query = $('#query').value.trim().toLocaleLowerCase()
  if (!query) return
  if (query !== searchState?.query) {
    const matches = []
    for (const [index, model] of state.pages.entries()) {
      const base = model.sourceIndex ? (await (await state.pdf.getPage(model.sourceIndex)).getTextContent()).items.map(item => item.str || '').join(' ') : model.writing
      const annotated = model.items.map(item => item.text || '').join(' ')
      if ((base + ' ' + annotated).toLocaleLowerCase().includes(query)) matches.push(index)
    }
    searchState = { query, matches, current:-1 }
  }
  const { matches } = searchState
  if (!matches.length) return notify('No pages match that search.')
  searchState.current = (searchState.current + 1) % matches.length
  goTo(matches[searchState.current])
  notify(`Match on page ${state.page + 1} · ${searchState.current + 1} of ${matches.length}`)
}

const commands = {
  language: () => chooseLanguage(false),
  open: async () => openFile(await window.folio.open()),
  new: async () => {
    if (await canLeave()) {
      openSequence++
      seenTutorial.clear()
      setDocument({ name:'Untitled.pdf', pages:[blankPage()] })
    }
  },
  save: () => save(),
  'save-as': () => save(true),
  'prepare-update': () => {
    commitEditors()
    window.folio.preparedForUpdate(!state.pages.length || !dirty())
  },
  'save-and-close': async () => { if (await save()) window.folio.close() },
  undo: () => undo(false),
  redo: () => undo(true),
  sidebar: () => {
    $('#sidebar').hidden = !$('#sidebar').hidden
    if (state.fit) setZoom(state.scale, true)
  },
  select: () => setMode('select'),
  note: () => setMode('note'),
  edit: () => setMode('edit'),
  pen: anchor => selectTool('pen', anchor),
  highlight: anchor => selectTool('highlight', anchor),
  erase: anchor => selectTool('erase', anchor),
  text: anchor => selectTool('text', anchor),
  photo: async () => {
    if (state.readOnly) return
    if (state.pending) {
      state.pending = null
      updateTools()
      return
    }
    const image = await importAsset(false)
    if (image) pendingImage(image)
  },
  signature: signaturesMenu,
  'add-page': () => addPage(),
  'delete-page': deletePage,
  'page-up': () => movePage(state.page, state.page - 1),
  'page-down': () => movePage(state.page, state.page + 1),
  previous: () => goTo(state.page - 1),
  next: () => goTo(state.page + 1),
  fit: () => setZoom(1, true),
  'zoom-in': () => setZoom(state.scale * 1.16),
  'zoom-out': () => setZoom(state.scale / 1.16),
  search: () => {
    if (!state.pages.length) return
    $('#sidebar').hidden = false
    $('#query').focus()
    $('#query').select()
  },
  rotate: () => {
    if (state.readOnly || !current()) return
    commitEditors()
    if (!current().sourceIndex || current().items.length) return notify('Rotation is available for imported PDF pages before markup.')
    change(() => { current().rotation = (current().rotation + 90) % 360 })
    buildPages()
  },
  more: anchor => {
    const rect = anchor.getBoundingClientRect()
    context.replaceChildren(...[
      ['New Page','add-page'], ['Delete Page','delete-page'], ['Move Page Up','page-up'], ['Move Page Down','page-down'], ['Rotate Page','rotate']
    ].map(([label, id]) => localButton(label, () => { context.hidden = true; commands[id]() })))
    showFloating(context, rect.left, rect.bottom + 5)
  }
}

function setMode(mode) {
  commitEditors()
  state.mode = mode
  state.tool = ''
  state.pending = null
  context.hidden = palette.hidden = true
  updateTools()
}

function localizeStaticInterface() {
  for (const node of document.querySelectorAll('#welcome p, #welcome button, #welcome h2, #page-tools strong')) {
    node.textContent = t(node.textContent.trim())
  }
  const keys = {
    'Find next': 'Next Match', 'Add page': 'New Page', 'Delete page': 'Delete Page',
    'Previous page': 'Previous Page', 'Next page': 'Next Page',
    'Fit to window': 'Fit to Window', 'Zoom out': 'Zoom Out', 'Zoom in': 'Zoom In'
  }
  for (const node of document.querySelectorAll('[title], [placeholder], [aria-label]')) {
    for (const attribute of ['title', 'placeholder', 'aria-label']) {
      const value = node.getAttribute(attribute)
      if (value) node.setAttribute(attribute, t(keys[value] ?? value))
    }
  }
}

async function chooseLanguage(firstLaunch) {
  if ($('#dialog').open) return
  const choices = [[systemChoice, t('Use System Language')], ...languages]
  const select = element('select', { ariaLabel: t('Language') },
    ...choices.map(([value, name]) => element('option', { value, textContent: name, dir: 'auto' })))
  select.value = languageSettings.choice || systemChoice
  const body = element('div', { className:'language-options' }, select)
  const next = element('button', { type:'submit', value:'apply', className:'primary', textContent:t('Continue') })
  const actions = firstLaunch ? [next] : [
    element('button', { type:'submit', value:'cancel', textContent:t('Cancel') }), next
  ]
  const dialog = modal('Choose your language', [body], actions)
  const close = $('header button', dialog)
  const preventCancel = event => event.preventDefault()
  close.hidden = firstLaunch
  if (firstLaunch) dialog.addEventListener('cancel', preventCancel)
  dialog.returnValue = 'cancel'
  select.focus()
  await new Promise(resolve => dialog.addEventListener('close', resolve, { once:true }))
  close.hidden = false
  dialog.removeEventListener('cancel', preventCancel)
  if (dialog.returnValue !== 'apply' || languageSettings.choice === select.value) return
  const locale = await window.folio.setLanguage(select.value)
  languageSettings.choice = select.value
  if (firstLaunch) {
    languageSettings.locale = locale
    setInterfaceLanguage(translations, locale)
  } else {
    const nextLocale = resolveLanguage(select.value, languageSettings.systemLocale)
    notify(translate(translations, nextLocale, 'Restart SioPDF to apply the language change.'))
  }
}

async function initializeInterface() {
  const [settings, table] = await Promise.all([
    window.folio.language(),
    fetch('./assets/interface-translations.json').then(response => response.json()).catch(() => ({}))
  ])
  languageSettings = settings
  translations = table
  setInterfaceLanguage(table, settings.locale)
  if (!settings.choice) await chooseLanguage(true)
  localizeStaticInterface()
  toolbar()
  refreshRecent().catch(notify)
}

const interfaceReady = initializeInterface()
interfaceReady.catch(notify)
window.folio.onCommand(action => interfaceReady.then(() => {
  const extension = action.startsWith('export-') ? action.slice(7) : ''
  return exportExtensions.includes(extension) ? exportDocument(extension) : commands[action]?.()
}).catch(notify))
window.folio.onOpen(file => interfaceReady.then(() => openFile(file)).catch(notify))

document.addEventListener('pointerdown', event => {
  if (!event.target.closest('#context, #palette, [data-action="more"], button[data-tool]') && !event.target.closest('dialog')) {
    context.hidden = palette.hidden = true
  }
  if (!event.target.closest('.page, #context, #palette, #format, dialog, button[data-tool]')) commitEditors()
  pointerDown(event)
})
document.addEventListener('pointermove', pointerMove)
document.addEventListener('pointerup', pointerUp)
document.addEventListener('pointercancel', () => { state.gesture = null })
document.addEventListener('contextmenu', contextMenu)
document.addEventListener('click', event => {
  const anchor = event.target.closest('button[data-action]')
  if (anchor) Promise.resolve(commands[anchor.dataset.action]?.(anchor)).catch(notify)
  const view = viewAt(event.target)
  const note = event.target.closest('.annotation.note')
  if (note && view && state.mode === 'select' && !state.tool) {
    const item = view.model.items.find(item => item.id === note.dataset.item)
    if (item) addNote(view, item, item).catch(notify)
  }
})
document.addEventListener('dblclick', event => {
  const view = viewAt(event.target)
  const item = view?.model.items.find(mark => mark.id === event.target.closest('[data-item]')?.dataset.item)
  if (item?.style && !state.readOnly && !state.tool) beginInline(view, item, true)
})
document.addEventListener('keydown', event => {
  if ($('#dialog').open) return
  if (event.key === 'Escape') {
    context.hidden = palette.hidden = true
    if (state.pending) {
      state.pending = null
      updateTools()
    }
  }
  if (event.key === 'Delete' && selectedItem() && !event.target.closest('input,textarea,select')) {
    removeItem(views.get(state.selected.page), selectedItem())
  }
})
$('#search').addEventListener('submit', event => { event.preventDefault(); search().catch(notify) })
for (const [id, callback] of [['#page-number', value => goTo((Number(value) || state.page + 1) - 1)], ['#zoom', value => {
  const percentage = Number(value.trim().replace(/%$/u, ''))
  if (percentage > 0) setZoom(percentage / 100)
  else $('#zoom').value = Math.round(state.scale * 100) + '%'
}]]) {
  const input = $(id)
  input.addEventListener('change', () => callback(input.value))
  input.addEventListener('keydown', event => {
    if (event.key === 'Enter') input.blur()
  })
}
