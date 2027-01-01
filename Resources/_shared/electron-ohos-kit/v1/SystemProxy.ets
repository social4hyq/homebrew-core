import connection from '@ohos.net.connection';
import fs from '@ohos.file.fs';

interface ProxySnapshot {
  host: string;
  port: number;
  username: string;
  password: string;
  exclusionList: string[];
}

export class SystemProxy {
  private generation: number = 0;

  cancel(): void {
    this.generation += 1;
  }

  refresh(filesDir: string): void {
    const generation = ++this.generation;
    const target = filesDir + '/electron-system-proxy.json';
    connection.getDefaultHttpProxy().then((proxy) => {
      if (generation !== this.generation) {
        return;
      }
      const snapshot: ProxySnapshot = {
        host: proxy?.host ?? '',
        port: proxy?.port ?? 0,
        username: proxy?.username ?? '',
        password: proxy?.password ?? '',
        exclusionList: proxy?.exclusionList ?? [],
      };
      const file = fs.openSync(target + '.tmp', fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, JSON.stringify(snapshot));
      } finally {
        fs.closeSync(file.fd);
      }
      fs.renameSync(target + '.tmp', target);
    }).catch(() => {
      if (generation === this.generation) {
        try {
          fs.unlinkSync(target);
        } catch (ignored) {
          // A missing snapshot leaves proxy resolution to the caller.
        }
      }
    });
  }
}
