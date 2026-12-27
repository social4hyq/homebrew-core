if (process.platform === 'openharmony') {
  Object.defineProperty(process, 'platform', { value: 'linux', configurable: true });
}
