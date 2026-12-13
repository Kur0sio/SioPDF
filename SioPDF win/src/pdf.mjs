import * as pdfjs from '../node_modules/pdfjs-dist/build/pdf.mjs'

const pdfjsRoot = new URL('../node_modules/pdfjs-dist/', import.meta.url)
pdfjs.GlobalWorkerOptions.workerSrc = new URL('build/pdf.worker.mjs', pdfjsRoot).href
const { PDFDocument, PDFName, PDFRawStream, decodePDFRawStream, degrees, rgb, BlendMode } = window.PDFLib
const sourceKey = PDFName.of('FolioSource')
const stateKey = PDFName.of('FolioWindowsState')
export const uid = () => crypto.randomUUID()
export const blankPage = (width = 612, height = 792) => ({ id: uid(), width, height, rotation: 0, items: [], writing: '' })
export const defaultStyle = { color: '#15171b', font: 'Segoe UI', size: 14, align: 'left', list: '', bold: false, italic: false, underline: false, strike: false }
export const fonts = ['Segoe UI', 'Arial', 'Calibri', 'Times New Roman', 'Georgia', 'Courier New']
export const writingMargin = 14

export async function loadPDF(bytes, password) {
  const task = pdfjs.getDocument({
    data: new Uint8Array(bytes), password, isEvalSupported: false, enableXfa: false,
    cMapUrl: new URL('cmaps/', pdfjsRoot).href, cMapPacked: true,
    standardFontDataUrl: new URL('standard_fonts/', pdfjsRoot).href,
    wasmUrl: new URL('wasm/', pdfjsRoot).href,
    iccUrl: new URL('iccs/', pdfjsRoot).href,
    useWorkerFetch: true
  })
  if (password) task.onPassword = () => task.destroy()
  return task.promise
}

export async function openDocument(bytes, password) {
  let source = new Uint8Array(bytes)
  try {
    const saved = await PDFDocument.load(source, { updateMetadata: false })
    const metadata = saved.catalog.lookupMaybe(stateKey, PDFRawStream)
    if (metadata) {
      const state = JSON.parse(new TextDecoder().decode(decodePDFRawStream(metadata).decode()))
      const original = saved.catalog.lookupMaybe(sourceKey, PDFRawStream)
      if (state.version === 1 && state.pages.length === saved.getPageCount()) {
        source = original ? decodePDFRawStream(original).decode() : null
        return { source, pdf: source ? await loadPDF(source) : null, pages: state.pages }
      }
    }
  } catch (error) {
    // PDF.js can still display documents pdf-lib cannot rewrite.
    if (!(error instanceof SyntaxError) && !/encrypted|password/i.test(error.message)) console.warn(error)
  }
  const pdf = await loadPDF(source, password)
  const pages = []
  for (let i = 1; i <= pdf.numPages; i++) {
    const page = await pdf.getPage(i)
    const view = page.getViewport({ scale: 1, rotation: 0 })
    pages.push({ id: uid(), sourceIndex: i, rotation: page.rotate, width: view.width, height: view.height, items: [] })
  }
  return { source, pdf, pages }
}

export function viewSize(page) {
  return page.rotation % 180 ? { width: page.height, height: page.width } : page
}

export function fontString(style) {
  return `${style.italic ? 'italic ' : ''}${style.bold ? 'bold ' : ''}${style.size}px "${style.font}", sans-serif`
}

const graphemes = new Intl.Segmenter(undefined, { granularity: 'grapheme' })

export function wrapLines(text, style, width, graphics = document.createElement('canvas').getContext('2d')) {
  graphics.font = fontString(style)
  const measure = value => graphics.measureText(value).width
  const lines = []
  text.replace(/\r\n?/g, '\n').split('\n').forEach((paragraph, index) => {
    const prefix = style.list === 'bullet' ? '•  ' : style.list === 'number' ? `${index + 1}.  ` : ''
    let line = prefix
    for (const token of paragraph.match(/\S+\s*|\s+/gu) || []) {
      if (line && measure(line + token.trimEnd()) > width && line !== prefix) {
        lines.push({ text: line.trimEnd(), justify: true })
        line = ''
      }
      if (measure(line + token.trimEnd()) > width) {
        for (const { segment: character } of graphemes.segment(token)) {
          if (line && measure(line + character) > width) {
            lines.push({ text: line, justify: false })
            line = ''
          }
          line += character
        }
      } else {
        line += token
      }
    }
    lines.push({ text: line.trimEnd(), justify: false })
  })
  return lines
}

export function itemHeight(item) {
  return Math.max(item.style.size * 1.2, wrapLines(item.text, item.style, item.w).length * item.style.size * 1.2)
}

