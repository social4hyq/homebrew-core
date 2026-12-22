//! HarmonyOS application menu: one menu model feeds both the native
//! `cx.set_menus` bridge and the themed GPUI `app-menu` popup.
//!
//! Items run the same commands as keys.json and mods (`ShellAction`), so their
//! shortcuts come from the keymap and stay in sync with the command list.

use gpui::*;
use herdr_shell::action::ShellAction;
use serde_json::{Value, json};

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

/// The menu model consumed by the OHOS app-menu mod (`herdr.menu()`).
pub(crate) fn menu_json() -> Value {
    let shown = crate::mods::shared("layout").and_then(|v| v.as_str().map(str::to_owned));
    model(&crate::window::layout_names(), shown.as_deref())
}

/// An item that runs a command as keys.json names it (`pane.split:right`).
fn item(label: &str, cmd: &str, args: Option<Value>, icon: Option<&str>) -> Value {
    let mut item = json!({ "label": label, "cmd": cmd });
    if let Some(args) = args {
        item["args"] = args;
    }
    if let Some(icon) = icon {
        item["icon"] = json!(icon);
    }
    item
}

fn with_disabled(mut item: Value, disabled: bool) -> Value {
    if disabled {
        item["disabled"] = json!(true);
    }
    item
}

fn separator() -> Value {
    json!({ "separator": true })
}

fn submenu(label: &str, items: Vec<Value>) -> Value {
    json!({ "submenu": { "label": label, "items": items } })
}

/// The state-sensitive parts of the menu, read from the snapshot mods see:
/// window flags, layout nodes, spaces, tabs, agents and panes.
#[derive(Default)]
struct MenuState {
    maximized: bool,
    fullscreen: bool,
    sidebar_hidden: Option<bool>,
    zoomed: Option<bool>,
    focused_pane: bool,
    tabs: usize,
    spaces: usize,
    agents: usize,
}

fn node_with_id<'a>(node: &'a Value, id: &str) -> Option<&'a Value> {
    if node.get("id").and_then(Value::as_str) == Some(id) {
        return Some(node);
    }
    node.get("children")?.as_array()?.iter().find_map(|child| node_with_id(child, id))
}

impl MenuState {
    fn live() -> Self {
        crate::mods::with_snapshot(|snapshot| {
            let win = &snapshot.window;
            let sidebar_hidden = node_with_id(&snapshot.layout, "sidebar")
                .map(|node| node.get("hidden").and_then(Value::as_bool).unwrap_or(false));
            let panes = snapshot.panes.as_array().map(Vec::as_slice).unwrap_or_default();
            let focused = panes.iter().find(|pane| pane.get("focused").and_then(Value::as_bool) == Some(true));
            let spaces = snapshot.spaces.as_array().map(Vec::as_slice).unwrap_or_default();
            let active_space = spaces.iter().find(|space| space.get("active").and_then(Value::as_bool) == Some(true));
            let tabs = active_space
                .and_then(|space| space.get("tabs"))
                .and_then(Value::as_array)
                .map_or(0, Vec::len);
            Self {
                maximized: win.get("maximized").and_then(Value::as_bool).unwrap_or(false),
                fullscreen: win.get("fullscreen").and_then(Value::as_bool).unwrap_or(false),
                sidebar_hidden,
                zoomed: focused.map(|pane| pane.get("zoomed").and_then(Value::as_bool).unwrap_or(false)),
                focused_pane: focused.is_some(),
                tabs,
                spaces: spaces.len(),
                agents: snapshot.agents.as_array().map_or(0, Vec::len),
            }
        })
    }
}

/// The single source of truth for the OHOS menu tree.
pub(crate) fn model(layouts: &[String], shown: Option<&str>) -> Value {
    model_with(layouts, shown, &MenuState::live())
}

