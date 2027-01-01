import i18n from '@ohos.i18n';

export type LanguageMode = 'system' | 'zh' | 'en';

export function isChineseLocale(raw: string | undefined): boolean {
  if (raw === undefined) {
    return true;
  }
  const normalized = raw.trim().toLowerCase().replace(/_/g, '-');
  if (normalized.length === 0) {
    return true;
  }
  return normalized === 'zh' || normalized.startsWith('zh-');
}

export function detectSystemChinese(configLanguage?: string): boolean {
  let locale = configLanguage !== undefined ? configLanguage.trim() : '';
  if (locale.length === 0) {
    try {
      locale = i18n.System.getSystemLanguage().trim();
    } catch (error) {
      locale = '';
    }
  }
  return isChineseLocale(locale);
}

export function resolveChinese(mode: string, systemZh: boolean): boolean {
  if (mode === 'zh') {
    return true;
  }
  if (mode === 'en') {
    return false;
  }
  return systemZh;
}

export function pickText(isZh: boolean, zh: string, en: string): string {
  return isZh ? zh : en;
}
