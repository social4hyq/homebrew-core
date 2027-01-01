declare const systemdBridge: {
  spawn(binPath: string, args: string[], logPath: string, pidfile: string, envs: string[]): number;
  pidFromPidfile(pidfile: string): number;
  killAndWait(pid: number, signal: number, timeoutMs: number): number;
  runCapture(binPath: string, args: string[], envs: string[], timeoutMs: number): string;
  installRuntime(path: string, data: ArrayBuffer): number;
  writeTextFile(path: string, text: string, mode: number): number;
};

export default systemdBridge;
