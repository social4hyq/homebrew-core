//! In-app OpenHarmony application menu.
//!
//! The native ArkUI popup menu cannot match Warp's theme, so the compact
//! title-bar menu button renders Warp's own [`Menu`] overlay instead. This
//! module owns the cross-platform `app_menus::menu_bar` model, refreshes its
//! dynamic items, and maps them into WarpUI menu items.

use warp_core::ui::icons;
use warpui::actions::StandardAction;
use warpui::platform::TerminationMode;
use warpui::platform::menu::{
    CustomMenuItem, MenuBar, MenuItem as PlatformMenuItem, MenuItemProperties,
    MenuItemPropertyChanges,
};
use warpui::{AppContext, Entity, ModelContext, SingletonEntity, WindowId};

use crate::menu::{MenuItem as UiMenuItem, MenuItemFields, SubMenu};
use crate::workspace::WorkspaceAction;

#[derive(Clone, Debug)]
pub enum OhosAppMenuAction {
    Custom {
        menu_index: usize,
        path: Vec<usize>,
    },
    Standard(StandardAction),
}

pub struct OhosAppMenuModel {
    menu_bar: Option<MenuBar>,
}

impl OhosAppMenuModel {
    pub fn new() -> Self {
        Self { menu_bar: None }
    }

    fn ensure_menu(&mut self, ctx: &mut AppContext) {
        if self.menu_bar.is_none() {
            self.menu_bar = Some(crate::app_menus::menu_bar(ctx));
        }
    }

    fn refresh(&mut self, ctx: &mut AppContext) {
        self.ensure_menu(ctx);
        let Some(bar) = self.menu_bar.as_mut() else {
            return;
        };
        for menu in &mut bar.menus {
            refresh_items(&mut menu.menu_items, ctx);
        }
    }

    /// Re-runs every item updater and returns the WarpUI menu items for the
    /// root popup (the top-level menu titles as submenus).
    pub fn refresh_and_build_items(
        &mut self,
        ctx: &mut AppContext,
    ) -> Vec<UiMenuItem<WorkspaceAction>> {
        self.refresh(ctx);
        let Some(bar) = self.menu_bar.as_ref() else {
            return Vec::new();
        };
        bar.menus
            .iter()
            .enumerate()
            .map(|(menu_index, menu)| {
                let mut path = Vec::new();
                let children = convert_items(&menu.menu_items, menu_index, &mut path);
                UiMenuItem::Submenu {
                    fields: MenuItemFields::new_submenu(menu.title.clone()),
                    menu: SubMenu::new(children),
                }
            })
            .collect()
    }

    /// Schedules an item action to run after the current view update so menu
    /// callbacks can dispatch custom actions to the focused view.
    pub fn trigger(
        &mut self,
        action: OhosAppMenuAction,
        window_id: WindowId,
        ctx: &mut ModelContext<Self>,
    ) {
        let _ = ctx.spawn(async {}, move |model, _, ctx| {
            model.invoke_now(&action, window_id, ctx);
        });
    }

    fn invoke_now(
        &mut self,
        action: &OhosAppMenuAction,
        window_id: WindowId,
        ctx: &mut ModelContext<Self>,
    ) {
        match action {
            OhosAppMenuAction::Custom { menu_index, path } => {
                let Some(bar) = self.menu_bar.as_ref() else {
                    return;
                };
                let Some(menu) = bar.menus.get(*menu_index) else {
                    return;
                };
                let Some(PlatformMenuItem::Custom(CustomMenuItem { callback, .. })) =
                    find_item(&menu.menu_items, path)
                else {
                    return;
                };
                let app: &mut AppContext = ctx;
                callback(app);
            }
            OhosAppMenuAction::Standard(action) => {
                handle_standard_action(*action, window_id, ctx);
            }
        }
    }
}

impl Entity for OhosAppMenuModel {
    type Event = ();
}

impl SingletonEntity for OhosAppMenuModel {}

fn refresh_items(items: &mut [PlatformMenuItem], ctx: &mut AppContext) {
    for item in items {
        let PlatformMenuItem::Custom(custom) = item else {
            continue;
        };
        let current_props: MenuItemProperties = custom.properties.clone();
        let changes = (custom.updater)(&current_props, ctx);
        let MenuItemPropertyChanges {
            name,
            keystroke,
            disabled,
            checked,
            submenu,
        } = changes;
        if let Some(name) = name {
            custom.properties.name = name;
        }
        if let Some(keystroke) = keystroke {
            custom.properties.keystroke = keystroke;
        }
        if let Some(disabled) = disabled {
            custom.properties.disabled = disabled;
        }
        if let Some(checked) = checked {
            custom.properties.checked = checked;
        }
        if let Some(new_submenu) = submenu {
            custom.submenu = new_submenu;
        }
        if let Some(children) = custom.submenu.as_mut() {
            refresh_items(children, ctx);
        }
    }
}