export function drawText(context, text, style, x, y, width) {
  context.font = fontString(style)
  context.fillStyle = style.color
  context.strokeStyle = style.color
  context.textBaseline = 'top'
  context.textAlign = 'left'
  context.lineWidth = Math.max(.55, style.size / 22)
  const lines = wrapLines(text, style, width, context)
  lines.forEach(({ text: line, justify }, index) => {
    const firstLetter = line.match(/\p{L}/u)?.[0] || ''
    context.direction = /[\p{Script=Arabic}\p{Script=Hebrew}]/u.test(firstLetter) ? 'rtl' : 'ltr'
    const measured = context.measureText(line).width
    const top = y + index * style.size * 1.2
    let left = x
    if (style.align === 'center') left += (width - measured) / 2
    if (style.align === 'right' || (style.align === 'left' && context.direction === 'rtl')) left += width - measured
    let lineWidth = measured
    if (style.align === 'justify' && context.direction === 'ltr' && justify && line.trim().includes(' ')) {
      const words = line.split(/\s+/u)
      const gap = (width - words.reduce((sum, word) => sum + context.measureText(word).width, 0)) / (words.length - 1)
      let position = left
      for (const word of words) {
        context.fillText(word, position, top)
        position += context.measureText(word).width + gap
      }
      lineWidth = width
    } else {
      context.fillText(line, left, top)
    }
    for (const offset of [style.underline && 1.04, style.strike && .58].filter(Boolean)) {
      context.beginPath()
      context.moveTo(left, top + style.size * offset)
      context.lineTo(left + lineWidth, top + style.size * offset)
      context.stroke()
    }
  })
}

export function markPath(context, width, height, circle) {
  context.beginPath()
  if (circle) {
    context.ellipse(width / 2, height / 2, width * .32, height * .32, 0, 0, Math.PI * 2)
    context.fill()
  } else {
    context.moveTo(width * .15, height * .52)
    context.lineTo(width * .4, height * .76)
    context.lineTo(width * .86, height * .13)
    context.stroke()
  }
}

export function pointsBounds(points, padding) {
  const xs = points.map(point => point.x)
  const ys = points.map(point => point.y)
  const x = Math.min(...xs) - padding
  const y = Math.min(...ys) - padding
  return { x, y, w: Math.max(...xs) + padding - x, h: Math.max(...ys) + padding - y }
}

export function inRect(point, rect, padding = 0) {
  return point.x >= rect.x - padding && point.x <= rect.x + rect.w + padding
    && point.y >= rect.y - padding && point.y <= rect.y + rect.h + padding
}

export function inkContains(item, point) {
  if (!inRect(point, item, 4)) return false
  return item.points.some((end, index) => {
    const start = item.points[Math.max(0, index - 1)]
    const dx = end.x - start.x, dy = end.y - start.y
    const t = dx || dy ? Math.max(0, Math.min(1, ((point.x - start.x) * dx + (point.y - start.y) * dy) / (dx * dx + dy * dy))) : 0
    return Math.hypot(point.x - start.x - t * dx, point.y - start.y - t * dy) <= item.width / 2 + 4
  })
}

export function imageFrom(src) {
  return new Promise((resolve, reject) => {
    const image = new Image()
    image.onload = () => resolve(image)
    image.onerror = () => reject(new Error('This image could not be decoded.'))
    image.src = src
  })
}

export function scaleCanvas(w, h) {
  const canvas = document.createElement('canvas')
  canvas.width = Math.max(1, Math.ceil(w))
  canvas.height = Math.max(1, Math.ceil(h))
  return canvas
}

async function appearance(item) {
  if (item.kind === 'image') return item.src
  const canvas = scaleCanvas(item.w * 3, item.h * 3)
  const context = canvas.getContext('2d')
  context.scale(canvas.width / item.w, canvas.height / item.h)
  if (item.kind === 'text' || item.kind === 'replacement') {
    drawText(context, item.text, item.style, 0, 0, item.w)
  } else if (item.kind === 'mark') {
    context.fillStyle = context.strokeStyle = item.color
    context.lineCap = context.lineJoin = 'round'
    context.lineWidth = Math.max(1, item.w / 7)
    markPath(context, item.w, item.h, item.circle)
  } else if (item.kind === 'pen') {
    context.fillStyle = context.strokeStyle = item.color
    context.lineWidth = item.width
    context.lineJoin = context.lineCap = 'round'
    const first = item.points[0]
    context.beginPath()
    if (item.points.length === 1) {
      context.arc(first.x - item.x, first.y - item.y, item.width / 2, 0, Math.PI * 2)
      context.fill()
    } else {
      item.points.forEach((point, index) => context[index ? 'lineTo' : 'moveTo'](point.x - item.x, point.y - item.y))
      context.stroke()
    }
  }
  return canvas.toDataURL('image/png')
}

