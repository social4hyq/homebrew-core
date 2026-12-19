//! Translates Warp's cross-platform menu model into the OpenHarmony `MenuPlugin`
//! menubar JSON, and dispatches native menu click events back into the app.

#![cfg(target_env = "ohos")]

use openharmony_ability_plugin_menu::MenuItemData;
use warpui_core::actions::StandardAction;
use warpui_core::platform::app::AppCallbackDispatcher;
use warpui_core::platform::menu::{
    CustomMenuItem, ItemTriggeredCallback, MenuBar, MenuItem, MenuItemProperties,
    MenuItemPropertyChanges, UpdateMenuItemCallback,
};
use warpui_core::AppContext;

pub(crate) type MenuBarBuilderFn = Box<dyn FnOnce(&mut AppContext) -> MenuBar>;

pub(crate) fn window_key(id: winit::window::WindowId) -> String {
    if id.into_raw() == 0 {
        "main".to_owned()
    } else {
        id.into_raw().to_string()
    }
}

pub(crate) struct OhosMenuState {
    menus: Vec<OhosMenu>,
    next_id: u64,
}

struct OhosMenu {
    id: String,
    title: String,
    items: Vec<OhosMenuEntry>,
}

enum OhosMenuEntry {
    Custom {
        id: String,
        props: MenuItemProperties,
        callback: ItemTriggeredCallback,
        updater: UpdateMenuItemCallback,
        submenu: Option<Vec<OhosMenuEntry>>,
    },
    Standard {
        id: String,
        action: StandardAction,
        text: String,
        accelerator: Option<String>,
        enabled: bool,
    },
    Separator {
        id: String,
    },
}

impl OhosMenuState {
    pub(crate) fn new(bar: MenuBar) -> Self {
        let mut state = Self {
            menus: Vec::new(),
            next_id: 1,
        };
        for menu in bar.menus {
            let id = state.next_id();
            let items = menu
                .menu_items
                .into_iter()
                .map(|item| build_entry(item, &mut state.next_id))
                .collect();
            state.menus.push(OhosMenu {
                id,
                title: menu.title,
                items,
            });
        }
        state
    }

    fn next_id(&mut self) -> String {
        let id = format!("warp-menu-{}", self.next_id);
        self.next_id += 1;
        id
    }

    /// Re-run every menu item updater so names, shortcuts, enabled state,
    /// checkmarks, and dynamic submenus reflect the current app state.
    pub(crate) fn refresh(&mut self, callbacks: &mut AppCallbackDispatcher) {
        let Self { menus, next_id } = self;
        for menu in menus {
            refresh_entries(&mut menu.items, next_id, callbacks);
        }
    }

    /// Handle a native menu click. Custom items invoke their Warp callback
    /// immediately; standard actions are returned for the platform loop to
    /// execute.
    pub(crate) fn trigger(
        &self,
        id: &str,
        callbacks: &mut AppCallbackDispatcher,
    ) -> Option<StandardAction> {
        let entry = self
            .menus
            .iter()
            .find_map(|menu| find_entry(&menu.items, id))?;
        match entry {
            OhosMenuEntry::Custom { callback, .. } => {
                callbacks.menu_item_triggered(|ctx| callback(ctx));
                None
            }
            OhosMenuEntry::Standard { action, .. } => Some(*action),
            OhosMenuEntry::Separator { .. } => None,
        }
    }

    pub(crate) fn to_json(&self) -> String {
        let items: Vec<MenuItemData> = self.menus.iter().map(menu_to_data).collect();
        match serde_json::to_string(&items) {
            Ok(json) => json,
            Err(error) => {
                log::warn!("OHOS menu serialization failed: {error}");
                "[]".to_owned()
            }
        }
    }
}

fn find_entry<'a>(entries: &'a [OhosMenuEntry], id: &str) -> Option<&'a OhosMenuEntry> {
    for entry in entries {
        match entry {
            OhosMenuEntry::Custom {
                id: entry_id,
                submenu,
                ..
            } => {
                if entry_id == id {
                    return Some(entry);
                }
                if let Some(children) = submenu
                    && let Some(found) = find_entry(children, id)
                {
                    return Some(found);
                }
            }
            OhosMenuEntry::Standard {
                id: entry_id, ..
            } => {
                if entry_id == id {
                    return Some(entry);
                }
            }
            OhosMenuEntry::Separator { id: entry_id } => {
                if entry_id == id {
                    return Some(entry);
                }
            }
        }
    }
    None
}

fn refresh_entries(
    entries: &mut [OhosMenuEntry],
    next_id: &mut u64,
    callbacks: &mut AppCallbackDispatcher,
) {
    for entry in entries {
        if let OhosMenuEntry::Custom {
            props,
            updater,
            submenu,
            ..
        } = entry
        {
            let current_props = props.clone();
            let changes = callbacks.update_menu_item(|ctx| updater(&current_props, ctx));
            let MenuItemPropertyChanges {
                name,
                keystroke,
                disabled,
                checked,
                submenu: new_submenu,
            } = changes;
            if let Some(name) = name {
                props.name = name;
            }
            if let Some(keystroke) = keystroke {
                props.keystroke = keystroke;
            }
            if let Some(disabled) = disabled {
                props.disabled = disabled;
            }
            if let Some(checked) = checked {
                props.checked = checked;
            }
            if let Some(new_submenu) = new_submenu {
                *submenu = new_submenu.map(|items| {
                    items
                        .into_iter()
                        .map(|item| build_entry(item, next_id))
                        .collect()
                });
            }
            if let Some(children) = submenu {
                refresh_entries(children, next_id, callbacks);
            }
        }
    }
}