fn find_item<'a>(items: &'a [PlatformMenuItem], path: &[usize]) -> Option<&'a PlatformMenuItem> {
    let (&index, rest) = path.split_first()?;
    let item = items.get(index)?;
    if rest.is_empty() {
        return Some(item);
    }
    match item {
        PlatformMenuItem::Custom(custom) => custom
            .submenu
            .as_deref()
            .and_then(|children| find_item(children, rest)),
        _ => None,
    }
}

fn convert_items(
    items: &[PlatformMenuItem],
    menu_index: usize,
    path: &mut Vec<usize>,
) -> Vec<UiMenuItem<WorkspaceAction>> {
    // Warp's checkable menus put a check icon on the selected item and indent
    // the rest so labels stay aligned. Menus without any checked item keep the
    // stock Warp/Linux left padding.
    let has_checked = items.iter().any(|item| {
        matches!(
            item,
            PlatformMenuItem::Custom(custom)
                if custom.submenu.is_none() && custom.properties.checked
        )
    });
    items
        .iter()
        .enumerate()
        .map(|(index, item)| {
            path.push(index);
            let converted = convert_item(item, menu_index, path, has_checked);
            path.pop();
            converted
        })
        .collect()
}

fn convert_item(
    item: &PlatformMenuItem,
    menu_index: usize,
    path: &[usize],
    indent_unchecked: bool,
) -> UiMenuItem<WorkspaceAction> {
    match item {
        PlatformMenuItem::Separator => UiMenuItem::Separator,
        PlatformMenuItem::Standard(action) => {
            let (text, enabled) = standard_label(*action);
            let mut fields = MenuItemFields::new(text)
                .with_disabled(!enabled)
                .with_on_select_action(WorkspaceAction::OhosAppMenuAction(
                    OhosAppMenuAction::Standard(*action),
                ));
            if indent_unchecked {
                fields = fields.with_indent();
            }
            UiMenuItem::Item(fields)
        }
        PlatformMenuItem::Custom(custom) => {
            let props = &custom.properties;
            if let Some(children) = custom.submenu.as_ref() {
                let children = convert_items(children, menu_index, &mut path.to_vec());
                let mut fields = MenuItemFields::new_submenu(props.name.clone())
                    .with_disabled(props.disabled);
                if indent_unchecked {
                    fields = fields.with_indent();
                }
                UiMenuItem::Submenu {
                    fields,
                    menu: SubMenu::new(children),
                }
            } else {
                let mut fields = MenuItemFields::new(props.name.clone())
                    .with_disabled(props.disabled)
                    .with_key_shortcut_label(
                        props
                            .keystroke
                            .as_ref()
                            .map(|keystroke| keystroke.displayed_expanded()),
                    );
                if props.checked {
                    fields = fields.with_icon(icons::Icon::Check);
                } else if indent_unchecked {
                    fields = fields.with_indent();
                }
                fields = fields.with_on_select_action(WorkspaceAction::OhosAppMenuAction(
                    OhosAppMenuAction::Custom {
                        menu_index,
                        path: path.to_vec(),
                    },
                ));
                UiMenuItem::Item(fields)
            }
        }
        #[cfg(target_os = "macos")]
        PlatformMenuItem::Services => UiMenuItem::Separator,
    }
}

fn standard_label(action: StandardAction) -> (&'static str, bool) {
    match action {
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
    }
}

fn handle_standard_action(
    action: StandardAction,
    window_id: WindowId,
    ctx: &mut ModelContext<OhosAppMenuModel>,
) {
    let app: &mut AppContext = ctx;
    match action {
        StandardAction::Close => dispatch_root_action(app, window_id, "root_view:close_window"),
        StandardAction::Minimize => {
            dispatch_root_action(app, window_id, "root_view:minimize_window")
        }
        StandardAction::Zoom => {
            dispatch_root_action(app, window_id, "root_view:toggle_maximize_window")
        }
        StandardAction::ToggleFullScreen => {
            dispatch_root_action(app, window_id, "root_view:toggle_fullscreen")
        }
        StandardAction::Quit => app.terminate_app(TerminationMode::Cancellable, None),
        StandardAction::Hide => {
            warpui::platform::ohos::hide_app_to_tray();
        }
        StandardAction::HideOtherApps => {}
        StandardAction::ShowAllApps | StandardAction::BringAllToFront => {
            warpui::platform::ohos::show_app_from_tray();
            let _ = app.windows().activate_app();
        }
        StandardAction::Paste => {
            app.dispatch_standard_action_for_window(window_id, StandardAction::Paste);
        }
    }
}

fn dispatch_root_action(app: &mut AppContext, window_id: WindowId, action: &str) {
    let Some(root_view_id) = app.root_view_id(window_id) else {
        return;
    };
    app.dispatch_action(window_id, &[root_view_id], action, &(), log::Level::Info);
}
