import { defineI18n } from 'fumadocs-core/i18n';
import { defineI18nUI } from 'fumadocs-ui/i18n';

export const i18n = defineI18n({
  languages: ['en', 'zh'],
  defaultLanguage: 'en',
  hideLocale: 'never',
  parser: 'dot',
});

export type Locale = (typeof i18n.languages)[number];

export function isLocale(value: string): value is Locale {
  return (i18n.languages as readonly string[]).includes(value);
}

export const i18nUI = defineI18nUI(i18n, {
  en: {
    displayName: 'English',
  },
  zh: {
    displayName: '中文',
    'Search(search trigger)': '搜索文档',
    'Search(search dialog)': '搜索文档……',
    'No results found(search dialog)': '未找到匹配结果',
    'On this page(table of contents)': '本页目录',
    'Table of Contents(inline table of contents)': '本页目录',
    'No Headings(table of contents)': '无目录',
    'Next Page(pagination)': '下一页',
    'Previous Page(pagination)': '上一页',
    'Edit on GitHub(edit page)': '在 GitHub 上编辑',
    'Last updated on(page footer)': '最后更新于',
    'Choose a language(language switcher)': '切换语言',
    'Choose a language(language switcher)(aria-label)': '切换语言',
    'Toggle Theme(theme switcher)(aria-label)': '切换主题',
    'Light(theme switcher)(aria-label)': '浅色',
    'Dark(theme switcher)(aria-label)': '深色',
    'System(theme switcher)(aria-label)': '跟随系统',
    'Page Not Found(404 page)': '页面未找到',
    'Back to Home(404 page)': '返回首页',
    'Copy Text(code block)(aria-label)': '复制代码',
    'Copied Text(code block)(aria-label)': '已复制',
    'Open Search(search trigger)(aria-label)': '打开搜索',
    'Close Search(search dialog)(aria-label)': '关闭搜索',
    'Open Sidebar(sidebar)(aria-label)': '打开侧边栏',
    'Close Sidebar(sidebar)(aria-label)': '关闭侧边栏',
    'Hide Sidebar(sidebar)': '隐藏侧边栏',
    'Show Sidebar(sidebar)': '显示侧边栏',
  },
});
