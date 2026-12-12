import { common } from "@kit.AbilityKit";
import { fileIo as fs, picker } from "@kit.CoreFileKit";
import { DefaultXComponent } from "@ohos-rs/ability";

@Entry
@Component
struct Index {
  @StorageLink("herdrNeedsPairing") needsPairing: boolean = false;
  @StorageProp("herdrFilesDir") filesDir: string = "";
  @State confText: string = "addr=127.0.0.1:8765\ntoken=";
  @State statusMsg: string = "";

  private saveAndRestart(raw: string): void {
    const normalized = raw.trim();
    if (!normalized.includes("token=")) {
      this.statusMsg = "配置无效：需要包含 token= 行";
      return;
    }
    try {
      const dir = `${this.filesDir}/herdr-app`;
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const target = `${dir}/bridge.conf`;
      const file = fs.openSync(target, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, normalized + "\n");
      } finally {
        fs.closeSync(file.fd);
      }
      this.needsPairing = false;
      try {
        const ctx = getContext(this) as common.UIAbilityContext;
        ctx.getApplicationContext().restartApp({
          bundleName: "com.social4hyq.herdrapp",
          abilityName: "EntryAbility",
        });
      } catch (err) {
        this.statusMsg = "已保存 bridge.conf，请手动重新打开应用";
      }
    } catch (err) {
      this.statusMsg = `保存失败: ${err}`;
    }
  }

  private async importConfigFile(): Promise<void> {
    try {
      const docPicker = new picker.DocumentViewPicker();
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      const uris = await docPicker.select(opts);
      if (!uris || uris.length === 0) {
        return;
      }
      const file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
      try {
        const buf = new ArrayBuffer(8192);
        const readLen = fs.readSync(file.fd, buf);
        const bytes = new Uint8Array(buf, 0, readLen);
        let text = "";
        for (let i = 0; i < bytes.length; i++) {
          text += String.fromCharCode(bytes[i]);
        }
        this.saveAndRestart(text);
      } finally {
        fs.closeSync(file.fd);
      }
    } catch (err) {
      this.statusMsg = `导入失败: ${err}`;
    }
  }

  build() {
    RelativeContainer() {
      if (this.needsPairing) {
        Column({ space: 16 }) {
          Text("Herdr 宿主桥接配对")
            .fontSize(22)
            .fontWeight(FontWeight.Bold);
          Text("侧载版需要连接宿主侧的 herdr-bridge 服务。\n请在终端确认服务已启动，并导入 ~/.config/herdr-app/bridge.conf 或粘贴配置内容：")
            .fontSize(14)
            .fontColor("#666666")
            .textAlign(TextAlign.Center);
          Button("选择并导入 bridge.conf")
            .onClick(() => {
              this.importConfigFile();
            });
          TextArea({ text: this.confText, placeholder: "addr=127.0.0.1:8765\ntoken=..." })
            .height(110)
            .width("80%")
            .onChange((val: string) => {
              this.confText = val;
            });
          Button("保存配置并重启")
            .onClick(() => {
              this.saveAndRestart(this.confText);
            });
          if (this.statusMsg) {
            Text(this.statusMsg)
              .fontSize(13)
              .fontColor("#D93025");
          }
        }
        .width("100%")
        .height("100%")
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .padding(32);
      } else {
        DefaultXComponent({ moduleName: "gpui_demo" })
          .width("100%")
          .height("100%");
      }
    }
    .width("100%")
    .height("100%");
  }
}
