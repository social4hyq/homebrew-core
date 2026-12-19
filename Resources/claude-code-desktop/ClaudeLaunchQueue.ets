// Process-local handoff: never persist or log authentication links.
export class ClaudeLaunchQueue {
  private static pending: string[] = [];

  static capture(uri: string | undefined, parameters?: Record<string, Object>): boolean {
    if (ClaudeLaunchQueue.enqueue(uri)) {
      return true;
    }
    if (parameters === undefined || parameters === null) {
      return false;
    }
    for (const key of ['uri', 'url', 'link', 'data', 'deepLink', 'deep_link', 'callbackUrl', 'callback_url']) {
      const value = parameters[key];
      if (typeof value === 'string' && ClaudeLaunchQueue.enqueue(value)) {
        return true;
      }
    }
    const browserPageUrl = parameters['ag.extra.param.key.browser_page_url'];
    if (typeof browserPageUrl === 'string') {
      if (ClaudeLaunchQueue.enqueue(browserPageUrl)) {
        return true;
      }
      let callbackPageUrl = browserPageUrl;
      for (let attempt = 0; attempt < 2; attempt++) {
        try {
          const decodedPageUrl = decodeURIComponent(callbackPageUrl);
          if (decodedPageUrl === callbackPageUrl) break;
          callbackPageUrl = decodedPageUrl;
        } catch (_error) {
          break;
        }
      }
      const codeMatch = callbackPageUrl.match(/[?&#]code=([^&#]*)/);
      const nonceMatch = callbackPageUrl.match(/[?&#]hop_nonce=([^&#]*)/);
      if (codeMatch !== null && nonceMatch !== null) {
        try {
          const code = decodeURIComponent(codeMatch[1].replace(/\+/g, ' '));
          const nonce = decodeURIComponent(nonceMatch[1].replace(/\+/g, ' '));
          const callback = `claude://login/google-auth?code=${encodeURIComponent(code)}&hop_nonce=${encodeURIComponent(nonce)}`;
          return ClaudeLaunchQueue.enqueue(callback);
        } catch (_error) {
          return false;
        }
      }
    }
    const code = parameters['code'];
    const nonce = parameters['hop_nonce'];
    if (typeof code === 'string' && typeof nonce === 'string') {
      const callback = `claude://login/google-auth?code=${encodeURIComponent(code)}&hop_nonce=${encodeURIComponent(nonce)}`;
      return ClaudeLaunchQueue.enqueue(callback);
    }
    return false;
  }

  private static enqueue(uri: string | undefined): boolean {
    if (typeof uri !== 'string' || !uri.toLowerCase().startsWith('claude://')) {
      return false;
    }
    if (uri.length <= 8192 && ClaudeLaunchQueue.pending.length < 8) {
      ClaudeLaunchQueue.pending.push(uri);
    }
    return true;
  }

  static take(): string[] {
    const result = ClaudeLaunchQueue.pending;
    ClaudeLaunchQueue.pending = [];
    return result;
  }
}
