//! HarmonyOS application menu bar, matching the macOS menu where the platform
//! has an equivalent. `gpui-ohos` publishes this through the ArkUI menu plugin.
//!
//! Items run the same commands as keys.json and mods (`ShellAction`), so their
//! shortcuts come from the keymap and they stay in sync with the command list.

use gpui::*;
use herdr_shell::action::ShellAction;

pub fn init(cx: &mut App) {
    refresh_menus(cx);
}

/// Builds the menu again after keys.json loads and when layouts or the shown
/// layout change: menu items display their shortcut and the Layout submenu
/// marks the active layout.
pub fn refresh_menus(cx: &mut App) {
    let shown = crate::mods::shared("layout").and_then(|v| v.as_str().map(str::to_owned));
    cx.set_menus(menus(&crate::window::layout_names(), shown.as_deref()));
}

/// An item that runs a command as keys.json names it (`pane.split:right`).
fn command(title: &str, command: &str) -> MenuItem {
    MenuItem::Action {
        name: title.to_owned().into(),
        action: Box::new(ShellAction::new(command.to_owned())),
        os_action: None,
        checked: false,
        disabled: false,
    }
}

/// Menu items keep the terminal command's shortcut, while editing belongs to
/// a focused control that handles editing. Other focus keeps the terminal fallback.
pub fn dispatch_edit(action: &ShellAction, terminal_focused: bool, window: &mut Window, cx: &mut App) -> bool {
    if terminal_focused {
        return false;
    }
    let action: Box<dyn Action> = match action.id() {
        "terminal.copy" => Box::new(gpui_base::input::Copy),
        "terminal.paste" => Box::new(gpui_base::input::Paste),
        _ => return false,
    };
    if !window.is_action_available(action.as_ref(), cx) {
        return false;
    }
    window.dispatch_action(action, cx);
    true
}

pub(crate) fn menus(layouts: &[String], shown: Option<&str>) -> Vec<Menu> {
    let layout_items = layouts
        .iter()
        .map(|name| command(name, &format!("layout.switch:{name}")).checked(Some(name.as_str()) == shown))
        .chain([MenuItem::separator(), command("Next Layout", "layout.switch")]);
    vec![
        Menu::new("Herdr").items([
            command("What's New", "app.whats_new"),
            command("Check for Updates…", "app.settings:updates"),
            MenuItem::separator(),
            command("Settings…", "app.settings"),
            command("App Permissions…", "app.open_permissions"),
            MenuItem::separator(),
            command("Hide Herdr", "app.hide"),
            MenuItem::separator(),
            command("Quit Herdr", "app.quit"),
        ]),
        Menu::new("File").items([
            command("New Tab", "tab.new"),
            command("New Space", "space.new"),
            MenuItem::separator(),
            command("Split Right", "pane.split:right"),
            command("Split Down", "pane.split:down"),
            MenuItem::separator(),
            command("Rename Tab…", "tab.rename"),
            command("Rename Space…", "space.rename"),
            MenuItem::separator(),
            command("Close Pane", "pane.close"),
            command("Close Tab", "tab.close"),
            command("Close Space", "space.close"),
        ]),
        Menu::new("Edit").items([
            MenuItem::os_action("Copy", ShellAction::new("terminal.copy"), OsAction::Copy),
            MenuItem::os_action("Paste", ShellAction::new("terminal.paste"), OsAction::Paste),
            MenuItem::separator(),
            command("Find…", "terminal.search"),
        ]),
        Menu::new("View").items([
            MenuItem::submenu(Menu::new("Layout").items(layout_items)),
            command("Toggle Sidebar", "layout.toggle:sidebar"),
            command("Zoom Pane", "pane.zoom"),
            MenuItem::separator(),
            command("Actual Size", "app.zoom_reset"),
            command("Zoom In", "app.zoom_in"),
            command("Zoom Out", "app.zoom_out"),
            MenuItem::separator(),
            command("Toggle Full Screen", "window.fullscreen"),
            command("Command Palette…", "app.palette"),
        ]),
        Menu::new("Window").items([
            command("Minimize", "window.minimize"),
            command("Maximize", "window.maximize"),
            MenuItem::separator(),
            command("Go to Tab…", "mod.open:picker"),
            command("Next Tab", "tab.next"),
            command("Previous Tab", "tab.prev"),
            command("Next Space", "space.next"),
            command("Previous Space", "space.prev"),
            command("Next Agent", "agent.next"),
            command("Previous Agent", "agent.prev"),
        ]),
        Menu::new("Help").items([
            command("Keyboard Shortcuts", "app.help"),
            command("Welcome to Herdr", "app.welcome"),
            MenuItem::separator(),
            command("Send Feedback…", "app.feedback"),
        ]),
    ]
}