export async function saveDocument(source, pdf, pages) {
  const doc = source ? await PDFDocument.load(source, { updateMetadata: false }) : await PDFDocument.create()
  const originals = doc.getPages().slice()
  const desiredIndices = pages.filter(page => page.sourceIndex).map(page => page.sourceIndex)
  const structureChanged = originals.length !== pages.length || desiredIndices.some((index, offset) => index !== offset + 1)
  if (structureChanged) {
    for (let index = doc.getPageCount() - 1; index >= 0; index--) doc.removePage(index)
    for (const page of pages) {
      doc.addPage(page.sourceIndex ? originals[page.sourceIndex - 1] : [page.width, page.height])
    }
  }
  const form = pages.some(page => page.items.some(item => item.kind === 'widget')) ? doc.getForm() : null
  for (const [index, page] of pages.entries()) {
    const target = doc.getPage(index)
    target.setRotation(degrees(page.rotation))
    const sourcePage = page.sourceIndex && await pdf.getPage(page.sourceIndex)
    const viewport = sourcePage?.getViewport({ scale: 1, rotation: page.rotation })
    const crop = target.getCropBox()
    const height = viewSize(page).height
    const point = (x, y) => viewport ? viewport.convertToPdfPoint(x, y) : [crop.x + x, crop.y + height - y]
    const writingStyle = page.writingStyle || defaultStyle
    const writingWidth = viewSize(page).width - writingMargin * 2
    const writing = page.writing ? [{
      kind: 'text', x: writingMargin, y: writingMargin, w: writingWidth,
      h: Math.min(height - writingMargin * 2, wrapLines(page.writing, writingStyle, writingWidth).length * writingStyle.size * 1.2),
      text: page.writing, style: writingStyle
    }] : []
    const position = item => {
      const [x, y] = point(item.x, item.y + item.h)
      return { x, y, width: item.w, height: item.h, rotate: degrees(sourcePage ? page.rotation : 0) }
    }
    if (!sourcePage && page.rotation) {
      throw new Error('Rotate written pages back before saving.')
    }
    for (const item of [...writing, ...page.items]) {
      if (item.kind === 'widget') {
        const field = form.getField(item.fieldName)
        if (field.constructor.name === 'PDFTextField') field.setText(item.text)
        else if (field.constructor.name === 'PDFCheckBox') item.checked ? field.check() : field.uncheck()
        continue
      }
      if (item.kind === 'note') {
        const bounds = position(item)
        const annotation = doc.context.obj({
          Type: 'Annot', Subtype: 'Text',
          Rect: [bounds.x, bounds.y, bounds.x + item.w, bounds.y + item.h],
          Contents: window.PDFLib.PDFHexString.fromText(item.text),
          Name: 'Comment', C: [1, .84, .3], F: 4
        })
        target.node.addAnnot(doc.context.register(annotation))
      } else if (item.kind === 'highlight' || item.kind === 'replacement') {
        const rectangles = item.rects || [item.original]
        const color = item.kind === 'highlight' ? colorRGB(item.color) : rgb(1, 1, 1)
        rectangles.forEach(rect => target.drawRectangle({
          ...position(rect), color,
          opacity: item.kind === 'highlight' ? .42 : 1,
          blendMode: item.kind === 'highlight' ? BlendMode.Multiply : BlendMode.Normal
        }))
        if (item.kind === 'highlight') continue
        target.drawImage(await doc.embedPng(await appearance(item)), position(item))
      } else {
        target.drawImage(await doc.embedPng(await appearance(item)), position(item))
      }
    }
  }
  if (source) doc.catalog.set(sourceKey, doc.context.register(doc.context.flateStream(source)))
  const metadata = JSON.stringify({ version: 1, pages })
  doc.catalog.set(stateKey, doc.context.register(doc.context.flateStream(new TextEncoder().encode(metadata))))
  return doc.save({ updateFieldAppearances: Boolean(form) })
}

function colorRGB(hex) {
  const components = hex.match(/[0-9a-f]{2}/gi).map(value => parseInt(value, 16) / 255)
  return rgb(...components)
}

export function pageTextItems(content, viewport) {
  const { Util } = pdfjs
  return content.items.filter(item => item.str?.trim()).map(item => {
    const matrix = Util.transform(viewport.transform, item.transform)
    const fontSize = Math.hypot(matrix[2], matrix[3])
    const angle = Math.atan2(matrix[1], matrix[0])
    const width = item.width || fontSize
    const font = content.styles[item.fontName]
    const ascent = font?.ascent > 0 ? font.ascent : .85
    return {
      x: matrix[4] + (Math.sin(angle) * fontSize * ascent),
      y: matrix[5] - (Math.cos(angle) * fontSize * ascent),
      w: width, h: fontSize * 1.1, angle, text: item.str, hasEOL: item.hasEOL, fontSize,
      family: font?.fontFamily || 'sans-serif'
    }
  })
}

const answerGlyph = /[□☐▢◻◯○◦〇]/u
export function glyphAnswers(items) {
  const context = document.createElement('canvas').getContext('2d')
  const result = []
  for (const item of items) {
    if (!answerGlyph.test(item.text) || Math.abs(item.angle) > .15) continue
    context.font = `${item.fontSize}px ${item.family}`
    const whole = context.measureText(item.text).width || 1
    const ratio = item.w / whole
    let prefix = ''
    for (const character of item.text) {
      if (answerGlyph.test(character)) {
        const glyph = context.measureText(character)
        const size = Math.max(4, Math.min(item.fontSize * .85, glyph.width * ratio * .82))
        const x = item.x + (context.measureText(prefix).width + glyph.width / 2) * ratio - size / 2
        result.push({ x, y: item.y + (item.h - size) / 2, w: size, h: size, circle: /[◯○◦〇]/u.test(character) })
      }
      prefix += character
    }
  }
  return result
}

export { pdfjs }