fn build_entry(item: MenuItem, next_id: &mut u64) -> OhosMenuEntry {
    let take_id = |next_id: &mut u64| {
        let id = format!("warp-menu-{next_id}");
        *next_id += 1;
        id
    };
    match item {
        MenuItem::Custom(custom) => {
            let CustomMenuItem {
                properties,
                callback,
                updater,
                submenu,
            } = custom;
            let id = take_id(next_id);
            let submenu = submenu.map(|items| {
                items
                    .into_iter()
                    .map(|item| build_entry(item, next_id))
                    .collect()
            });
            OhosMenuEntry::Custom {
                id,
                props: properties,
                callback,
                updater,
                submenu,
            }
        }
        MenuItem::Standard(action) => {
            let (text, enabled) = match action {
                StandardAction::Close => ("Close Window", true),
                StandardAction::Hide => ("Hide Warp", true),
                // OpenHarmony has no public API for hiding other applications.
                StandardAction::HideOtherApps => ("Hide Others", false),
                StandardAction::ShowAllApps => ("Show All", true),
                StandardAction::Quit => ("Quit Warp", true),
                StandardAction::Zoom => ("Zoom", true),
                StandardAction::Minimize => ("Minimize", true),
                StandardAction::BringAllToFront => ("Bring All to Front", true),
                StandardAction::ToggleFullScreen => ("Toggle FullScreen", true),
                StandardAction::Paste => ("Paste", true),
            };
            OhosMenuEntry::Standard {
                id: take_id(next_id),
                action,
                text: text.to_owned(),
                accelerator: None,
                enabled,
            }
        }
        MenuItem::Separator => OhosMenuEntry::Separator {
            id: take_id(next_id),
        },
    }
}

fn menu_to_data(menu: &OhosMenu) -> MenuItemData {
    MenuItemData {
        id: menu.id.clone(),
        item_type: "submenu".to_owned(),
        text: Some(menu.title.clone()),
        enabled: Some(true),
        accelerator: None,
        accelerator_display_only: None,
        predefined_type: None,
        checked: None,
        icon: None,
        native_icon: None,
        submenu_items: Some(menu.items.iter().map(entry_to_data).collect()),
        about_metadata: None,
    }
}

fn entry_to_data(entry: &OhosMenuEntry) -> MenuItemData {
    match entry {
        OhosMenuEntry::Separator { id } => MenuItemData {
            id: id.clone(),
            item_type: "separator".to_owned(),
            text: None,
            enabled: Some(false),
            accelerator: None,
            accelerator_display_only: None,
            predefined_type: None,
            checked: None,
            icon: None,
            native_icon: None,
            submenu_items: None,
            about_metadata: None,
        },
        OhosMenuEntry::Standard {
            id,
            text,
            accelerator,
            enabled,
            ..
        } => MenuItemData {
            id: id.clone(),
            item_type: "item".to_owned(),
            text: Some(text.clone()),
            enabled: Some(*enabled),
            accelerator: accelerator.clone(),
            accelerator_display_only: accelerator.as_ref().map(|_| true),
            predefined_type: None,
            checked: None,
            icon: None,
            native_icon: None,
            submenu_items: None,
            about_metadata: None,
        },
        OhosMenuEntry::Custom {
            id,
            props,
            submenu,
            ..
        } => {
            let accelerator = props
                .keystroke
                .as_ref()
                .map(|keystroke| keystroke.displayed_expanded());
            if let Some(children) = submenu {
                MenuItemData {
                    id: id.clone(),
                    item_type: "submenu".to_owned(),
                    text: Some(props.name.clone()),
                    enabled: Some(!props.disabled),
                    accelerator: None,
                    accelerator_display_only: None,
                    predefined_type: None,
                    checked: None,
                    icon: None,
                    native_icon: None,
                    submenu_items: Some(children.iter().map(entry_to_data).collect()),
                    about_metadata: None,
                }
            } else if props.checked {
                MenuItemData {
                    id: id.clone(),
                    item_type: "check".to_owned(),
                    text: Some(props.name.clone()),
                    enabled: Some(!props.disabled),
                    accelerator,
                    accelerator_display_only: Some(true),
                    predefined_type: None,
                    checked: Some(true),
                    icon: None,
                    native_icon: None,
                    submenu_items: None,
                    about_metadata: None,
                }
            } else {
                MenuItemData {
                    id: id.clone(),
                    item_type: "item".to_owned(),
                    text: Some(props.name.clone()),
                    enabled: Some(!props.disabled),
                    accelerator,
                    accelerator_display_only: Some(true),
                    predefined_type: None,
                    checked: None,
                    icon: None,
                    native_icon: None,
                    submenu_items: None,
                    about_metadata: None,
                }
            }
        }
    }
}
