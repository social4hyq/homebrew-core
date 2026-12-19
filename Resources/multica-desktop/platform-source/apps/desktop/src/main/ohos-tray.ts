import { app, Menu, Tray, nativeImage } from "electron";
import { join } from "path";

let tray: Tray | null = null;

// Register the OHOS status bar item before the first window is created.
export function setupOhosTray(showWindow: () => void): boolean {
  if (process.platform !== "openharmony" || process.env.MULTICA_DESKTOP_NO_TRAY === "1") return false;
  try {
    const icon = nativeImage.createFromPath(join(__dirname, "tray-icon.png"));
    tray = new Tray(icon);
    tray.setToolTip("Multica");
    tray.on("click", showWindow);
    tray.setContextMenu(Menu.buildFromTemplate([
      { label: "显示窗口", click: showWindow },
      { type: "separator" },
      { label: "退出应用", click: () => app.quit() },
    ]));
    return true;
  } catch (error) {
    tray?.destroy();
    tray = null;
    console.error("MULTICA_TRAY_UNAVAILABLE", error);
    return false;
  }
}