fn model_with(layouts: &[String], shown: Option<&str>, state: &MenuState) -> Value {
    let layout_items = layouts
        .iter()
        .map(|name| {
            let mut row = item(name, "layout.switch", Some(json!({ "name": name })), None);
            if Some(name.as_str()) == shown {
                row["checked"] = json!(true);
            }
            row
        })
        .chain([separator(), item("Next Layout", "layout.switch", None, Some("layers"))])
        .collect();
    let mut sidebar = item("Toggle Sidebar", "layout.toggle", Some(json!({ "id": "sidebar" })), Some("sidebar"));
    if let Some(hidden) = state.sidebar_hidden {
        sidebar["checked"] = json!(!hidden);
    }
    let mut zoom = item("Zoom Pane", "pane.zoom", None, Some("square"));
    if let Some(zoomed) = state.zoomed {
        zoom["checked"] = json!(zoomed);
    }
    let zoom = with_disabled(zoom, !state.focused_pane);
    let mut fullscreen = item("Toggle Full Screen", "window.fullscreen", None, Some("monitor"));
    fullscreen["checked"] = json!(state.fullscreen);
    let maximize = item(
        if state.maximized { "Restore" } else { "Maximize" },
        "window.maximize",
        None,
        Some("monitor"),
    );
    json!([
        {
            "id": "herdr",
            "label": "Herdr",
            "items": [
                item("What's New", "app.whats_new", None, Some("clock")),
                item("Check for Updates…", "app.settings", Some(json!({ "section": "updates" })), Some("settings")),
                separator(),
                item("Settings…", "app.settings", None, Some("settings")),
                item("App Permissions…", "app.open_permissions", None, Some("server")),
                separator(),
                item("Hide Herdr", "app.hide", None, Some("minus")),
                separator(),
                item("Quit Herdr", "app.quit", None, Some("x")),
            ]
        },
        {
            "id": "file",
            "label": "File",
            "items": [
                item("New Tab", "tab.new", None, Some("plus")),
                item("New Space", "space.new", None, Some("folder-plus")),
                separator(),
                item("Split Right", "pane.split", Some(json!({ "direction": "right" })), Some("panel-right")),
                item("Split Down", "pane.split", Some(json!({ "direction": "down" })), Some("panel-bottom")),
                separator(),
                item("Rename Tab…", "tab.rename", None, Some("square-pen")),
                item("Rename Space…", "space.rename", None, Some("square-pen")),
                separator(),
                with_disabled(item("Close Pane", "pane.close", None, Some("x")), !state.focused_pane),
                with_disabled(item("Close Tab", "tab.close", None, Some("x")), state.tabs == 0),
                with_disabled(item("Close Space", "space.close", None, Some("x")), state.spaces == 0),
            ]
        },
        {
            "id": "edit",
            "label": "Edit",
            "items": [
                item("Copy", "terminal.copy", None, Some("files")),
                item("Paste", "terminal.paste", None, Some("file-text")),
                separator(),
                item("Find…", "terminal.search", None, Some("search")),
            ]
        },
        {
            "id": "view",
            "label": "View",
            "items": [
                submenu("Layout", layout_items),
                sidebar,
                zoom,
                separator(),
                item("Actual Size", "app.zoom_reset", None, Some("square")),
                item("Zoom In", "app.zoom_in", None, Some("plus")),
                item("Zoom Out", "app.zoom_out", None, Some("minus")),
                separator(),
                fullscreen,
                item("Command Palette…", "app.palette", None, Some("search")),
            ]
        },
        {
            "id": "window",
            "label": "Window",
            "items": [
                item("Minimize", "window.minimize", None, Some("minus")),
                maximize,
                separator(),
                item("Go to Tab…", "mod.open", Some(json!({ "name": "picker" })), Some("layers")),
                with_disabled(item("Next Tab", "tab.next", None, Some("chevron-right")), state.tabs < 2),
                with_disabled(item("Previous Tab", "tab.prev", None, Some("chevron-left")), state.tabs < 2),
                with_disabled(item("Next Space", "space.next", None, Some("chevron-right")), state.spaces < 2),
                with_disabled(item("Previous Space", "space.prev", None, Some("chevron-left")), state.spaces < 2),
                with_disabled(item("Next Agent", "agent.next", None, Some("terminal")), state.agents < 2),
                with_disabled(item("Previous Agent", "agent.prev", None, Some("terminal")), state.agents < 2),
            ]
        },
        {
            "id": "help",
            "label": "Help",
            "items": [
                item("Keyboard Shortcuts", "app.help", None, Some("terminal")),
                item("Welcome to Herdr", "app.welcome", None, Some("layers")),
                separator(),
                item("Send Feedback…", "app.feedback", None, Some("square-pen")),
            ]
        },
    ])
}

fn command_string(item: &Value) -> Option<String> {
    let cmd = item.get("cmd").and_then(Value::as_str)?;
    let Some(args) = item.get("args").and_then(Value::as_object) else {
        return Some(cmd.to_owned());
    };
    if args.len() == 1
        && let Some(value) = args.values().next().and_then(Value::as_str)
    {
        return Some(format!("{cmd}:{value}"));
    }
    Some(cmd.to_owned())
}

