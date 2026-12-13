import { translate } from './language.mjs'

let strings = {}
let locale = 'en'

export function setInterfaceLanguage(table, language) {
  strings = table
  locale = language
  document.documentElement.lang = language
  document.documentElement.dir = language === 'ar' ? 'rtl' : 'ltr'
}

export function t(key) {
  return translate(strings, locale, key)
}

export const $ = (query, root = document) => root.querySelector(query)
export const element = (name, properties = {}, ...children) => {
  const node = document.createElement(name)
  Object.assign(node, properties)
  node.append(...children)
  return node
}

const symbols = {
  open: '<path d="M3 7V5h6l2 2h10v12H3z"/><path d="M3 9h18"/>',
  save: '<path d="M4 4h14l2 2v14H4zM8 4v6h8V4M8 20v-6h8v6"/>',
  sidebar: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="M9 4v16"/>',
  undo: '<path d="M8 7 3 12l5 5m-5-5h12a5 5 0 0 1 0 10" transform="translate(0 -2)"/>',
  redo: '<path d="m8 7-5 5 5 5m-5-5h12a5 5 0 0 1 0 10" transform="translate(24 -2) scale(-1 1)"/>',
  highlight: '<path d="m4 15 5 5 2-4L21 6l-3-3L8 13zm0 0-1 5 5-1M3 22h17"/>',
  pen: '<path d="m12 3 5 10-3 4v4h-4v-4l-3-4zm0 0v10"/><circle cx="12" cy="13" r="1"/>',
  erase: '<path d="m3 14 10-10a2 2 0 0 1 3 0l5 5a2 2 0 0 1 0 3l-8 8H9zM8 9l9 9M13 20h8"/>',
  text: '<path stroke-width="2.7" d="M5 6h14m-7 0v13"/>',
  photo: '<rect x="3" y="4" width="18" height="16" rx="2"/><circle cx="8" cy="9" r="1.4"/><path d="m4 16 4-4 4 4 4-5 5 5"/>',
  signature: '<path d="M3 18h18M3 14C9 11 11 4 8 4c-4 0-3 12 2 10 3-1 4-5 5-3s0 3 2 2l3-2"/>',
  more: '<circle cx="12" cy="12" r="9"/><path stroke-width="2.6" d="M8 12h.1m3.9 0h.1m3.9 0h.1"/>',
  left: '<path d="M4 5h16M4 9h10M4 13h16M4 17h10"/>',
  center: '<path d="M4 5h16M7 9h10M4 13h16M7 17h10"/>',
  right: '<path d="M4 5h16M10 9h10M4 13h16M10 17h10"/>',
  justify: '<path d="M4 5h16M4 9h16M4 13h16M4 17h16"/>',
  bullet: '<path d="M9 6h11M9 12h11M9 18h11M4 6h.1M4 12h.1M4 18h.1"/>',
  number: '<path d="M10 6h10m-10 6h10m-10 6h10M4 4h1v4m-1 3h2v2H4v2h2m-2 2h2v4H4"/>',
  cut: '<circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="m8 8 12 12M8 16 20 4"/>',
  copy: '<rect x="8" y="8" width="12" height="13" rx="2"/><path d="M15 8V5a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h2"/>',
  paste: '<path d="M9 5H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7a2 2 0 0 0-2-2h-3"/><rect x="9" y="3" width="6" height="4" rx="1"/>'
}

export function button(label, action, icon, text = label, localize = true) {
  const localLabel = localize ? t(label) : label
  const node = element('button', { type: 'button', title: localLabel, ariaLabel: localLabel })
  if (action) node.dataset.action = action
  if (symbols[icon]) {
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    svg.setAttribute('viewBox', '0 0 24 24')
    svg.setAttribute('fill', 'none')
    svg.setAttribute('stroke', 'currentColor')
    svg.setAttribute('stroke-width', '1.65')
    svg.setAttribute('stroke-linecap', 'round')
    svg.setAttribute('stroke-linejoin', 'round')
    svg.setAttribute('aria-hidden', 'true')
    svg.innerHTML = symbols[icon]
    node.append(svg)
  } else node.textContent = localize ? t(text) : text
  return node
}

export function toggle(button, active) {
  button.classList.toggle('active', active)
  button.setAttribute('aria-pressed', String(active))
}

export function showFloating(node, x, y) {
  node.hidden = false
  node.style.left = Math.max(7, Math.min(x, window.innerWidth - node.offsetWidth - 7)) + 'px'
  const top = y + node.offsetHeight > window.innerHeight - 7 ? y - node.offsetHeight - 8 : y
  node.style.top = Math.max(7, top) + 'px'
}

export function modal(title, body, actions = []) {
  const dialog = $('#dialog')
  if (dialog.open) dialog.close()
  $('h2', dialog).textContent = t(title)
  $('.dialog-body', dialog).replaceChildren(...body)
  $('.dialog-actions', dialog).replaceChildren(...actions)
  dialog.showModal()
  return dialog
}

export function ask(title, message, { value = '', type = 'text', buttonText = 'Continue' } = {}) {
  return new Promise(resolve => {
    const input = element(type === 'textarea' ? 'textarea' : 'input', { value, ariaLabel: t(title), dir: 'auto' })
    if (type !== 'textarea') input.type = type
    const submit = element('button', { type: 'submit', value: 'accept', textContent: t(buttonText), className: 'primary' })
    const cancel = element('button', { type: 'submit', value: 'cancel', textContent: t('Cancel') })
    const dialog = modal(title, [element('p', { textContent: t(message) }), input], [cancel, submit])
    dialog.returnValue = 'cancel'
    dialog.addEventListener('close', () => resolve(dialog.returnValue === 'accept' ? input.value : null), { once: true })
    input.focus()
    input.select()
  })
}
