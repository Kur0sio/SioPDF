export const systemChoice = 'system'
export const languages = [
  ['en', 'English'], ['tr', 'Türkçe'], ['ru', 'Русский'], ['ko', '한국어'], ['ja', '日本語'],
  ['zh-Hans', '简体中文'], ['ka', 'ქართული'], ['ar', 'العربية'], ['es', 'Español'],
  ['fr', 'Français'], ['de', 'Deutsch']
]

export function resolveLanguage(choice, systemLocale) {
  if (languages.some(([code]) => code === choice)) return choice
  const base = systemLocale?.split(/[-_]/u)[0].toLowerCase()
  return base === 'zh' ? 'zh-Hans' : languages.some(([code]) => code === base) ? base : 'en'
}

export function translate(table, locale, key) {
  return table[locale]?.[key] ?? key
}