fn menu_item(item: &Value) -> Option<MenuItem> {
    if item.get("separator").and_then(Value::as_bool) == Some(true) {
        return Some(MenuItem::separator());
    }
    if let Some(menu) = item.get("submenu") {
        let name = menu.get("label")?.as_str()?.to_owned();
        let items: Vec<MenuItem> = menu.get("items")?.as_array()?.iter().filter_map(menu_item).collect();
        return Some(MenuItem::submenu(Menu::new(name).items(items)));
    }
    let label = item.get("label")?.as_str()?.to_owned();
    let command = command_string(item)?;
    let checked = item.get("checked").and_then(Value::as_bool).unwrap_or(false);
    let disabled = item.get("disabled").and_then(Value::as_bool).unwrap_or(false);
    match item.get("cmd").and_then(Value::as_str) {
        Some("terminal.copy") => Some(MenuItem::os_action(label, ShellAction::new("terminal.copy"), OsAction::Copy)),
        Some("terminal.paste") => Some(MenuItem::os_action(label, ShellAction::new("terminal.paste"), OsAction::Paste)),
        _ => Some(MenuItem::Action {
            name: label.into(),
            action: Box::new(ShellAction::new(command)),
            os_action: None,
            checked,
            disabled,
        }),
    }
}

/// The native OHOS menu, built from the same model as the app-menu popup.
pub(crate) fn menus(layouts: &[String], shown: Option<&str>) -> Vec<Menu> {
    model(layouts, shown)
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|section| {
            let name = section.get("label")?.as_str()?.to_owned();
            let items: Vec<MenuItem> = section.get("items")?.as_array()?.iter().filter_map(menu_item).collect();
            Some(Menu::new(name).items(items))
        })
        .collect()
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

#[cfg(test)]
mod tests {
    use super::*;

    fn find<'a>(mut items: impl Iterator<Item = &'a Value>, cmd: &str) -> Option<&'a Value> {
        items.find_map(|item| {
            if item.get("cmd").and_then(Value::as_str) == Some(cmd) {
                return Some(item);
            }
            if let Some(sub) = item.get("submenu").and_then(|s| s.get("items")).and_then(Value::as_array) {
                return find(sub.iter(), cmd);
            }
            None
        })
    }

    #[test]
    fn model_items_all_run_known_commands() {
        let model = model_with(&["main".into(), "terminals".into()], Some("main"), &MenuState::default());
        fn check(items: &[Value]) {
            for item in items {
                if item.get("separator").and_then(Value::as_bool) == Some(true) {
                    continue;
                }
                if let Some(sub) = item.get("submenu") {
                    check(sub.get("items").and_then(Value::as_array).unwrap());
                    continue;
                }
                let label = item.get("label").and_then(Value::as_str).unwrap();
                let command = command_string(item).unwrap();
                let (name, value) = command.split_once(':').map_or((command.as_str(), None), |(n, v)| (n, Some(v)));
                let found = crate::commands::find(name).unwrap_or_else(|| panic!("{label}: no command {name:?}"));
                if let Some(value) = value {
                    assert!(!crate::commands::shorthand(found, value).is_null(), "{label}: {name} takes no {value:?}");
                }
            }
        }
        for section in model.as_array().unwrap() {
            check(section.get("items").and_then(Value::as_array).unwrap());
        }
    }

    #[test]
    fn model_carries_checked_and_disabled_state() {
        let state = MenuState {
            maximized: true,
            fullscreen: true,
            sidebar_hidden: Some(true),
            zoomed: Some(true),
            focused_pane: true,
            tabs: 1,
            spaces: 1,
            agents: 1,
        };
        let model = model_with(&["main".into(), "terminals".into()], Some("main"), &state);
        let sections: Vec<&Value> = model.as_array().unwrap().iter().collect();
        let view = sections.iter().find(|s| s["id"] == "view").unwrap();
        let items = view["items"].as_array().unwrap();
        let layout = items.iter().find(|i| i.get("submenu").is_some()).unwrap();
        assert_eq!(layout["submenu"]["items"][0]["checked"], true);
        assert_eq!(find(items.iter(), "layout.toggle").unwrap()["checked"], false);
        let zoom = find(items.iter(), "pane.zoom").unwrap();
        assert_eq!(zoom["checked"], true);
        assert!(zoom.get("disabled").is_none());
        assert_eq!(find(items.iter(), "window.fullscreen").unwrap()["checked"], true);
        let window = sections.iter().find(|s| s["id"] == "window").unwrap();
        let items = window["items"].as_array().unwrap();
        assert_eq!(find(items.iter(), "window.maximize").unwrap()["label"], "Restore");
        for cmd in ["tab.next", "tab.prev", "space.next", "space.prev", "agent.next", "agent.prev"] {
            assert_eq!(find(items.iter(), cmd).unwrap()["disabled"], true, "{cmd} needs another target");
        }
    }

    #[test]
    fn native_menus_follow_the_same_model() {
        let layout_names = vec!["main".to_owned(), "terminals".to_owned()];
        let model = model(&layout_names, Some("terminals"));
        let native = menus(&layout_names, Some("terminals"));
        assert_eq!(native.len(), model.as_array().unwrap().len());
        assert_eq!(native[0].name, "Herdr");
        let view = native.iter().find(|m| m.name == "View").unwrap();
        assert!(matches!(view.items.first(), Some(MenuItem::Submenu(_))));
    }
}
