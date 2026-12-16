declare const systemdBridge: {
  spawn(binPath: string, argsJson: string, logPath: string, pidfile: string, envJson?: string): number;
  pidFromPidfile(pidfile: string): number;
  killPid(pid: number, signal: number): number;
  killAndWait(pid: number, signal: number, timeoutMs: number): number;
  runCapture(binPath: string, argsJson: string, envJson: string, timeoutMs: number): string;
  installRuntime(path: string, data: ArrayBuffer): number;
  writeTextFile(path: string, text: string, mode: number): number;
};

export default systemdBridge;
