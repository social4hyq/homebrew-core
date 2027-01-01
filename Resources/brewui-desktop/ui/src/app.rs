//! BrewUI GPUI application state and actions.

use crate::commands::{CommandAction, filter_commands, next_command_index};
pub use crate::console::TaskPhase;
use crate::console::{ConsoleHistory, TextSelection};
use crate::desktop::{
    DesktopAppAction, DesktopCompletionRefresh, DesktopTaskStep, bulk_upgrade_eligible,
    desktop_action_refresh, desktop_completion_refresh, filtered_desktop_apps,
    merge_desktop_inventory, merge_sideload_catalogue, next_desktop_steps, sideload_only_catalogue,
    sync_desktop_formula_outdated,
};
use crate::edit::{EditHistory, TextEditState};
use crate::host::{
    self, BrewService, BrewServiceInfo, BrewServiceLog, CataloguePackage, ConfigItem, DesktopApp,
    DesktopState, DoctorFinding, DoctorResult, HostEnv, LivePkg,
};
use crate::l10n;
pub use crate::l10n::LanguagePreference;
use crate::layout::{PanelKind, clamp_width, resized_width};
use crate::save_path::{default_save_path, valid_save_path};
use crate::terminal::{AnsiSpan, TerminalBuffer, prepend_plain_span};
use crate::theme::{self, Palette};
use gpui::*;
use std::time::{Duration, Instant};

const INVENTORY_TTL: Duration = Duration::from_secs(60 * 60);
const DISCOVER_TTL: Duration = Duration::from_secs(60 * 60);
const DOCTOR_REFRESH_INTERVAL: Duration = Duration::from_secs(60 * 60);
const SEARCH_DEBOUNCE: Duration = Duration::from_millis(250);

const FONT_SCALE_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-font-scale";
const CONSOLE_AUTO_EXPAND_PATH: &str =
    "/data/storage/el2/base/haps/entry/files/brewui-console-auto-expand";
const CONSOLE_COLOR_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-console-color";
const CONSOLE_HEIGHT_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-console-height";
const SIDEBAR_WIDTH_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-sidebar-width";
const INSPECTOR_WIDTH_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-inspector-width";
const MIN_FONT_SCALE: f32 = 0.8;
const MAX_FONT_SCALE: f32 = 1.5;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Page {
    Installed,
    Upgrades,
    DesktopApps,
    Discover,
    Services,
    Doctor,
    Configuration,
}

fn bulk_upgrade_job_label(args: &[String]) -> String {
    let dry_run = args.iter().any(|a| a == "--dry-run");
    let kind = if args.iter().any(|a| a == "--cask") {
        "Cask"
    } else {
        "Formula"
    };
    match (dry_run, kind) {
        (true, "Cask") => "预览 Cask 升级".to_string(),
        (true, _) => "预览 Formula 升级".to_string(),
        (false, "Cask") => "升级 Cask".to_string(),
        (false, _) => "升级 Formula".to_string(),
    }
}

impl Page {
    pub fn title(self) -> &'static str {
        match self {
            Page::Installed => l10n::text("已安装", "Installed"),
            Page::Upgrades => l10n::text("升级", "Upgrades"),
            Page::DesktopApps => l10n::text("桌面应用", "Desktop Apps"),
            Page::Discover => l10n::text("发现", "Discover"),
            Page::Services => l10n::text("服务", "Services"),
            Page::Doctor => l10n::text("诊断", "Doctor"),
            Page::Configuration => l10n::text("配置", "Configuration"),
        }
    }

    pub fn subtitle(self) -> &'static str {
        match self {
            Page::Installed => l10n::text(
                "浏览或搜索已安装的软件包",
                "Browse or search your installed packages",
            ),
            Page::Upgrades => l10n::text(
                "查看并升级有新版本的软件包",
                "Review and upgrade outdated packages",
            ),
            Page::DesktopApps => l10n::text(
                "浏览侧载下载并管理调试签名安装的 OHOS 桌面应用",
                "Browse sideload downloads and manage debug-signed OHOS desktop apps",
            ),
            Page::Discover => l10n::text(
                "浏览并搜索 Harmonybrew 软件包",
                "Browse and search Harmonybrew packages",
            ),
            Page::Services => l10n::text("查看你的 Homebrew 服务", "View your Homebrew services"),
            Page::Doctor => l10n::text(
                "检查 Homebrew 安装是否存在问题",
                "Check your Homebrew installation for problems",
            ),
            Page::Configuration => l10n::text(
                "Homebrew 环境与诊断信息",
                "Homebrew environment & diagnostics",
            ),
        }
    }

    pub fn search_placeholder(self) -> Option<&'static str> {
        match self {
            Page::Installed => Some(l10n::text(
                "搜索已安装的软件包",
                "Search installed packages",
            )),
            Page::Upgrades => Some(l10n::text("搜索可用升级", "Search available upgrades")),
            Page::Discover => Some(l10n::text(
                "搜索 Harmonybrew 软件包",
                "Search Harmonybrew packages",
            )),
            Page::DesktopApps => Some(l10n::text(
                "搜索桌面应用…",
                "Search desktop apps…",
            )),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum ThemeMode {
    System,
    Light,
    Dark,
}

impl ThemeMode {
    fn as_str(self) -> &'static str {
        match self {
            ThemeMode::System => "system",
            ThemeMode::Light => "light",
            ThemeMode::Dark => "dark",
        }
    }
    fn from_str(text: &str) -> Self {
        match text.trim() {
            "light" => ThemeMode::Light,
            "system" => ThemeMode::System,
            _ => ThemeMode::Dark,
        }
    }
    pub fn label(self) -> &'static str {
        match self {
            ThemeMode::System => l10n::text("跟随系统", "System"),
            ThemeMode::Light => l10n::text("浅色", "Light"),
            ThemeMode::Dark => l10n::text("深色", "Dark"),
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum SaveKind {
    ConsoleLog,
    Brewfile,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum InputTarget {
    InstalledSearch,
    UpgradesSearch,
    DiscoverSearch,
    DesktopSearch,
    Tap,
    Trust,
    BrewEnv,
    SavePath,
    CommandSearch,
    BrewfilePath,
}

impl InputTarget {
    pub fn all() -> [Self; 10] {
        [
            Self::InstalledSearch,
            Self::UpgradesSearch,
            Self::DiscoverSearch,
            Self::DesktopSearch,
            Self::Tap,
            Self::Trust,
            Self::BrewEnv,
            Self::SavePath,
            Self::CommandSearch,
            Self::BrewfilePath,
        ]
    }

    pub(crate) fn index(self) -> usize {
        match self {
            InputTarget::InstalledSearch => 0,
            InputTarget::UpgradesSearch => 1,
            InputTarget::DiscoverSearch => 2,
            InputTarget::DesktopSearch => 3,
            InputTarget::Tap => 4,
            InputTarget::Trust => 5,
            InputTarget::BrewEnv => 6,
            InputTarget::SavePath => 7,
            InputTarget::CommandSearch => 8,
            InputTarget::BrewfilePath => 9,
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
pub enum AfterJob {
    None,
    Inventory,
    Services,
    Doctor,
    Config,
    ConfigTaps,
    InventoryAndTaps,
    UpgradeRemainingCasks,
    SelfUpgradeSecond,
    DesktopCatalogue,
    DesktopAppDone {
        id: String,
        action: DesktopAppAction,
    },
    DesktopSequence {
        id: String,
        steps: Vec<DesktopTaskStep>,
        completed: DesktopTaskStep,
        formula_changed: bool,
    },
    ServiceAction {
        name: String,
        action: String,
    },
    PackagePin {
        key: String,
        pinned: bool,
    },
}

fn service_status_from_info(status: &str) -> Option<&'static str> {
    let status = status.trim().to_ascii_lowercase();
    if status.is_empty() {
        None
    } else if status.starts_with("started") {
        Some("started")
    } else if status.contains("error") || status.starts_with("failed") {
        Some("error")
    } else if status.contains("not-found") || status.contains("missing") {
        Some("not-found")
    } else {
        Some("stopped")
    }
}

pub struct ConsoleResize {
    pub start_y: f32,
    pub start_height: f32,
}

pub struct PanelResize {
    pub panel: PanelKind,
    pub start_x: f32,
    pub start_width: f32,
}

macro_rules! ui_menu_actions {
    ($(($variant:ident, $ty:ident, $key:expr)),* $(,)?) => {
        $(actions!(brewui, [$ty]);)*
        #[derive(Clone, Copy, PartialEq, Eq, Debug)]
        pub enum UiMenuAction {
            $($variant),*
        }

        impl UiMenuAction {
            pub fn all() -> &'static [Self] {
                &[$(Self::$variant),*]
            }

            fn to_menu_item(self, label: String, checked: bool, disabled: bool) -> MenuItem {
                match self {
                    $(Self::$variant => MenuItem::action(label, $ty).checked(checked).disabled(disabled)),*
                }
            }

            fn key_binding(self) -> Option<KeyBinding> {
                match self {
                    $(Self::$variant => {
                        let key: Option<&'static str> = $key;
                        key.map(|key| KeyBinding::new(key, $ty, None))
                    }),*
                }
            }
        }
    };
}

ui_menu_actions! {
    (GoInstalled, ActGoInstalled, Some("ctrl-1")),
    (GoUpgrades, ActGoUpgrades, Some("ctrl-2")),
    (GoDiscover, ActGoDiscover, Some("ctrl-3")),
    (GoDesktopApps, ActGoDesktopApps, Some("ctrl-4")),
    (GoServices, ActGoServices, Some("ctrl-5")),
    (GoDoctor, ActGoDoctor, Some("ctrl-6")),
    (GoConfig, ActGoConfig, Some("ctrl-7")),
    (Refresh, ActRefresh, Some("ctrl-r")),
    (UpgradeAll, ActUpgradeAll, Some("ctrl-shift-u")),
    (Find, ActFind, Some("ctrl-f")),
    (SelectAll, ActSelectAll, Some("ctrl-a")),
    (Copy, ActCopy, Some("ctrl-c")),
    (Cut, ActCut, Some("ctrl-x")),
    (Paste, ActPaste, Some("ctrl-v")),
    (Undo, ActUndo, Some("ctrl-z")),
    (Redo, ActRedo, Some("ctrl-shift-z")),
    (ToggleConsole, ActToggleConsole, Some("ctrl-`")),
    (AutoExpandConsole, ActAutoExpandConsole, None),
    (FontBigger, ActFontBigger, Some("ctrl-=")),
    (FontSmaller, ActFontSmaller, Some("ctrl--")),
    (FontReset, ActFontReset, Some("ctrl-0")),
    (SaveBrewfile, ActSaveBrewfile, None),
    (ImportBrewfile, ActImportBrewfile, None),
    (SaveConsole, ActSaveConsole, Some("ctrl-s")),
    (CleanupSheet, ActCleanupSheet, None),
    (CancelTask, ActCancelTask, None),
    (Documentation, ActDocumentation, None),
    (Feedback, ActFeedback, None),
    (Shortcuts, ActShortcuts, None),
    (CommandPalette, ActCommandPalette, Some("ctrl-k")),
}

impl From<CommandAction> for UiMenuAction {
    fn from(action: CommandAction) -> Self {
        match action {
            CommandAction::GoInstalled => Self::GoInstalled,
            CommandAction::GoUpgrades => Self::GoUpgrades,
            CommandAction::GoDiscover => Self::GoDiscover,
            CommandAction::GoDesktopApps => Self::GoDesktopApps,
            CommandAction::GoServices => Self::GoServices,
            CommandAction::GoDoctor => Self::GoDoctor,
            CommandAction::GoConfig => Self::GoConfig,
            CommandAction::Refresh => Self::Refresh,
            CommandAction::UpgradeAll => Self::UpgradeAll,
            CommandAction::Find => Self::Find,
            CommandAction::SelectAll => Self::SelectAll,
            CommandAction::Copy => Self::Copy,
            CommandAction::Cut => Self::Cut,
            CommandAction::Paste => Self::Paste,
            CommandAction::Undo => Self::Undo,
            CommandAction::Redo => Self::Redo,
            CommandAction::Console => Self::ToggleConsole,
            CommandAction::AutoExpandConsole => Self::AutoExpandConsole,
            CommandAction::FontBigger => Self::FontBigger,
            CommandAction::FontSmaller => Self::FontSmaller,
            CommandAction::FontReset => Self::FontReset,
            CommandAction::Brewfile => Self::SaveBrewfile,
            CommandAction::ImportBrewfile => Self::ImportBrewfile,
            CommandAction::SaveConsole => Self::SaveConsole,
            CommandAction::CleanupPreview => Self::CleanupSheet,
            CommandAction::CancelTask => Self::CancelTask,
            CommandAction::Documentation => Self::Documentation,
            CommandAction::Feedback => Self::Feedback,
            CommandAction::Shortcuts => Self::Shortcuts,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum GpuiMenuEntry {
    Separator,
    Item {
        action: UiMenuAction,
        label: &'static str,
        shortcut: &'static str,
        checked: bool,
        disabled: bool,
    },
}

pub struct BrewUi {
    pub env: Option<HostEnv>,
    pub env_error: String,
    pub host_connected: bool,
    pub started: bool,
    pub page: Page,
    pub theme_mode: ThemeMode,
    pub font_scale: f32,
    pub sidebar_width: f32,
    pub inspector_width: f32,
    pub panel_resize: Option<PanelResize>,

    pub packages: Vec<LivePkg>,
    pub inventory_loaded: bool,
    pub inventory_loading: bool,
    pub inventory_error: Option<String>,
    pub inventory_fetched_at: Option<Instant>,
    pub inventory_refresh_pending: Option<bool>,
    inventory_exact_loaded: bool,
    discover_preload_scheduled: bool,
    pub installed_query: String,
    pub upgrades_query: String,
    pub installed_selected: String,
    pub upgrades_selected: String,
    pub installed_sort: usize,
    pub installed_scope: usize,
    pub upgrades_scope: usize,
    pub hide_dependencies: bool,
    pub installed_scroll: UniformListScrollHandle,
    pub pending_uninstall: String,
    pub uninstall_blocked: String,
    pub pending_upgrade_plans: std::collections::VecDeque<Vec<String>>,
    pub pending_upgrade_dry_run: bool,

    pub discover_kind: String,
    pub discover_query: String,
    pub discover_packages: Vec<CataloguePackage>,
    pub discover_loaded: bool,
    pub discover_loading: bool,
    pub discover_error: String,
    pub discover_selected: String,
    pub discover_fetched_at: Option<Instant>,
    pub discover_applied_query: String,
    pub discover_search_generation: u64,

    pub desktop_apps: Vec<DesktopApp>,
    pub desktop_loaded: bool,
    pub desktop_loading: bool,
    pub desktop_state_loading: bool,
    pub desktop_error: String,
    pub desktop_catalogue_error: String,
    pub desktop_selected: String,
    pub desktop_query: String,
    pub desktop_scope: usize,
    pub desktop_category: usize,
    pub desktop_sort: usize,
    pub pending_desktop_uninstall: String,
    pub desktop_diagnosis: String,
    pub desktop_diagnosis_target: String,

    pub services: Vec<BrewService>,
    pub services_loaded: bool,
    pub services_loading: bool,
    pub services_error: String,
    pub services_action_error: String,
    pub services_filter: usize,
    pub services_selected: String,
    pub service_info: Option<BrewServiceInfo>,
    pub service_log: Option<BrewServiceLog>,
    pub service_detail_loading: bool,

    pub doctor: Option<DoctorResult>,
    pub doctor_loaded: bool,
    pub doctor_loading: bool,
    pub doctor_refreshed_at: Option<Instant>,
    pub doctor_raw: String,
    pub doctor_error: String,
    pub doctor_selected: usize,

    pub config: Vec<ConfigItem>,
    pub config_loaded: bool,
    pub config_loading: bool,
    pub config_stale: bool,
    pub config_error: String,
    pub taps: Vec<String>,
    pub taps_loaded: bool,
    pub taps_loading: bool,
    pub tap_input: String,
    pub trust_input: String,
    pub brew_env_path: String,
    pub brew_env_content: String,
    pub brew_env_status: String,
    pub brew_env_saving: bool,
    pub brew_env_loading: bool,
    pub brew_env_stale: bool,
    pub config_section: usize,

    pub console_text: String,
    pub console_spans: Vec<AnsiSpan>,
    pub console_history: ConsoleHistory,
    pub console_expanded: bool,
    pub console_auto_expand: bool,
    pub console_color: bool,
    pub copied_command_id: Option<String>,
    pub console_scroll: ScrollHandle,
    pub console_focus: FocusHandle,
    pub console_selection_anchor: Option<usize>,
    pub console_selection: Option<TextSelection>,
    pub console_exporting: bool,
    pub console_height: f32,
    pub console_resize: Option<ConsoleResize>,
    pub task_phase: TaskPhase,
    pub task_label: String,
    pub write_job: Option<String>,

    pub dismissed_upgrade: String,
    pub notice: String,
    pub command_palette_open: bool,
    pub command_palette_shortcuts: bool,
    pub command_palette_index: usize,
    pub command_palette_focus: FocusHandle,
    pub command_palette_previous_focus: Option<FocusHandle>,
    pub command_search_focus: FocusHandle,
    pub command_query: String,
    pub menu_signature: String,
    pub open_menu: Option<usize>,
    pub root_focus: FocusHandle,

    pub window_bounds_observer: Option<Subscription>,
    pub activation_observer: Option<Subscription>,
    pub window_save_task: Option<Task<()>>,
    pub last_saved_bounds: Option<SavedWindow>,
    pub titlebar_drag_from: Option<Point<Pixels>>,
    pub installed_search_focus: FocusHandle,
    pub upgrades_search_focus: FocusHandle,
    pub discover_search_focus: FocusHandle,
    pub desktop_search_focus: FocusHandle,
    pub tap_focus: FocusHandle,
    pub trust_focus: FocusHandle,
    pub env_focus: FocusHandle,
    pub save_dialog: Option<SaveKind>,
    pub save_path: String,
    pub save_error: String,
    pub save_focus: FocusHandle,
    pub brewfile_focus: FocusHandle,
    pub import_dialog_open: bool,
    pub brewfile_path: String,
    pub brewfile_error: String,
    pub cleanup_sheet_open: bool,
    pub cleanup_prune_all: bool,
    pub cleanup_preview_output: String,
    pub cleanup_preview_loading: bool,
    pub cleanup_preview_error: String,
    pub cleanup_preview_generation: u64,
    pub input_edits: [TextEditState; 10],
    pub input_undo: [EditHistory; 10],
    pub input_drag: Option<InputTarget>,
}

impl BrewUi {
    pub fn new(cx: &mut Context<Self>) -> Self {
        l10n::initialize();
        let theme_mode =
            std::fs::read_to_string("/data/storage/el2/base/haps/entry/files/brewui-theme")
                .ok()
                .map(|text| ThemeMode::from_str(&text))
                .unwrap_or(ThemeMode::System);
        let font_scale = std::fs::read_to_string(FONT_SCALE_PATH)
            .ok()
            .and_then(|text| text.trim().parse::<f32>().ok())
            .filter(|scale| scale.is_finite())
            .unwrap_or(1.0)
            .clamp(MIN_FONT_SCALE, MAX_FONT_SCALE);
        let console_auto_expand = std::fs::read_to_string(CONSOLE_AUTO_EXPAND_PATH)
            .map(|text| !matches!(text.trim(), "0" | "false" | "off"))
            .unwrap_or(true);
        let console_color = std::fs::read_to_string(CONSOLE_COLOR_PATH)
            .map(|text| matches!(text.trim(), "1" | "true" | "on"))
            .unwrap_or(true);
        let console_height = std::fs::read_to_string(CONSOLE_HEIGHT_PATH)
            .ok()
            .and_then(|text| text.trim().parse::<f32>().ok())
            .filter(|height| height.is_finite())
            .unwrap_or(theme::CONSOLE_OUTPUT_HEIGHT)
            .clamp(160.0, 500.0);
        let ui = Self {
            env: None,
            env_error: String::new(),
            host_connected: false,
            started: false,
            page: Page::Installed,
            theme_mode,
            font_scale,
            sidebar_width: read_panel_width(
                SIDEBAR_WIDTH_PATH,
                theme::SIDEBAR_WIDTH,
                PanelKind::Sidebar,
            ),
            inspector_width: read_panel_width(
                INSPECTOR_WIDTH_PATH,
                theme::INSPECTOR_WIDTH,
                PanelKind::Inspector,
            ),
            panel_resize: None,
            packages: Vec::new(),
            inventory_loaded: false,
            inventory_loading: false,
            inventory_error: None,
            inventory_fetched_at: None,
            inventory_refresh_pending: None,
            inventory_exact_loaded: false,
            discover_preload_scheduled: false,
            installed_query: String::new(),
            upgrades_query: String::new(),
            installed_selected: String::new(),
            upgrades_selected: String::new(),
            installed_sort: 0,
            installed_scope: 0,
            upgrades_scope: 0,
            hide_dependencies: false,
            installed_scroll: UniformListScrollHandle::new(),
            pending_uninstall: String::new(),
            uninstall_blocked: String::new(),
            pending_upgrade_plans: std::collections::VecDeque::new(),
            pending_upgrade_dry_run: false,
            discover_kind: "all".to_string(),
            discover_query: String::new(),
            discover_packages: Vec::new(),
            discover_loaded: false,
            discover_loading: false,
            discover_error: String::new(),
            discover_selected: String::new(),
            discover_fetched_at: None,
            discover_applied_query: String::new(),
            discover_search_generation: 0,
            desktop_apps: Vec::new(),
            desktop_loaded: false,
            desktop_loading: false,
            desktop_state_loading: false,
            desktop_error: String::new(),
            desktop_catalogue_error: String::new(),
            desktop_selected: String::new(),
            desktop_query: String::new(),
            desktop_scope: 0,
            desktop_category: 0,
            desktop_sort: 0,
            pending_desktop_uninstall: String::new(),
            desktop_diagnosis: String::new(),
            desktop_diagnosis_target: String::new(),
            services: Vec::new(),
            services_loaded: false,
            services_loading: false,
            services_error: String::new(),
            services_action_error: String::new(),
            services_filter: 0,
            services_selected: String::new(),
            service_info: None,
            service_log: None,
            service_detail_loading: false,
            doctor: None,
            doctor_loaded: false,
            doctor_loading: false,
            doctor_refreshed_at: None,
            doctor_raw: String::new(),
            doctor_error: String::new(),
            doctor_selected: 0,
            config: Vec::new(),
            config_loaded: false,
            config_loading: false,
            config_stale: false,
            config_error: String::new(),
            taps: Vec::new(),
            taps_loaded: false,
            taps_loading: false,
            tap_input: String::new(),
            trust_input: String::new(),
            brew_env_path: String::new(),
            brew_env_content: String::new(),
            brew_env_status: String::new(),
            brew_env_saving: false,
            brew_env_loading: false,
            brew_env_stale: false,
            config_section: 0,
            console_text: l10n::text(
                "$ brew …\n→ 正在连接执行端…",
                "$ brew …\n→ Connecting to host…",
            )
            .to_string(),
            console_spans: Vec::new(),
            console_history: ConsoleHistory::default(),
            console_expanded: false,
            console_auto_expand,
            console_color,
            copied_command_id: None,
            console_scroll: ScrollHandle::new(),
            console_focus: cx.focus_handle(),
            console_selection_anchor: None,
            console_selection: None,
            console_exporting: false,
            console_height,
            console_resize: None,
            task_phase: TaskPhase::Idle,
            task_label: String::new(),
            write_job: None,
            dismissed_upgrade: String::new(),
            notice: String::new(),
            command_palette_open: false,
            command_palette_shortcuts: false,
            command_palette_index: 0,
            command_palette_focus: cx.focus_handle(),
            command_palette_previous_focus: None,
            command_search_focus: cx.focus_handle(),
            command_query: String::new(),
            menu_signature: String::new(),
            open_menu: None,
            root_focus: cx.focus_handle(),
            window_bounds_observer: None,
            activation_observer: None,
            window_save_task: None,
            last_saved_bounds: None,
            titlebar_drag_from: None,
            installed_search_focus: cx.focus_handle(),
            upgrades_search_focus: cx.focus_handle(),
            discover_search_focus: cx.focus_handle(),
            desktop_search_focus: cx.focus_handle(),
            tap_focus: cx.focus_handle(),
            trust_focus: cx.focus_handle(),
            env_focus: cx.focus_handle(),
            save_dialog: None,
            save_path: String::new(),
            save_error: String::new(),
            save_focus: cx.focus_handle(),
            brewfile_focus: cx.focus_handle(),
            import_dialog_open: false,
            brewfile_path: String::new(),
            brewfile_error: String::new(),
            cleanup_sheet_open: false,
            cleanup_prune_all: false,
            cleanup_preview_output: String::new(),
            cleanup_preview_loading: false,
            cleanup_preview_error: String::new(),
            cleanup_preview_generation: 0,
            input_edits: [TextEditState::default(); 10],
            input_undo: std::array::from_fn(|_| EditHistory::default()),
            input_drag: None,
        };
        cx.bind_keys(
            UiMenuAction::all()
                .iter()
                .filter_map(|action| action.key_binding()),
        );
        ui
    }

    pub fn palette(&self, window: &Window) -> Palette {
        let is_dark = match self.theme_mode {
            ThemeMode::Light => false,
            ThemeMode::Dark => true,
            ThemeMode::System => matches!(
                window.appearance(),
                WindowAppearance::Dark | WindowAppearance::VibrantDark
            ),
        };
        if is_dark {
            theme::dark()
        } else {
            theme::light()
        }
    }

    pub fn on_titlebar_mouse_down(
        &mut self,
        event: &MouseDownEvent,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if event.click_count == 2 {
            self.titlebar_drag_from = None;
            window.zoom_window();
            window.prevent_default();
            cx.stop_propagation();
        } else {
            self.titlebar_drag_from = Some(event.position);
        }
    }

    pub fn drag_titlebar(&mut self, event: &MouseMoveEvent, window: &mut Window) {
        let Some(from) = self.titlebar_drag_from else {
            return;
        };
        if event.pressed_button != Some(MouseButton::Left) {
            self.titlebar_drag_from = None;
            return;
        }
        let delta = event.position - from;
        if delta.x.abs() > px(4.0) || delta.y.abs() > px(4.0) {
            self.titlebar_drag_from = None;
            window.start_window_move();
        }
    }

    pub fn observe_window_bounds(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.window_bounds_observer.is_some() {
            return;
        }
        self.window_bounds_observer = Some(cx.observe_window_bounds(window, |this, window, cx| {
            let Some(saved) = capture_window_bounds(window) else {
                return;
            };
            if this.last_saved_bounds == Some(saved.clone()) {
                return;
            }
            this.last_saved_bounds = Some(saved.clone());
            let executor = cx.background_executor().clone();
            this.window_save_task = Some(cx.background_executor().spawn(async move {
                executor.timer(Duration::from_millis(350)).await;
                write_window_bounds(&saved);
            }));
        }));
    }

    pub fn observe_app_lifecycle(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.activation_observer.is_some() {
            return;
        }
        self.activation_observer =
            Some(cx.observe_window_activation(window, |this, window, cx| {
                if window.is_window_active() {
                    this.on_app_foreground(window, cx);
                }
            }));
    }

    fn on_app_foreground(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        // Match official BrewUI's background -> active invalidation: brew config and
        // brew.env are revalidated on the next visit; a visible Services tab re-reads
        // immediately because services can be started or stopped outside the app.
        self.config_stale = true;
        self.brew_env_stale = true;
        if self.host_connected && self.page == Page::Services {
            self.refresh_services(window, cx);
        }
        cx.notify();
    }

    pub fn startup(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.started {
            return;
        }
        self.started = true;
        self.load_local_inventory(window, cx);
        self.schedule_discover_preload(window, cx);
        cx.spawn_in(window, async move |this, cx| {
            let env_result = cx
                .background_executor()
                .spawn(async { HostEnv::load() })
                .await;
            let ready = match &env_result {
                Ok(env) => {
                    let env = env.clone();
                    cx.background_executor()
                        .spawn(async move { host::wait_for_host(&env) })
                        .await
                        .is_ok()
                }
                Err(_) => false,
            };
            let _ = this.update_in(cx, |this, window, cx| {
                match env_result {
                    Ok(env) => {
                        this.env = Some(env);
                        this.env_error.clear();
                        this.host_connected = ready;
                        if !ready {
                            this.console_text =
                                "✕ 无法连接 BrewUI 执行端（127.0.0.1:19877）。".to_string();
                        }
                    }
                    Err(error) => {
                        this.env_error = error.clone();
                        this.console_text = format!("✕ {error}");
                    }
                }
                cx.notify();
                if this.host_connected {
                    this.reconcile_inventory_exact(false, window, cx);
                }
            });
        })
        .detach();
    }

    fn load_local_inventory(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let started_at = Instant::now();
        cx.spawn_in(window, async move |this, cx| {
            let env = match cx.background_executor().spawn(async { HostEnv::load() }).await {
                Ok(env) => env,
                Err(_) => return,
            };
            let snapshot_dir = env.cache_dir.clone();
            let snapshot = cx
                .background_executor()
                .spawn(async move { host::load_inventory_snapshot(&snapshot_dir) })
                .await;
            if let Some(packages) = snapshot {
                let elapsed = started_at.elapsed().as_millis();
                let _ = this.update_in(cx, |this, _window, cx| {
                    if this.packages.is_empty() && !this.inventory_exact_loaded {
                        this.packages = packages;
                        this.inventory_loaded = true;
                        this.inventory_error = None;
                        this.inventory_fetched_at = Some(Instant::now());
                        this.sync_desktop_formula_flags();
                        this.ensure_selection();
                        this.console_text = format!(
                            "✓ 缓存快照已显示 {} 个软件包（{} ms），正在本地校验…",
                            this.packages.len(),
                            elapsed
                        );
                        cx.notify();
                    }
                });
            }

            let scan_home = env.home.clone();
            let scan_prefix = env.prefix.clone();
            let (scanned, scan_ms) = cx
                .background_executor()
                .spawn(async move {
                    let started = Instant::now();
                    let items = crate::inventory::scan_installed(&scan_home, &scan_prefix);
                    (items, started.elapsed().as_millis())
                })
                .await;
            if scanned.is_empty() {
                return;
            }
            let live: Vec<LivePkg> = scanned.into_iter().map(LivePkg::from).collect();
            let live_for_save = live.clone();
            let cache_dir = env.cache_dir.clone();
            let total_ms = started_at.elapsed().as_millis();
            let _ = this.update_in(cx, |this, _window, cx| {
                if !this.inventory_exact_loaded {
                    this.packages = live;
                    this.inventory_loaded = true;
                    this.inventory_loading = false;
                    this.inventory_error = None;
                    this.inventory_fetched_at = Some(Instant::now());
                    this.sync_desktop_formula_flags();
                    this.ensure_selection();
                    if this.task_phase == TaskPhase::Idle {
                        this.console_text = format!(
                            "✓ 本地清单已显示 {} 个软件包（扫描 {} ms，启动后 {} ms）",
                            this.packages.len(),
                            scan_ms,
                            total_ms
                        );
                    }
                    cx.notify();
                }
            });
            cx.background_executor()
                .spawn(async move { host::save_inventory_snapshot(&cache_dir, &live_for_save) })
                .await;
        })
        .detach();
    }

    fn schedule_discover_preload(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.discover_preload_scheduled {
            return;
        }
        self.discover_preload_scheduled = true;
        cx.spawn_in(window, async move |this, cx| {
            cx.background_executor()
                .timer(Duration::from_millis(1500))
                .await;
            let _ = this.update_in(cx, |this, window, cx| {
                if !this.discover_loaded && !this.discover_loading {
                    this.refresh_discover(false, window, cx);
                }
            });
        })
        .detach();
    }

    fn reconcile_inventory_exact(&mut self, force: bool, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            return;
        };
        if self.inventory_loading {
            return;
        }
        let had_packages = self.inventory_loaded && !self.packages.is_empty();
        let env_for_save = env.clone();
        self.inventory_loading = true;
        cx.notify();
        let env2 = env_for_save.clone();
        cx.spawn_in(window, async move |this, cx| {
            let (result, elapsed_ms) = cx
                .background_executor()
                .spawn(async move {
                    let started = Instant::now();
                    let result = host::fetch_installed_info(&env2, force);
                    (result, started.elapsed().as_millis())
                })
                .await;
            let mut saved_snapshot = None;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.inventory_loading = false;
                match result {
                    Ok(packages) => {
                        this.packages = packages;
                        this.inventory_exact_loaded = true;
                        this.inventory_loaded = true;
                        this.inventory_error = None;
                        this.inventory_fetched_at = Some(Instant::now());
                        this.sync_desktop_formula_flags();
                        this.ensure_selection();
                        if this.task_phase == TaskPhase::Idle {
                            this.console_text = format!(
                                "$ brew info --installed --json=v2\n✓ 已后台校准 {} 个软件包（{} ms）",
                                this.packages.len(),
                                elapsed_ms
                            );
                        }
                        saved_snapshot = Some(this.packages.clone());
                    }
                    Err(error) => {
                        if !had_packages && this.packages.is_empty() {
                            this.inventory_loaded = true;
                            this.inventory_error = Some(error);
                        }
                    }
                }
                cx.notify();
            });
            if let Some(packages) = saved_snapshot {
                let cache_dir = env_for_save.cache_dir.clone();
                cx.background_executor()
                    .spawn(async move { host::save_inventory_snapshot(&cache_dir, &packages) })
                    .await;
            }
        })
        .detach();
    }

    pub fn set_page(&mut self, page: Page, window: &mut Window, cx: &mut Context<Self>) {
        self.page = page;
        self.input_drag = None;
        self.pending_uninstall.clear();
        self.uninstall_blocked.clear();
        self.pending_desktop_uninstall.clear();
        match page {
            Page::Installed => {
                self.ensure_inventory(window, cx);
                let selected = self.installed_selected.clone();
                if !selected.is_empty() {
                    self.scroll_installed_to_key(&selected);
                }
            }
            Page::Upgrades => self.ensure_inventory(window, cx),
            Page::DesktopApps if !self.desktop_loading => self.refresh_desktop_apps(window, cx),
            Page::Discover => self.refresh_discover(false, window, cx),
            Page::Services => self.refresh_services(window, cx),
            Page::Doctor => self.load_doctor(false, window, cx),
            Page::Configuration => {
                self.load_config(false, window, cx);
                if !self.taps_loaded && !self.taps_loading {
                    self.refresh_taps(window, cx);
                }
                if (self.brew_env_path.is_empty() || self.brew_env_stale) && !self.brew_env_loading
                {
                    self.refresh_brew_env(window, cx);
                }
            }
            _ => {}
        }
        cx.notify();
    }

    pub fn set_language(&mut self, preference: LanguagePreference, cx: &mut Context<Self>) {
        l10n::set_preference(preference);
        self.menu_signature.clear();
        cx.notify();
    }

    pub fn change_theme(&mut self, mode: ThemeMode, cx: &mut Context<Self>) {
        self.theme_mode = mode;
        let _ = std::fs::write(
            "/data/storage/el2/base/haps/entry/files/brewui-theme",
            mode.as_str(),
        );
        cx.notify();
    }

    pub fn set_font_scale(&mut self, scale: f32, cx: &mut Context<Self>) {
        let scale = ((scale * 10.0).round() / 10.0).clamp(MIN_FONT_SCALE, MAX_FONT_SCALE);
        self.font_scale = scale;
        let _ = std::fs::write(FONT_SCALE_PATH, format!("{scale:.1}"));
        cx.notify();
    }

    pub fn toggle_console_color(&mut self, cx: &mut Context<Self>) {
        self.console_color = !self.console_color;
        let _ = std::fs::write(
            CONSOLE_COLOR_PATH,
            if self.console_color { "1" } else { "0" },
        );
        cx.notify();
    }

    pub fn toggle_console_auto_expand(&mut self, cx: &mut Context<Self>) {
        self.console_auto_expand = !self.console_auto_expand;
        let _ = std::fs::write(
            CONSOLE_AUTO_EXPAND_PATH,
            if self.console_auto_expand { "1" } else { "0" },
        );
        cx.notify();
    }

    pub fn toggle_console(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.console_expanded = !self.console_expanded;
        self.console_selection_anchor = None;
        if self.console_expanded {
            self.schedule_console_scroll_bottom(window, cx);
        }
        cx.notify();
    }

    pub fn schedule_console_scroll_bottom(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        cx.spawn_in(window, async move |this, cx| {
            cx.background_executor()
                .timer(Duration::from_millis(24))
                .await;
            let _ = this.update_in(cx, |ui, _window, cx| {
                if ui.console_expanded {
                    ui.console_scroll.scroll_to_bottom();
                    cx.notify();
                }
            });
        })
        .detach();
    }

    fn sync_console_output(&mut self) {
        self.console_selection = None;
        self.console_text = self
            .console_history
            .selected()
            .map(|job| job.output.clone())
            .unwrap_or_default();
        self.console_spans = self
            .console_history
            .selected()
            .map(|job| job.spans.clone())
            .unwrap_or_default();
    }

    fn start_console_job(&mut self, id: String, label: String, command: String) {
        self.console_history.start(id, label, command);
        self.sync_console_output();
    }

    fn start_local_console_job(&mut self, label: String, command: String) -> String {
        let id = self.console_history.start_local(label, command);
        self.sync_console_output();
        id
    }

    fn update_console_job(&mut self, id: &str, output: String, phase: TaskPhase) {
        self.console_history.update(id, output, phase);
        if self.console_history.selected == id {
            self.sync_console_output();
        }
    }

    fn update_console_job_with_exit(
        &mut self,
        id: &str,
        output: String,
        phase: TaskPhase,
        exit_code: Option<i64>,
    ) {
        self.console_history
            .update_with_exit(id, output, phase, exit_code);
        if self.console_history.selected == id {
            self.sync_console_output();
        }
    }

    fn update_console_spans(&mut self, id: &str, spans: Vec<AnsiSpan>) {
        self.console_history.update_spans(id, spans);
        if self.console_history.selected == id {
            self.sync_console_output();
        }
    }

    fn set_console_selection(&mut self, anchor: usize, head: usize) {
        self.console_selection = None;
        if self.console_history.selected().is_some() {
            self.console_history.select_text(anchor, head);
        } else {
            self.console_selection = TextSelection::new(anchor, head, &self.console_text);
        }
    }

    pub fn console_selection(&self) -> Option<TextSelection> {
        let selection = if let Some(job) = self.console_history.selected() {
            job.selection
        } else {
            self.console_selection
        };
        selection.and_then(|selection| selection.clamped_to(&self.console_text))
    }

    pub fn start_console_selection(
        &mut self,
        anchor: usize,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        window.focus(&self.console_focus, cx);
        self.console_selection_anchor = Some(anchor);
        self.set_console_selection(anchor, anchor);
        cx.notify();
    }

    pub fn update_console_selection(&mut self, head: usize, cx: &mut Context<Self>) {
        if let Some(anchor) = self.console_selection_anchor {
            self.set_console_selection(anchor, head);
            cx.notify();
        }
    }

    pub fn finish_console_selection(&mut self) {
        self.console_selection_anchor = None;
    }

    pub fn select_all_console(&mut self, cx: &mut Context<Self>) {
        self.console_selection_anchor = None;
        self.set_console_selection(0, self.console_text.len());
        cx.notify();
    }

    pub fn copy_console_selection(&mut self, cx: &mut Context<Self>) {
        let text = self
            .console_selection()
            .and_then(|selection| self.console_text.get(selection.range()))
            .unwrap_or(&self.console_text)
            .to_string();
        if !text.is_empty() {
            self.copy_text(text, cx);
        }
    }

    pub fn select_console_job(&mut self, id: String, cx: &mut Context<Self>) {
        self.console_selection_anchor = None;
        if self.console_history.select(&id).is_some() {
            self.sync_console_output();
            self.console_scroll.set_offset(point(px(0.0), px(0.0)));
            cx.notify();
        }
    }

    pub fn dismiss_console_job(&mut self, id: String, cx: &mut Context<Self>) {
        self.console_history.dismiss(&id);
        self.sync_console_output();
        cx.notify();
    }

    pub fn clear_console(&mut self, cx: &mut Context<Self>) {
        self.console_history.clear_completed();
        if !self.task_phase.is_running() {
            self.task_label.clear();
            self.task_phase = TaskPhase::Idle;
        }
        self.sync_console_output();
        self.console_scroll.set_offset(point(px(0.0), px(0.0)));
        cx.notify();
    }

    pub fn open_save_dialog(
        &mut self,
        kind: SaveKind,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(env) = self.require_env() else {
            return;
        };
        let filename = match kind {
            SaveKind::ConsoleLog => format!(
                "console-{}.log",
                std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .unwrap_or_default()
                    .as_secs()
            ),
            SaveKind::Brewfile => "Brewfile".to_string(),
        };
        self.save_path = default_save_path(&env.home, &filename);
        self.save_error.clear();
        self.save_dialog = Some(kind);
        let mut edit = TextEditState::default();
        edit.click(&self.save_path, self.save_path.len(), false);
        self.input_edits[InputTarget::SavePath.index()] = edit;
        window.focus(&self.save_focus, cx);
        cx.notify();
    }

    pub fn cancel_save_dialog(&mut self, cx: &mut Context<Self>) {
        self.save_dialog = None;
        self.save_error.clear();
        cx.notify();
    }

    pub fn submit_save_dialog(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(kind) = self.save_dialog else {
            return;
        };
        let Some(env) = self.require_env() else {
            return;
        };
        let path = self.save_path.trim().to_string();
        if !valid_save_path(&env.home, &path) {
            self.save_error = l10n::text(
                "请输入用户目录内的绝对文件路径",
                "Enter an absolute file path inside your home folder",
            )
            .to_string();
            window.focus(&self.save_focus, cx);
            cx.notify();
            return;
        }
        self.save_dialog = None;
        self.save_error.clear();
        match kind {
            SaveKind::ConsoleLog => self.export_console_to(&path, window, cx),
            SaveKind::Brewfile => self.prepare_and_export_brewfile(path, window, cx),
        }
    }

    fn prepare_and_export_brewfile(
        &mut self,
        path: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(env) = self.require_env() else {
            return;
        };
        cx.spawn_in(window, async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn({
                    let env = env.clone();
                    let path = path.clone();
                    async move { host::prepare_save_path(&env, &path) }
                })
                .await;
            let _ = this.update_in(cx, |this, window, cx| match result {
                Ok(_) => this.run_write(
                    window,
                    cx,
                    l10n::text("导出 Brewfile", "Export Brewfile").to_string(),
                    vec![
                        "bundle".to_string(),
                        "dump".to_string(),
                        format!("--file={path}"),
                        "--force".to_string(),
                    ],
                    AfterJob::None,
                ),
                Err(error) => {
                    this.notice = format!(
                        "{}: {error}",
                        l10n::text("无法创建保存目录", "Could not create save folder")
                    );
                    cx.notify();
                }
            });
        })
        .detach();
    }

    fn export_console_to(&mut self, path: &str, window: &mut Window, cx: &mut Context<Self>) {
        if self.console_exporting || self.console_text.is_empty() {
            return;
        }
        let Some(env) = self.require_env() else {
            return;
        };
        let label = self
            .console_history
            .selected()
            .map(|job| job.label.clone())
            .unwrap_or_else(|| "console".to_string());
        let output = self.console_text.clone();
        let path = path.to_string();
        self.console_exporting = true;
        self.notice = l10n::text("正在导出…", "Exporting…").to_string();
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { host::export_console(&env, &label, &output, Some(&path)) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.console_exporting = false;
                this.notice = match result {
                    Ok(path) => format!("{}: {path}", l10n::text("已导出到", "Exported to")),
                    Err(error) => format!("{}: {error}", l10n::text("导出失败", "Export failed")),
                };
                cx.notify();
            });
        })
        .detach();
    }

    pub fn start_console_resize(&mut self, position_y: f32, cx: &mut Context<Self>) {
        self.console_resize = Some(ConsoleResize {
            start_y: position_y,
            start_height: self.console_height,
        });
        cx.notify();
    }

    pub fn update_console_resize(&mut self, position_y: f32, cx: &mut Context<Self>) {
        let Some(resize) = &self.console_resize else {
            return;
        };
        self.console_height =
            (resize.start_height + resize.start_y - position_y).clamp(160.0, 500.0);
        cx.notify();
    }

    pub fn finish_console_resize(&mut self, cx: &mut Context<Self>) {
        if self.console_resize.take().is_some() {
            let _ = std::fs::write(CONSOLE_HEIGHT_PATH, format!("{:.0}", self.console_height));
            cx.notify();
        }
    }

    pub fn start_panel_resize(
        &mut self,
        panel: PanelKind,
        position_x: f32,
        cx: &mut Context<Self>,
    ) {
        let start_width = match panel {
            PanelKind::Sidebar => self.sidebar_width,
            PanelKind::Inspector => self.inspector_width,
        };
        self.panel_resize = Some(PanelResize {
            panel,
            start_x: position_x,
            start_width,
        });
        self.notice = match panel {
            PanelKind::Sidebar => l10n::text("正在调整侧栏宽度", "Resizing sidebar").to_string(),
            PanelKind::Inspector => {
                l10n::text("正在调整详情栏宽度", "Resizing inspector").to_string()
            }
        };
        cx.notify();
    }

    pub fn update_panel_resize(&mut self, position_x: f32, cx: &mut Context<Self>) {
        let Some(resize) = &self.panel_resize else {
            return;
        };
        let width = resized_width(resize.panel, resize.start_width, resize.start_x, position_x);
        match resize.panel {
            PanelKind::Sidebar => self.sidebar_width = width,
            PanelKind::Inspector => self.inspector_width = width,
        }
        cx.notify();
    }

    pub fn finish_panel_resize(&mut self, cx: &mut Context<Self>) {
        let Some(resize) = self.panel_resize.take() else {
            return;
        };
        self.notice = l10n::text("布局已保存", "Layout saved").to_string();
        let (path, width) = match resize.panel {
            PanelKind::Sidebar => (SIDEBAR_WIDTH_PATH, self.sidebar_width),
            PanelKind::Inspector => (INSPECTOR_WIDTH_PATH, self.inspector_width),
        };
        let _ = std::fs::write(path, format!("{width:.0}"));
        cx.notify();
    }

    fn scroll_console_if_following(&self) {
        let at_bottom =
            self.console_scroll.offset().y + self.console_scroll.max_offset().y <= px(4.0);
        if at_bottom {
            self.console_scroll.scroll_to_bottom();
        }
    }

    fn require_env(&self) -> Option<HostEnv> {
        self.env.clone()
    }

    /// Cache-first inventory load used when a tab appears or the app starts.
    pub fn ensure_inventory(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.load_inventory(false, false, window, cx);
    }

    /// Reconcile inventory after a mutation; bypasses the cache TTL and keeps
    /// the current list visible while exact data is fetched.
    pub fn refresh_inventory(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.load_inventory(true, false, window, cx);
    }

    /// User-requested refresh (button or Cmd-R): `brew update --quiet` then
    /// `brew info --installed --json=v2`.
    pub fn force_refresh_inventory(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.load_inventory(true, true, window, cx);
    }

    fn load_inventory(
        &mut self,
        force_network: bool,
        user_requested: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(env) = self.require_env() else {
            return;
        };
        if !force_network
            && self.inventory_loaded
            && !self.inventory_loading
            && self
                .inventory_fetched_at
                .is_some_and(|at| at.elapsed() < INVENTORY_TTL)
        {
            return;
        }
        if self.inventory_loading {
            if force_network {
                let pending = self.inventory_refresh_pending.unwrap_or(false) || user_requested;
                self.inventory_refresh_pending = Some(pending);
            }
            return;
        }
        self.inventory_loading = true;
        let cache_dir = env.cache_dir.clone();
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let result = cx
                .background_executor()
                .spawn(async move {
                    // Host brew invocations already set HOMEBREW_NO_AUTO_UPDATE=1,
                    // so spawning update-if-needed only adds a Ruby cold start.
                    if user_requested {
                        let _ = host::run_job_blocking(&env2, &args(&["update", "--quiet"]), |_| {});
                    }
                    host::fetch_installed_info(&env2, force_network)
                })
                .await;
            let mut saved_snapshot = None;
            let _ = this.update_in(cx, |this, window, cx| {
                this.inventory_loading = false;
                match result {
                    Ok(packages) => {
                        this.packages = packages;
                        this.inventory_exact_loaded = true;
                        this.sync_desktop_formula_flags();
                        this.inventory_loaded = true;
                        this.inventory_error = None;
                        this.inventory_fetched_at = Some(Instant::now());
                        this.ensure_selection();
                        if this.task_phase == TaskPhase::Idle {
                            this.console_text = format!(
                                "$ brew info --installed --json=v2\n✓ 已读取 {} 个软件包",
                                this.packages.len()
                            );
                        }
                        saved_snapshot = Some(this.packages.clone());
                    }
                    Err(error) => {
                        this.inventory_loaded = true;
                        if user_requested || this.packages.is_empty() {
                            this.inventory_error = Some(error);
                        }
                    }
                }
                let pending = this.inventory_refresh_pending.take();
                cx.notify();
                if let Some(user_requested) = pending {
                    this.load_inventory(true, user_requested, window, cx);
                }
            });
            if let Some(packages) = saved_snapshot {
                cx.background_executor()
                    .spawn(async move { host::save_inventory_snapshot(&cache_dir, &packages) })
                    .await;
            }
        })
        .detach();
    }

    pub fn refresh_services(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            return;
        };
        if self.services_loading {
            return;
        }
        self.services_loading = true;
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { host::query_services(&env) })
                .await;
            let _ = this.update_in(cx, |this, window, cx| {
                match result {
                    Ok(services) => {
                        this.services = services;
                        this.services_error.clear();
                        let sorted_names: Vec<String> = this
                            .filtered_services()
                            .into_iter()
                            .map(|s| s.name)
                            .collect();
                        if !sorted_names.contains(&this.services_selected) {
                            this.services_selected =
                                sorted_names.first().cloned().unwrap_or_default();
                        }
                        let selected = this.services_selected.clone();
                        if !selected.is_empty() {
                            this.load_service_details(&selected, window, cx);
                        }
                    }
                    Err(error) => this.services_error = error,
                }
                this.services_loaded = true;
                this.services_loading = false;
                cx.notify();
            });
        })
        .detach();
    }

    pub fn load_service_details(
        &mut self,
        name: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(env) = self.require_env() else {
            return;
        };
        let name = name.to_string();
        self.service_detail_loading = true;
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let name2 = name.clone();
            let result = cx
                .background_executor()
                .spawn(async move {
                    let info = host::query_service_info(&env2, &name2).ok();
                    let log = host::query_service_log(&env2, &name2).ok();
                    (info, log)
                })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                if let Some(info) = &result.0
                    && let Some(service) = this.services.iter_mut().find(|s| s.name == name)
                {
                    if let Some(status) = service_status_from_info(&info.status) {
                        service.status = status.to_string();
                    }
                    service.pid = info.pid.trim().parse::<i64>().unwrap_or(0);
                }
                if this.services_selected == name {
                    this.service_info = result.0;
                    this.service_log = result.1;
                    this.service_detail_loading = false;
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn refresh_doctor(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.load_doctor(true, window, cx);
    }

    pub fn load_doctor(
        &mut self,
        force_refresh: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(env) = self.require_env() else {
            return;
        };
        if self.doctor_loading {
            return;
        }
        if !force_refresh
            && self
                .doctor_refreshed_at
                .is_some_and(|at| at.elapsed() < DOCTOR_REFRESH_INTERVAL)
        {
            return;
        }
        self.doctor_loading = true;
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let result = cx
                .background_executor()
                .spawn(async move {
                    host::run_job_blocking(&env2, &args(&["doctor", "--json"]), |_| {})
                })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.doctor_loading = false;
                this.doctor_loaded = true;
                match result {
                    Ok(job) => match host::parse_doctor_json(&job.output) {
                        Ok(result) => {
                            this.doctor_raw = job.output;
                            let len = result.findings.len();
                            this.doctor = Some(result);
                            this.doctor_error.clear();
                            this.doctor_refreshed_at = Some(Instant::now());
                            if this.doctor_selected >= len {
                                this.doctor_selected = 0;
                            }
                        }
                        Err(error) => {
                            let detail = if job.exit_code == Some(0) {
                                error
                            } else {
                                job.output
                                    .trim()
                                    .to_string()
                                    .if_empty("brew doctor 执行失败")
                            };
                            if this.doctor.is_none() {
                                this.doctor_raw = job.output;
                                this.doctor_error = detail;
                            } else {
                                this.doctor_error = detail;
                            }
                        }
                    },
                    Err(error) => {
                        if this.doctor.is_none() {
                            this.doctor_error = error;
                        } else {
                            this.doctor_error = error;
                        }
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn refresh_config(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.load_config(true, window, cx);
    }

    pub fn load_config(
        &mut self,
        force_refresh: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(env) = self.require_env() else {
            return;
        };
        if self.config_loading {
            return;
        }
        if !force_refresh
            && self.config_loaded
            && !self.config_stale
            && self.config_error.is_empty()
        {
            return;
        }
        self.config_loading = true;
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let result = cx
                .background_executor()
                .spawn(async move { host::run_job_blocking(&env2, &args(&["config"]), |_| {}) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.config_loading = false;
                match result {
                    Ok(job) if job.exit_code == Some(0) => {
                        this.config = host::parse_config(&job.output);
                        this.config_loaded = true;
                        this.config_stale = false;
                        this.config_error.clear();
                    }
                    Ok(job) => {
                        this.config_error = job
                            .output
                            .trim()
                            .to_string()
                            .if_empty("找不到 Harmonybrew 或无法读取 brew config。");
                        // Keep the last successful report visible while failing to
                        // revalidate; initial failures stay in the error state.
                    }
                    Err(error) => {
                        this.config_error = error;
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn refresh_taps(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            return;
        };
        if self.taps_loading {
            return;
        }
        self.taps_loading = true;
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let result = cx
                .background_executor()
                .spawn(async move { host::run_job_blocking(&env2, &args(&["tap"]), |_| {}) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.taps_loaded = true;
                this.taps_loading = false;
                if let Ok(job) = result
                    && job.exit_code == Some(0)
                {
                    this.taps = host::parse_taps(&job.output);
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn refresh_desktop_apps(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.load_desktop_apps(false, true, None, window, cx);
    }

    pub fn reload_desktop_apps(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.load_desktop_apps(true, true, None, window, cx);
    }

    fn refresh_desktop_inventory(
        &mut self,
        after_app: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.load_desktop_apps(true, false, after_app, window, cx);
    }

    fn load_desktop_apps(
        &mut self,
        refresh: bool,
        refresh_states: bool,
        after_app: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.desktop_loading {
            return;
        }
        let Some(env) = self.require_env() else {
            return;
        };
        self.desktop_loading = true;
        self.desktop_error.clear();
        self.desktop_catalogue_error.clear();
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let result = cx
                .background_executor()
                .spawn(async move {
                    let mut warnings = Vec::new();
                    let brew_available = env2.brew_available;
                    let (snapshot, debug_catalogue) = if brew_available {
                        let snapshot = match host::query_desktop_apps(&env2) {
                            Ok(snapshot) => snapshot,
                            Err(error) => {
                                warnings.push(format!("本地桌面应用状态：{error}"));
                                host::DesktopSnapshot {
                                    apps: Vec::new(),
                                    formula_ids: Vec::new(),
                                }
                            }
                        };
                        let debug_catalogue =
                            match host::load_desktop_catalogue(&env2, &snapshot.formula_ids, refresh) {
                                Ok(catalogue) => catalogue,
                                Err(error) => {
                                    warnings.push(format!("调试目录：{error}"));
                                    Vec::new()
                                }
                            };
                        (snapshot, debug_catalogue)
                    } else {
                        warnings.push(
                            "未检测到 Harmonybrew：当前为纯侧载应用商店降级视图，仅提供可下载的侧载安装包。".to_string(),
                        );
                        (
                            host::DesktopSnapshot {
                                apps: Vec::new(),
                                formula_ids: Vec::new(),
                            },
                            Vec::new(),
                        )
                    };
                    let sideload_catalogue = match host::load_sideload_catalogue(&env2, refresh) {
                        Ok(catalogue) => catalogue,
                        Err(error) => {
                            warnings.push(format!("侧载目录：{error}"));
                            Vec::new()
                        }
                    };
                    let apps = if brew_available {
                        merge_sideload_catalogue(
                            merge_desktop_inventory(debug_catalogue, snapshot.apps),
                            sideload_catalogue,
                        )
                    } else {
                        sideload_only_catalogue(sideload_catalogue)
                    };
                    let warning = (!warnings.is_empty()).then(|| warnings.join("；"));
                    Ok((apps, warning))
                })
                .await;
            let _ = this.update_in(cx, |this, window, cx| {
                this.desktop_loaded = true;
                this.desktop_loading = false;
                match result {
                    Ok((mut apps, warning)) => {
                        for app in &mut apps {
                            if app.formula_installed
                                && let Some(previous) =
                                    this.desktop_apps.iter().find(|old| old.id == app.id)
                            {
                                app.installed = previous.installed;
                                app.device_version = previous.device_version.clone();
                                app.device_code = previous.device_code;
                                app.running = previous.running;
                                app.state = previous.state.clone();
                                app.reason = previous.reason.clone();
                                app.error_detail = previous.error_detail.clone();
                            }
                        }
                        this.desktop_apps = apps;
                        this.sync_desktop_formula_flags();
                        this.desktop_catalogue_error = warning.unwrap_or_default();
                        this.ensure_selection();
                        let has_installed_debug =
                            this.desktop_apps.iter().any(|app| app.formula_installed);
                        if refresh_states && has_installed_debug {
                            this.refresh_desktop_state(window, cx);
                        } else if let Some(id) = after_app {
                            this.refresh_desktop_app_quiet(id, window, cx);
                        }
                    }
                    Err(error) => this.desktop_error = error,
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn refresh_desktop_state(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.desktop_state_loading {
            return;
        }
        let Some(env) = self.require_env() else {
            return;
        };
        self.desktop_state_loading = true;
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let command = args(&["ohos-app", "state", "--json"]);
            let result = cx
                .background_executor()
                .spawn(async move { host::run_job_blocking(&env2, &command, |_| {}) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.desktop_state_loading = false;
                this.apply_desktop_state_result(result);
                cx.notify();
            });
        })
        .detach();
    }

    fn refresh_desktop_app_quiet(
        &mut self,
        id: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(env) = self.require_env() else {
            return;
        };
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let id2 = id.clone();
            let command = args(&["ohos-app", "state", id2.as_str(), "--json"]);
            let result = cx
                .background_executor()
                .spawn(async move { host::run_job_blocking(&env2, &command, |_| {}) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.apply_desktop_state_result(result);
                cx.notify();
            });
        })
        .detach();
    }

    fn apply_desktop_refresh_plan(
        &mut self,
        id: &str,
        plan: DesktopCompletionRefresh,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if let Some(running) = plan.mark_running
            && let Some(app) = self.desktop_apps.iter_mut().find(|app| app.id == id)
        {
            app.mark_running(running);
        }
        if plan.mark_uninstalled
            && let Some(app) = self.desktop_apps.iter_mut().find(|app| app.id == id)
        {
            app.mark_device_uninstalled();
        }
        if plan.desktop_inventory {
            let after_app = plan.single_app_state.then(|| id.to_string());
            self.refresh_desktop_inventory(after_app, window, cx);
        } else if plan.single_app_state {
            self.refresh_desktop_app_quiet(id.to_string(), window, cx);
        }
        if plan.inventory {
            self.refresh_inventory(window, cx);
        }
    }

    fn apply_desktop_state_result(&mut self, result: Result<host::JobStatus, String>) {
        match result {
            Ok(job) if job.exit_code == Some(0) => match host::parse_desktop_state(&job.output) {
                Ok(states) => {
                    self.merge_desktop_states(&states);
                    self.desktop_error.clear();
                }
                Err(error) => self.desktop_error = format!("设备状态解析失败：{error}"),
            },
            Ok(job) => {
                let detail = job
                    .output
                    .trim()
                    .lines()
                    .last()
                    .unwrap_or("")
                    .trim()
                    .to_string();
                self.desktop_error = if detail.is_empty() {
                    format!("查询设备状态失败（退出码 {}）", job.exit_code.unwrap_or(-1))
                } else {
                    format!("查询设备状态失败：{detail}")
                };
            }
            Err(error) => self.desktop_error = format!("查询设备状态失败：{error}"),
        }
    }

    fn merge_desktop_states(&mut self, states: &[DesktopState]) {
        for state in states {
            if let Some(app) = self.desktop_apps.iter_mut().find(|app| app.id == state.id) {
                app.apply_state(state);
            }
        }
    }

    pub fn refresh_discover(
        &mut self,
        force_refresh: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some(env) = self.require_env() else {
            return;
        };
        if self.discover_loading {
            return;
        }
        if !force_refresh
            && self.discover_loaded
            && self
                .discover_fetched_at
                .is_some_and(|at| at.elapsed() < DISCOVER_TTL)
        {
            return;
        }
        self.discover_loading = true;
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move {
                    let (formula_result, cask_result, download_result) =
                        std::thread::scope(|scope| {
                            let formulae = scope
                                .spawn(|| host::load_catalogue(&env, "formula", force_refresh));
                            let casks =
                                scope.spawn(|| host::load_catalogue(&env, "cask", force_refresh));
                            let downloads =
                                scope.spawn(|| host::load_download_counts(&env, force_refresh));
                            (
                                formulae
                                    .join()
                                    .unwrap_or_else(|_| Err("无法读取 Formula 目录".to_string())),
                                casks
                                    .join()
                                    .unwrap_or_else(|_| Err("无法读取 Cask 目录".to_string())),
                                downloads.join().ok().and_then(Result::ok),
                            )
                        });
                    let mut packages = match (formula_result, cask_result) {
                        (Ok(mut formulae), Ok(casks)) => {
                            formulae.extend(casks);
                            formulae
                        }
                        (Ok(packages), Err(_)) | (Err(_), Ok(packages)) => packages,
                        (Err(error), Err(_)) => return Err(error),
                    };
                    if let Some(counts) = download_result {
                        for package in &mut packages {
                            package.installs_30d = counts
                                .get(&package.name)
                                .or_else(|| counts.get(&package.full_name))
                                .copied()
                                .unwrap_or(0);
                        }
                    }
                    Ok(packages)
                })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.discover_loading = false;
                this.discover_loaded = true;
                match result {
                    Ok(packages) => {
                        this.discover_packages = packages;
                        this.discover_error.clear();
                        this.discover_fetched_at = Some(Instant::now());
                        this.ensure_selection();
                    }
                    Err(error) => {
                        // Keep the last loaded catalogue visible; failures remain
                        // visible and the stale timestamp makes the next visit retry.
                        this.discover_error = error;
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn switch_discover_kind(&mut self, kind: &str, cx: &mut Context<Self>) {
        if self.discover_kind == kind {
            return;
        }
        self.discover_kind = kind.to_string();
        self.discover_selected.clear();
        self.ensure_selection();
        cx.notify();
    }

    pub fn refresh_brew_env(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            return;
        };
        if self.brew_env_loading {
            return;
        }
        self.brew_env_loading = true;
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let result = cx
                .background_executor()
                .spawn(async move { host::query_brew_env(&env2) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                match result {
                    Ok(data) => {
                        this.brew_env_path = data.path;
                        this.brew_env_content = data.content;
                        this.brew_env_status.clear();
                        this.brew_env_stale = false;
                    }
                    Err(_) => {
                        this.brew_env_status = "无法读取 brew.env".to_string();
                        this.brew_env_stale = true;
                    }
                }
                this.brew_env_loading = false;
                cx.notify();
            });
        })
        .detach();
    }

    pub fn save_brew_env(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            return;
        };
        if self.brew_env_saving {
            return;
        }
        let content = self.brew_env_content.clone();
        self.brew_env_saving = true;
        self.brew_env_status = "正在保存…".to_string();
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let content2 = content.clone();
            let result = cx
                .background_executor()
                .spawn(async move { host::save_brew_env(&env2, &content2) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.brew_env_saving = false;
                match result {
                    Ok(data) => {
                        this.brew_env_path = data.path;
                        this.brew_env_status = "已保存（仅限 HOMEBREW_* 变量）".to_string();
                    }
                    Err(error) => this.brew_env_status = format!("保存失败：{error}"),
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn run_write(
        &mut self,
        window: &mut Window,
        cx: &mut Context<Self>,
        label: String,
        command_args: Vec<String>,
        after: AfterJob,
    ) {
        if self.task_phase.is_running() {
            return;
        }
        let Some(env) = self.require_env() else {
            return;
        };
        let command_line = display_command(&command_args);
        self.task_phase = TaskPhase::Running;
        self.task_label = label;
        let job_label = self.task_label.clone();
        self.write_job = None;
        if self.console_auto_expand {
            self.console_expanded = true;
        }
        self.console_scroll.scroll_to_bottom();
        self.console_text = format!("$ {command_line}\n→ 执行中…");
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env_start = env.clone();
            let args_start = command_args.clone();
            let start = cx
                .background_executor()
                .spawn(async move { host::start_job(&env_start, &args_start) })
                .await;
            let job_id = match start {
                Ok(id) => id,
                Err(error) => {
                    let _ = this.update_in(cx, |this, _window, cx| {
                        this.task_phase = TaskPhase::Failed;
                        let local_id =
                            this.start_local_console_job(job_label.clone(), command_line.clone());
                        this.update_console_job(
                            &local_id,
                            format!("$ {command_line}\n✕ {error}"),
                            TaskPhase::Failed,
                        );
                        this.write_job = None;
                        cx.notify();
                    });
                    return;
                }
            };
            let job_for_state = job_id.clone();
            let _ = this.update_in(cx, |this, _window, cx| {
                this.write_job = Some(job_for_state.clone());
                this.start_console_job(
                    job_for_state,
                    this.task_label.clone(),
                    command_line.clone(),
                );
                cx.notify();
            });
            let mut offset = 0u64;
            let mut terminal = TerminalBuffer::new();
            let mut last_rendered = String::new();
            loop {
                let env_poll = env.clone();
                let id_poll = job_id.clone();
                let status = cx
                    .background_executor()
                    .spawn(async move { host::job_status(&env_poll, &id_poll, Some(offset)) })
                    .await;
                let status = match status {
                    Ok(status) => status,
                    Err(error) => {
                        let _ = this.update_in(cx, |this, _window, cx| {
                            this.task_phase = TaskPhase::Failed;
                            this.update_console_job(
                                &job_id,
                                format!("$ {command_line}\n✕ {error}"),
                                TaskPhase::Failed,
                            );
                            this.write_job = None;
                            cx.notify();
                        });
                        return;
                    }
                };
                if let Some(next) = status.offset {
                    if next < offset {
                        terminal = TerminalBuffer::new();
                    }
                    terminal.push_str(&status.output);
                    offset = next;
                } else {
                    terminal = TerminalBuffer::new();
                    terminal.push_str(&status.output);
                }
                let output = terminal.text();
                let prefix = format!("$ {command_line}\n");
                let spans = prepend_plain_span(&prefix, terminal.spans());
                let rendered = format!("{prefix}{output}");
                if rendered != last_rendered {
                    last_rendered = rendered.clone();
                    let rendered_for_update = rendered;
                    let _ = this.update_in(cx, |this, _window, cx| {
                        this.update_console_job(&job_id, rendered_for_update, TaskPhase::Running);
                        this.update_console_spans(&job_id, spans.clone());
                        this.scroll_console_if_following();
                        cx.notify();
                    });
                }
                if let Some(code) = status.exit_code {
                    let cancelled = status.cancelled;
                    let success = code == 0 && !cancelled;
                    let final_text = if cancelled {
                        format!(
                            "$ {command_line}\n{output}\n{}",
                            l10n::text("已取消", "Cancelled")
                        )
                    } else if code == 0 {
                        format!(
                            "$ {command_line}\n{output}\n✓ {} (exit 0)",
                            l10n::text("完成", "Completed")
                        )
                    } else {
                        format!(
                            "$ {command_line}\n{output}\n✕ {} (exit {code})",
                            l10n::text("失败", "Failed")
                        )
                    };
                    let label_for_chain = command_line.clone();
                    let _ = this.update_in(cx, |this, window, cx| {
                        this.task_phase = if cancelled {
                            TaskPhase::Cancelled
                        } else if success {
                            TaskPhase::Done
                        } else {
                            TaskPhase::Failed
                        };
                        this.update_console_job_with_exit(
                            &job_id,
                            final_text,
                            this.task_phase,
                            Some(code),
                        );
                        this.update_console_spans(&job_id, spans.clone());
                        this.scroll_console_if_following();
                        this.write_job = None;
                        match after {
                            AfterJob::Inventory => {
                                this.refresh_inventory(window, cx);
                                if this.desktop_loaded {
                                    this.refresh_desktop_state(window, cx);
                                }
                            }
                            AfterJob::Services => {
                                if success {
                                    this.services_action_error.clear();
                                } else {
                                    this.services_action_error =
                                        "服务操作未成功完成，详情见控制台。".to_string();
                                }
                                this.refresh_services(window, cx);
                            }
                            AfterJob::ServiceAction { name, action } => {
                                if success {
                                    this.services_action_error.clear();
                                    if let Some(service) =
                                        this.services.iter_mut().find(|s| s.name == name)
                                    {
                                        match action.as_str() {
                                            "start" | "restart" => {
                                                service.status = "started".to_string();
                                            }
                                            "stop" => {
                                                service.status = "stopped".to_string();
                                                service.pid = 0;
                                            }
                                            _ => {}
                                        }
                                    }
                                } else {
                                    this.services_action_error =
                                        "服务操作未成功完成，详情见控制台。".to_string();
                                }
                                this.refresh_services(window, cx);
                            }
                            AfterJob::PackagePin { key, pinned } => {
                                if success {
                                    if let Some(pkg) =
                                        this.packages.iter_mut().find(|p| p.key() == key)
                                    {
                                        pkg.pinned = pinned;
                                    }
                                    this.pending_uninstall.clear();
                                    this.inventory_error = None;
                                    this.ensure_selection();
                                    // Reconcile silently with brew while the list stays
                                    // visible, matching official BrewUI's mutating flow.
                                    this.refresh_inventory(window, cx);
                                }
                            }
                            AfterJob::Doctor => this.refresh_doctor(window, cx),
                            AfterJob::Config => this.refresh_config(window, cx),
                            AfterJob::ConfigTaps => {
                                this.refresh_config(window, cx);
                                this.refresh_taps(window, cx);
                            }
                            AfterJob::InventoryAndTaps => {
                                this.refresh_inventory(window, cx);
                                this.refresh_taps(window, cx);
                            }
                            AfterJob::UpgradeRemainingCasks => {
                                let next = if success {
                                    this.pending_upgrade_plans.pop_front()
                                } else {
                                    this.pending_upgrade_plans.clear();
                                    None
                                };
                                if let Some(next_args) = next {
                                    let label = bulk_upgrade_job_label(&next_args);
                                    this.run_write(
                                        window,
                                        cx,
                                        label,
                                        next_args,
                                        AfterJob::UpgradeRemainingCasks,
                                    );
                                } else {
                                    this.refresh_inventory(window, cx);
                                    if this.desktop_loaded {
                                        this.refresh_desktop_state(window, cx);
                                    }
                                }
                            }
                            AfterJob::SelfUpgradeSecond => {
                                if success {
                                    this.run_write(
                                        window,
                                        cx,
                                        "部署新版 BrewUI".to_string(),
                                        args(&[
                                            "ohos-app",
                                            "install",
                                            "brewui-desktop",
                                            "--variant",
                                            "basic",
                                            "--start",
                                        ]),
                                        AfterJob::None,
                                    );
                                }
                            }
                            AfterJob::DesktopCatalogue => {
                                this.reload_desktop_apps(window, cx);
                                this.refresh_inventory(window, cx);
                                this.refresh_taps(window, cx);
                            }
                            AfterJob::DesktopAppDone { id, action } => {
                                if success {
                                    this.desktop_error.clear();
                                } else {
                                    this.desktop_error = l10n::text(
                                        "桌面应用操作未成功完成，详情见控制台。",
                                        "The desktop app operation failed. See the console for details.",
                                    )
                                    .to_string();
                                }
                                let plan = desktop_action_refresh(action, success);
                                this.apply_desktop_refresh_plan(&id, plan, window, cx);
                            }
                            AfterJob::DesktopSequence {
                                id,
                                steps,
                                completed,
                                formula_changed,
                            } => {
                                if let Some(steps) = next_desktop_steps(success, steps) {
                                    this.run_desktop_steps(
                                        id,
                                        steps,
                                        formula_changed,
                                        window,
                                        cx,
                                    );
                                } else {
                                    if !success {
                                        this.notice = l10n::text(
                                            "操作未完整完成，已刷新实际状态；可从当前阶段重试。",
                                            "The operation did not complete. Actual state was refreshed; retry from the current stage.",
                                        )
                                        .to_string();
                                    }
                                    let plan = desktop_completion_refresh(
                                        completed,
                                        formula_changed,
                                        success,
                                    );
                                    this.apply_desktop_refresh_plan(&id, plan, window, cx);
                                }
                            }
                            AfterJob::None => {}
                        }
                        let _ = label_for_chain;
                        cx.notify();
                    });
                    return;
                }
                cx.background_executor()
                    .timer(Duration::from_millis(150))
                    .await;
            }
        })
        .detach();
    }

    pub fn cancel_write(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            return;
        };
        let Some(id) = self.write_job.clone() else {
            return;
        };
        cx.spawn_in(window, async move |this, cx| {
            let _ = cx
                .background_executor()
                .spawn(async move { host::cancel_job(&env, &id) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                this.console_text.push_str("\n→ 正在取消…");
                cx.notify();
            });
        })
        .detach();
    }

    pub fn open_command_palette(
        &mut self,
        shortcuts: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if !self.command_palette_open {
            self.command_palette_previous_focus = window.focused(cx);
        }
        self.command_palette_open = true;
        self.command_palette_shortcuts = shortcuts;
        self.command_palette_index = 0;
        self.command_query.clear();
        self.input_edits[InputTarget::CommandSearch.index()] = TextEditState::default();
        self.input_undo[InputTarget::CommandSearch.index()] = EditHistory::default();
        if shortcuts {
            window.focus(&self.command_palette_focus, cx);
        } else {
            window.focus(&self.command_search_focus, cx);
        }
        cx.notify();
    }

    pub fn close_command_palette(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if let Some(focus) = self.command_palette_previous_focus.take() {
            window.focus(&focus, cx);
        }
        self.command_palette_open = false;
        self.command_palette_shortcuts = false;
        cx.notify();
    }

    pub fn run_command(
        &mut self,
        action: CommandAction,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.command_palette_open {
            self.close_command_palette(window, cx);
        } else if let Some(focus) = self.command_palette_previous_focus.take() {
            window.focus(&focus, cx);
        }
        self.run_menu_action(action.into(), window, cx);
        cx.notify();
    }

    pub fn focus_page_search(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let focus = match self.page {
            Page::Installed => Some(&self.installed_search_focus),
            Page::Upgrades => Some(&self.upgrades_search_focus),
            Page::Discover => Some(&self.discover_search_focus),
            Page::DesktopApps => Some(&self.desktop_search_focus),
            _ => None,
        };
        if let Some(focus) = focus {
            window.focus(focus, cx);
        }
        cx.notify();
    }

    pub fn run_menu_action(
        &mut self,
        action: UiMenuAction,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let modal_open =
            self.save_dialog.is_some() || self.import_dialog_open || self.cleanup_sheet_open;
        if modal_open
            && !matches!(
                action,
                UiMenuAction::SelectAll
                    | UiMenuAction::Copy
                    | UiMenuAction::Cut
                    | UiMenuAction::Paste
                    | UiMenuAction::Undo
                    | UiMenuAction::Redo
                    | UiMenuAction::ToggleConsole
            )
        {
            return;
        }
        match action {
            UiMenuAction::GoInstalled => self.set_page(Page::Installed, window, cx),
            UiMenuAction::GoUpgrades => self.set_page(Page::Upgrades, window, cx),
            UiMenuAction::GoDiscover => self.set_page(Page::Discover, window, cx),
            UiMenuAction::GoDesktopApps => self.set_page(Page::DesktopApps, window, cx),
            UiMenuAction::GoServices => self.set_page(Page::Services, window, cx),
            UiMenuAction::GoDoctor => self.set_page(Page::Doctor, window, cx),
            UiMenuAction::GoConfig => self.set_page(Page::Configuration, window, cx),
            UiMenuAction::Refresh => self.refresh_all(window, cx),
            UiMenuAction::UpgradeAll => {
                if self.command_palette_open {
                    return;
                }
                if self.page != Page::Upgrades {
                    self.set_page(Page::Upgrades, window, cx);
                }
                let list = self.filtered_upgrades();
                self.upgrade_all(list, false, window, cx);
            }
            UiMenuAction::Find => {
                if !self.command_palette_open {
                    self.focus_page_search(window, cx);
                }
            }
            UiMenuAction::SelectAll => {
                if let Some(target) = self.focused_input_target(window) {
                    self.apply_input_command(target, "a", false, window, cx);
                } else {
                    self.select_all_console(cx);
                }
            }
            UiMenuAction::Copy => {
                if let Some(target) = self.focused_input_target(window) {
                    self.apply_input_command(target, "c", false, window, cx);
                } else {
                    self.copy_console_selection(cx);
                }
            }
            UiMenuAction::Cut => {
                if let Some(target) = self.focused_input_target(window) {
                    self.apply_input_command(target, "x", false, window, cx);
                }
            }
            UiMenuAction::Paste => {
                if let Some(target) = self.focused_input_target(window) {
                    self.apply_input_command(target, "v", false, window, cx);
                }
            }
            UiMenuAction::Undo => {
                if let Some(target) = self.focused_input_target(window) {
                    self.apply_input_command(target, "z", false, window, cx);
                }
            }
            UiMenuAction::Redo => {
                if let Some(target) = self.focused_input_target(window) {
                    self.apply_input_command(target, "y", false, window, cx);
                }
            }
            UiMenuAction::ToggleConsole => self.toggle_console(window, cx),
            UiMenuAction::AutoExpandConsole => self.toggle_console_auto_expand(cx),
            UiMenuAction::FontBigger => {
                let scale = self.font_scale + 0.1;
                self.set_font_scale(scale, cx);
            }
            UiMenuAction::FontSmaller => {
                let scale = self.font_scale - 0.1;
                self.set_font_scale(scale, cx);
            }
            UiMenuAction::FontReset => self.set_font_scale(1.0, cx),
            UiMenuAction::SaveBrewfile => {
                self.open_save_dialog(crate::app::SaveKind::Brewfile, window, cx)
            }
            UiMenuAction::ImportBrewfile => self.open_import_brewfile(window, cx),
            UiMenuAction::SaveConsole => {
                if !self.console_text.is_empty() {
                    self.open_save_dialog(crate::app::SaveKind::ConsoleLog, window, cx);
                }
            }
            UiMenuAction::CleanupSheet => self.open_cleanup_sheet(window, cx),
            UiMenuAction::CancelTask => {
                if self.write_job.is_some() {
                    self.cancel_write(window, cx);
                }
            }
            UiMenuAction::Documentation => cx.open_url("https://docs.brew.sh"),
            UiMenuAction::Feedback => cx.open_url(
                "https://github.com/social4hyq/homebrew-core/issues/new?title=BrewUI%20反馈",
            ),
            UiMenuAction::Shortcuts => self.open_command_palette(true, window, cx),
            UiMenuAction::CommandPalette => {
                if self.command_palette_open {
                    self.close_command_palette(window, cx);
                } else {
                    self.open_command_palette(false, window, cx);
                }
            }
        }
        self.menu_signature.clear();
        cx.notify();
    }

    fn modal_escape(&mut self, window: &mut Window, cx: &mut Context<Self>) -> bool {
        if self.open_menu.is_some() {
            self.open_menu = None;
            cx.notify();
            return true;
        }
        if self.command_palette_open {
            self.close_command_palette(window, cx);
            return true;
        }
        if self.cleanup_sheet_open {
            self.close_cleanup_sheet(cx);
            return true;
        }
        if self.import_dialog_open {
            self.cancel_import_dialog(cx);
            return true;
        }
        if self.save_dialog.is_some() {
            self.cancel_save_dialog(cx);
            return true;
        }
        false
    }

    fn focused_input_target(&self, window: &Window) -> Option<InputTarget> {
        InputTarget::all()
            .into_iter()
            .find(|target| self.input_focus(*target).is_focused(window))
    }

    pub fn set_trust_target(&mut self, value: &str, cx: &mut Context<Self>) {
        self.trust_input = value.to_string();
        let mut edit = TextEditState::default();
        edit.click(&self.trust_input, self.trust_input.len(), false);
        self.input_edits[InputTarget::Trust.index()] = edit;
        cx.notify();
    }

    pub fn input_focus(&self, target: InputTarget) -> &FocusHandle {
        match target {
            InputTarget::InstalledSearch => &self.installed_search_focus,
            InputTarget::UpgradesSearch => &self.upgrades_search_focus,
            InputTarget::DiscoverSearch => &self.discover_search_focus,
            InputTarget::DesktopSearch => &self.desktop_search_focus,
            InputTarget::Tap => &self.tap_focus,
            InputTarget::Trust => &self.trust_focus,
            InputTarget::BrewEnv => &self.env_focus,
            InputTarget::SavePath => &self.save_focus,
            InputTarget::CommandSearch => &self.command_search_focus,
            InputTarget::BrewfilePath => &self.brewfile_focus,
        }
    }

    fn apply_input_command(
        &mut self,
        target: InputTarget,
        key: &str,
        shift: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let value = self.input(target).to_string();
        let mut edit = self.input_edit(target);
        let multiline = target == InputTarget::BrewEnv;
        let before = value.clone();
        let before_edit = edit;
        let mut record_undo = true;
        match key {
            "z" if !shift => {
                record_undo = false;
                if let Some((text, state)) =
                    self.input_undo[target.index()].undo(value.clone(), edit)
                {
                    *self.input_mut(target) = text;
                    edit = state;
                }
            }
            "z" | "y" => {
                record_undo = false;
                if let Some((text, state)) =
                    self.input_undo[target.index()].redo(value.clone(), edit)
                {
                    *self.input_mut(target) = text;
                    edit = state;
                }
            }
            "a" => edit.select_all(&value),
            "c" => {
                if let Some(selected) = edit.selected_text(&value) {
                    cx.write_to_clipboard(ClipboardItem::new_string(selected.to_string()));
                    self.notice = l10n::text("已复制", "Copied").to_string();
                }
            }
            "x" => {
                let selected = edit.take_selection(self.input_mut(target));
                if !selected.is_empty() {
                    cx.write_to_clipboard(ClipboardItem::new_string(selected));
                    self.notice = l10n::text("已剪切", "Cut").to_string();
                }
            }
            "v" => {
                if let Some(text) = cx.read_from_clipboard().and_then(|item| item.text()) {
                    let text = if multiline {
                        text.replace("\r\n", "\n").replace('\r', "\n")
                    } else {
                        text.replace(['\r', '\n'], " ")
                    };
                    edit.insert(self.input_mut(target), &text);
                }
            }
            _ => return,
        }
        let changed = self.input(target) != before;
        let discover_changed =
            target == InputTarget::DiscoverSearch && self.discover_query != before;
        if record_undo && changed {
            self.input_undo[target.index()].record(before, before_edit);
        }
        self.input_edits[target.index()] = edit;
        self.ensure_selection();
        if discover_changed {
            self.schedule_discover_search(window, cx);
        }
        cx.notify();
    }

    pub fn open_import_brewfile(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            return;
        };
        self.brewfile_path = default_save_path(&env.home, "Brewfile");
        self.brewfile_error.clear();
        self.import_dialog_open = true;
        let mut edit = TextEditState::default();
        edit.click(&self.brewfile_path, self.brewfile_path.len(), false);
        self.input_edits[InputTarget::BrewfilePath.index()] = edit;
        window.focus(&self.brewfile_focus, cx);
        cx.notify();
    }

    pub fn cancel_import_dialog(&mut self, cx: &mut Context<Self>) {
        self.import_dialog_open = false;
        self.brewfile_error.clear();
        cx.notify();
    }

    pub fn submit_import_brewfile(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if !self.import_dialog_open {
            return;
        }
        let Some(env) = self.require_env() else {
            return;
        };
        let path = self.brewfile_path.trim().to_string();
        if !valid_save_path(&env.home, &path) {
            self.brewfile_error = l10n::text(
                "请输入用户目录内已存在文件的绝对路径",
                "Enter an absolute file path inside your home folder",
            )
            .to_string();
            cx.notify();
            return;
        }
        self.import_dialog_open = false;
        self.brewfile_error.clear();
        self.run_write(
            window,
            cx,
            l10n::text("从 Brewfile 安装", "Install from Brewfile").to_string(),
            vec![
                "bundle".to_string(),
                "install".to_string(),
                "--no-upgrade".to_string(),
                format!("--file={path}"),
            ],
            AfterJob::Inventory,
        );
        cx.notify();
    }

    pub fn open_cleanup_sheet(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.cleanup_sheet_open = true;
        self.cleanup_prune_all = false;
        self.start_cleanup_dry_run(window, cx);
    }

    pub fn close_cleanup_sheet(&mut self, cx: &mut Context<Self>) {
        self.cleanup_sheet_open = false;
        self.cleanup_preview_generation = self.cleanup_preview_generation.wrapping_add(1);
        self.cleanup_preview_loading = false;
        cx.notify();
    }

    pub fn set_cleanup_prune_all(
        &mut self,
        prune_all: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.cleanup_prune_all == prune_all || self.cleanup_preview_loading {
            if self.cleanup_prune_all == prune_all {
                return;
            }
        }
        self.cleanup_prune_all = prune_all;
        self.start_cleanup_dry_run(window, cx);
    }

    pub fn start_cleanup_dry_run(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            self.cleanup_preview_loading = false;
            self.cleanup_preview_error = l10n::text(
                "执行端尚未连接，请稍后再试。",
                "Host is not connected yet. Try again shortly.",
            )
            .to_string();
            cx.notify();
            return;
        };
        self.cleanup_preview_generation = self.cleanup_preview_generation.wrapping_add(1);
        let generation = self.cleanup_preview_generation;
        let args = crate::commands::cleanup_args(self.cleanup_prune_all, true);
        self.cleanup_preview_loading = true;
        self.cleanup_preview_error.clear();
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let result = cx
                .background_executor()
                .spawn(async move { host::run_job_blocking(&env, &args, |_| {}) })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                if this.cleanup_preview_generation != generation || !this.cleanup_sheet_open {
                    return;
                }
                this.cleanup_preview_loading = false;
                match result {
                    Ok(status) => {
                        let mut terminal = TerminalBuffer::new();
                        terminal.push_str(&status.output);
                        this.cleanup_preview_output = terminal.text();
                        if status.exit_code != Some(0) {
                            this.cleanup_preview_error = format!(
                                "{} (exit {})",
                                l10n::text("清理预览失败", "Cleanup preview failed"),
                                status.exit_code.unwrap_or(-1)
                            );
                        }
                    }
                    Err(error) => this.cleanup_preview_error = error,
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn confirm_cleanup(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        if self.task_phase.is_running() {
            return;
        }
        let args = crate::commands::cleanup_args(self.cleanup_prune_all, false);
        self.cleanup_sheet_open = false;
        self.run_write(
            window,
            cx,
            l10n::text("清理 Homebrew", "Clean Up Homebrew").to_string(),
            args,
            AfterJob::Inventory,
        );
        cx.notify();
    }

    fn bulk_upgrade_inputs(&self, list: &[LivePkg]) -> (Vec<String>, Vec<String>) {
        let formulae: Vec<String> = list
            .iter()
            .filter(|p| {
                p.kind == "formula"
                    && bulk_upgrade_eligible(p.outdated, p.pinned, p.is_self_managed())
            })
            .map(|p| p.arg())
            .collect();
        let casks: Vec<String> = list
            .iter()
            .filter(|p| {
                p.kind == "cask" && bulk_upgrade_eligible(p.outdated, p.pinned, p.is_self_managed())
            })
            .map(|p| p.arg())
            .collect();
        (formulae, casks)
    }

    pub fn bulk_upgrade_blocks(&self) -> Vec<(String, String)> {
        let all = self.filtered_upgrades();
        let (formulae, casks) = self.bulk_upgrade_inputs(&all);
        let mut out: Vec<(String, String)> = Vec::new();
        if !formulae.is_empty() {
            out.push((
                format!("brew upgrade --formula {}", formulae.join(" ")),
                l10n::text(
                    "升级未固定且非自管理的 Formula 软件包",
                    "Upgrades unpinned, non-self-managed formulae",
                )
                .to_string(),
            ));
        }
        if !casks.is_empty() {
            out.push((
                format!("brew upgrade --cask {}", casks.join(" ")),
                l10n::text(
                    "升级未固定且非自管理的 Cask 软件包",
                    "Upgrades unpinned, non-self-managed casks",
                )
                .to_string(),
            ));
        }
        if out.is_empty() {
            out.push((
                "brew upgrade".to_string(),
                l10n::text(
                    "升级未固定且非自管理的新版本软件包",
                    "Upgrades unpinned, non-self-managed packages with newer versions",
                )
                .to_string(),
            ));
        }
        out
    }

    pub fn gpui_menu_sections(&self) -> Vec<(&'static str, Vec<GpuiMenuEntry>)> {
        let task_running = self.task_phase.is_running();
        let item = |action: UiMenuAction,
                    label: &'static str,
                    shortcut: &'static str,
                    checked: bool,
                    disabled: bool| {
            GpuiMenuEntry::Item {
                action,
                label,
                shortcut,
                checked,
                disabled,
            }
        };

        let file = vec![
            item(UiMenuAction::SaveBrewfile, CommandAction::Brewfile.label(), CommandAction::Brewfile.shortcut(), false, task_running),
            item(UiMenuAction::ImportBrewfile, CommandAction::ImportBrewfile.label(), CommandAction::ImportBrewfile.shortcut(), false, task_running),
            GpuiMenuEntry::Separator,
            item(UiMenuAction::SaveConsole, CommandAction::SaveConsole.label(), CommandAction::SaveConsole.shortcut(), false, self.console_text.is_empty()),
        ];

        let edit = vec![
            item(UiMenuAction::Find, CommandAction::Find.label(), CommandAction::Find.shortcut(), false, self.page.search_placeholder().is_none()),
            GpuiMenuEntry::Separator,
            item(UiMenuAction::Undo, CommandAction::Undo.label(), CommandAction::Undo.shortcut(), false, false),
            item(UiMenuAction::Redo, CommandAction::Redo.label(), CommandAction::Redo.shortcut(), false, false),
            GpuiMenuEntry::Separator,
            item(UiMenuAction::Cut, CommandAction::Cut.label(), CommandAction::Cut.shortcut(), false, false),
            item(UiMenuAction::Copy, CommandAction::Copy.label(), CommandAction::Copy.shortcut(), false, false),
            item(UiMenuAction::Paste, CommandAction::Paste.label(), CommandAction::Paste.shortcut(), false, false),
            item(UiMenuAction::SelectAll, CommandAction::SelectAll.label(), CommandAction::SelectAll.shortcut(), false, false),
        ];

        let mut view = Vec::new();
        for (action, page, cmd) in [
            (UiMenuAction::GoInstalled, Page::Installed, CommandAction::GoInstalled),
            (UiMenuAction::GoUpgrades, Page::Upgrades, CommandAction::GoUpgrades),
            (UiMenuAction::GoDiscover, Page::Discover, CommandAction::GoDiscover),
            (UiMenuAction::GoDesktopApps, Page::DesktopApps, CommandAction::GoDesktopApps),
            (UiMenuAction::GoServices, Page::Services, CommandAction::GoServices),
            (UiMenuAction::GoDoctor, Page::Doctor, CommandAction::GoDoctor),
            (UiMenuAction::GoConfig, Page::Configuration, CommandAction::GoConfig),
        ] {
            view.push(item(action, page.title(), cmd.shortcut(), self.page == page, false));
        }
        view.extend([
            GpuiMenuEntry::Separator,
            item(UiMenuAction::Refresh, CommandAction::Refresh.label(), CommandAction::Refresh.shortcut(), false, false),
            item(UiMenuAction::CommandPalette, l10n::text("命令面板…", "Command Palette…"), "Ctrl+K", false, false),
            item(
                UiMenuAction::ToggleConsole,
                if self.console_expanded { l10n::text("隐藏控制台", "Hide Console") } else { l10n::text("显示控制台", "Show Console") },
                CommandAction::Console.shortcut(),
                false,
                false,
            ),
            item(UiMenuAction::AutoExpandConsole, CommandAction::AutoExpandConsole.label(), CommandAction::AutoExpandConsole.shortcut(), self.console_auto_expand, false),
            GpuiMenuEntry::Separator,
            item(UiMenuAction::FontBigger, CommandAction::FontBigger.label(), CommandAction::FontBigger.shortcut(), false, self.font_scale >= MAX_FONT_SCALE - 0.001),
            item(UiMenuAction::FontSmaller, CommandAction::FontSmaller.label(), CommandAction::FontSmaller.shortcut(), false, self.font_scale <= MIN_FONT_SCALE + 0.001),
            item(UiMenuAction::FontReset, CommandAction::FontReset.label(), CommandAction::FontReset.shortcut(), false, (self.font_scale - 1.0).abs() < 0.01),
        ]);

        let tools = vec![
            item(UiMenuAction::CleanupSheet, CommandAction::CleanupPreview.label(), CommandAction::CleanupPreview.shortcut(), false, false),
            GpuiMenuEntry::Separator,
            item(UiMenuAction::CancelTask, CommandAction::CancelTask.label(), CommandAction::CancelTask.shortcut(), false, !task_running || self.write_job.is_none()),
        ];

        let help = vec![
            item(UiMenuAction::Documentation, CommandAction::Documentation.label(), CommandAction::Documentation.shortcut(), false, false),
            item(UiMenuAction::Feedback, CommandAction::Feedback.label(), CommandAction::Feedback.shortcut(), false, false),
            GpuiMenuEntry::Separator,
            item(UiMenuAction::Shortcuts, CommandAction::Shortcuts.label(), "Ctrl+/", false, false),
        ];

        vec![
            (l10n::text("文件", "File"), file),
            (l10n::text("编辑", "Edit"), edit),
            (l10n::text("视图", "View"), view),
            (l10n::text("工具", "Tools"), tools),
            (l10n::text("帮助", "Help"), help),
        ]
    }

    pub fn sync_native_menus(&mut self, cx: &mut Context<Self>) {
        let add = |items: &mut Vec<MenuItem>,
                   sig: &mut String,
                   action: UiMenuAction,
                   label: &'static str,
                   checked: bool,
                   disabled: bool| {
            sig.push_str(&format!("{label}:{checked}:{disabled};"));
            items.push(action.to_menu_item(label.to_string(), checked, disabled));
        };
        let mut sig = format!("{:?};", l10n::preference());
        let task_running = self.task_phase.is_running();

        let mut file = Vec::new();
        sig.push_str("file;");
        add(
            &mut file,
            &mut sig,
            UiMenuAction::SaveBrewfile,
            CommandAction::Brewfile.label(),
            false,
            task_running,
        );
        add(
            &mut file,
            &mut sig,
            UiMenuAction::ImportBrewfile,
            CommandAction::ImportBrewfile.label(),
            false,
            task_running,
        );
        file.push(MenuItem::separator());
        add(
            &mut file,
            &mut sig,
            UiMenuAction::SaveConsole,
            CommandAction::SaveConsole.label(),
            false,
            self.console_text.is_empty(),
        );

        let mut edit = Vec::new();
        sig.push_str("edit;");
        add(
            &mut edit,
            &mut sig,
            UiMenuAction::Find,
            CommandAction::Find.label(),
            false,
            self.page.search_placeholder().is_none(),
        );
        edit.push(MenuItem::separator());
        add(
            &mut edit,
            &mut sig,
            UiMenuAction::Undo,
            CommandAction::Undo.label(),
            false,
            false,
        );
        add(
            &mut edit,
            &mut sig,
            UiMenuAction::Redo,
            CommandAction::Redo.label(),
            false,
            false,
        );
        edit.push(MenuItem::separator());
        add(
            &mut edit,
            &mut sig,
            UiMenuAction::Cut,
            CommandAction::Cut.label(),
            false,
            false,
        );
        add(
            &mut edit,
            &mut sig,
            UiMenuAction::Copy,
            CommandAction::Copy.label(),
            false,
            false,
        );
        add(
            &mut edit,
            &mut sig,
            UiMenuAction::Paste,
            CommandAction::Paste.label(),
            false,
            false,
        );
        add(
            &mut edit,
            &mut sig,
            UiMenuAction::SelectAll,
            CommandAction::SelectAll.label(),
            false,
            false,
        );

        let mut view = Vec::new();
        sig.push_str("view;");
        for (action, page) in [
            (UiMenuAction::GoInstalled, Page::Installed),
            (UiMenuAction::GoUpgrades, Page::Upgrades),
            (UiMenuAction::GoDiscover, Page::Discover),
            (UiMenuAction::GoDesktopApps, Page::DesktopApps),
            (UiMenuAction::GoServices, Page::Services),
            (UiMenuAction::GoDoctor, Page::Doctor),
            (UiMenuAction::GoConfig, Page::Configuration),
        ] {
            add(
                &mut view,
                &mut sig,
                action,
                page.title(),
                self.page == page,
                false,
            );
        }
        view.push(MenuItem::separator());
        add(
            &mut view,
            &mut sig,
            UiMenuAction::Refresh,
            CommandAction::Refresh.label(),
            false,
            false,
        );
        add(
            &mut view,
            &mut sig,
            UiMenuAction::CommandPalette,
            l10n::text("命令面板…", "Command Palette…"),
            false,
            false,
        );
        add(
            &mut view,
            &mut sig,
            UiMenuAction::ToggleConsole,
            if self.console_expanded {
                l10n::text("隐藏控制台", "Hide Console")
            } else {
                l10n::text("显示控制台", "Show Console")
            },
            false,
            false,
        );
        add(
            &mut view,
            &mut sig,
            UiMenuAction::AutoExpandConsole,
            CommandAction::AutoExpandConsole.label(),
            self.console_auto_expand,
            false,
        );
        view.push(MenuItem::separator());
        add(
            &mut view,
            &mut sig,
            UiMenuAction::FontBigger,
            CommandAction::FontBigger.label(),
            false,
            self.font_scale >= MAX_FONT_SCALE - 0.001,
        );
        add(
            &mut view,
            &mut sig,
            UiMenuAction::FontSmaller,
            CommandAction::FontSmaller.label(),
            false,
            self.font_scale <= MIN_FONT_SCALE + 0.001,
        );
        add(
            &mut view,
            &mut sig,
            UiMenuAction::FontReset,
            CommandAction::FontReset.label(),
            false,
            (self.font_scale - 1.0).abs() < 0.01,
        );

        let mut tools = Vec::new();
        sig.push_str("tools;");
        add(
            &mut tools,
            &mut sig,
            UiMenuAction::CleanupSheet,
            CommandAction::CleanupPreview.label(),
            false,
            false,
        );
        tools.push(MenuItem::separator());
        add(
            &mut tools,
            &mut sig,
            UiMenuAction::CancelTask,
            CommandAction::CancelTask.label(),
            false,
            !task_running || self.write_job.is_none(),
        );

        let mut help = Vec::new();
        sig.push_str("help;");
        add(
            &mut help,
            &mut sig,
            UiMenuAction::Documentation,
            CommandAction::Documentation.label(),
            false,
            false,
        );
        add(
            &mut help,
            &mut sig,
            UiMenuAction::Feedback,
            CommandAction::Feedback.label(),
            false,
            false,
        );
        help.push(MenuItem::separator());
        add(
            &mut help,
            &mut sig,
            UiMenuAction::Shortcuts,
            CommandAction::Shortcuts.label(),
            false,
            false,
        );

        if sig != self.menu_signature {
            self.menu_signature = sig;
            cx.set_menus([
                Menu::new(l10n::text("文件", "File")).items(file),
                Menu::new(l10n::text("编辑", "Edit")).items(edit),
                Menu::new(l10n::text("视图", "View")).items(view),
                Menu::new(l10n::text("工具", "Tools")).items(tools),
                Menu::new(l10n::text("帮助", "Help")).items(help),
            ]);
        }
    }

    fn refresh_all(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        // Matches official BrewUI: Cmd-R refreshes every cached surface except
        // Doctor, whose full diagnostic run is only triggered from Doctor itself.
        if self.page == Page::Doctor {
            self.refresh_doctor(window, cx);
            return;
        }
        self.force_refresh_inventory(window, cx);
        self.refresh_discover(true, window, cx);
        self.refresh_config(window, cx);
        self.refresh_services(window, cx);
        if self.taps_loaded || self.page == Page::Configuration {
            self.refresh_taps(window, cx);
        }
        if self.brew_env_path.is_empty() || self.brew_env_stale || self.page == Page::Configuration
        {
            self.refresh_brew_env(window, cx);
        }
        if self.desktop_loaded || self.page == Page::DesktopApps {
            self.reload_desktop_apps(window, cx);
        }
    }

    pub fn on_global_key(
        &mut self,
        event: &KeyDownEvent,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let keystroke = &event.keystroke;
        if keystroke.key == "escape" {
            if self.modal_escape(window, cx) {
                window.prevent_default();
                cx.stop_propagation();
                return;
            }
        }
        if self.command_palette_open {
            if !self.command_palette_shortcuts {
                let filtered = filter_commands(&self.command_query);
                match keystroke.key.as_str() {
                    "up" => {
                        self.command_palette_index =
                            next_command_index(self.command_palette_index, -1, filtered.len());
                    }
                    "down" | "tab" if keystroke.key != "tab" || !keystroke.modifiers.shift => {
                        self.command_palette_index =
                            next_command_index(self.command_palette_index, 1, filtered.len());
                    }
                    "tab" => {
                        self.command_palette_index =
                            next_command_index(self.command_palette_index, -1, filtered.len());
                    }
                    "enter" => {
                        if let Some(action) = filtered
                            .get(self.command_palette_index)
                            .copied()
                            .or_else(|| filtered.first().copied())
                        {
                            self.run_command(action, window, cx);
                        }
                    }
                    _ => return,
                }
                window.prevent_default();
                cx.stop_propagation();
                cx.notify();
            } else if matches!(keystroke.key.as_str(), "enter" | "tab") {
                self.close_command_palette(window, cx);
                window.prevent_default();
                cx.stop_propagation();
            }
            return;
        }
        if self.cleanup_sheet_open || self.import_dialog_open || self.save_dialog.is_some() {
            return;
        }
        if keystroke.key == "tab" {
            if keystroke.modifiers.shift {
                window.focus_prev(cx);
            } else {
                window.focus_next(cx);
            }
            window.prevent_default();
            cx.stop_propagation();
            cx.notify();
            return;
        }
        if !keystroke.modifiers.control && !keystroke.modifiers.platform {
            return;
        }
        match keystroke.key.as_str() {
            "a" if self.console_expanded && self.console_focus.is_focused(window) => {
                self.select_all_console(cx);
            }
            "c" if self.console_expanded && self.console_focus.is_focused(window) => {
                self.copy_console_selection(cx);
            }
            "f" => self.focus_page_search(window, cx),
            "r" => self.refresh_all(window, cx),
            "k" => self.open_command_palette(false, window, cx),
            "`" => self.toggle_console(window, cx),
            "-" => {
                let scale = self.font_scale;
                self.set_font_scale(scale - 0.1, cx);
            }
            "=" | "+" => {
                let scale = self.font_scale;
                self.set_font_scale(scale + 0.1, cx);
            }
            "0" => self.set_font_scale(1.0, cx),
            "1" => self.set_page(Page::Installed, window, cx),
            "2" => self.set_page(Page::Upgrades, window, cx),
            "3" => self.set_page(Page::Discover, window, cx),
            "4" => self.set_page(Page::DesktopApps, window, cx),
            "5" => self.set_page(Page::Services, window, cx),
            "6" => self.set_page(Page::Doctor, window, cx),
            "7" => self.set_page(Page::Configuration, window, cx),
            "u" if keystroke.modifiers.shift && self.page == Page::Upgrades => {
                let upgrades = self.filtered_upgrades();
                self.upgrade_all(upgrades, false, window, cx);
            }
            _ => {}
        }
        cx.notify();
    }

    pub fn copy_text(&mut self, text: String, cx: &mut Context<Self>) {
        cx.write_to_clipboard(ClipboardItem::new_string(text));
        self.notice = l10n::text("已复制", "Copied").to_string();
        cx.notify();
    }

    pub fn copy_command_block(&mut self, id: String, text: String, cx: &mut Context<Self>) {
        cx.write_to_clipboard(ClipboardItem::new_string(text));
        self.copied_command_id = Some(id.clone());
        cx.notify();
        cx.spawn(async move |this, cx| {
            let executor = cx.background_executor().clone();
            executor.timer(Duration::from_secs(2)).await;
            let _ = this.update(cx, |this, cx| {
                if this.copied_command_id.as_deref() == Some(id.as_str()) {
                    this.copied_command_id = None;
                    cx.notify();
                }
            });
        })
        .detach();
    }

    pub fn input_edit(&self, target: InputTarget) -> TextEditState {
        self.input_edits[target.index()].synced(self.input(target))
    }

    pub fn click_input(
        &mut self,
        target: InputTarget,
        index: usize,
        select: bool,
        cx: &mut Context<Self>,
    ) {
        self.input_drag = Some(target);
        let value = self.input(target).to_string();
        let mut edit = self.input_edit(target);
        edit.click(&value, index, select);
        self.input_edits[target.index()] = edit;
        cx.notify();
    }

    pub fn drag_input(&mut self, target: InputTarget, index: usize, cx: &mut Context<Self>) {
        if self.input_drag != Some(target) {
            return;
        }
        let value = self.input(target).to_string();
        let mut edit = self.input_edit(target);
        edit.click(&value, index, true);
        self.input_edits[target.index()] = edit;
        cx.notify();
    }

    pub fn finish_input_drag(&mut self) {
        self.input_drag = None;
    }

    pub fn on_input_key(
        &mut self,
        target: InputTarget,
        event: &KeyDownEvent,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let keystroke = &event.keystroke;
        let value = self.input(target).to_string();
        let mut edit = self.input_edit(target);
        let multiline = target == InputTarget::BrewEnv;
        let select = keystroke.modifiers.shift;

        if keystroke.modifiers.control || keystroke.modifiers.platform {
            match keystroke.key.as_str() {
                "k" if target != InputTarget::CommandSearch => {
                    self.open_command_palette(false, window, cx);
                    window.prevent_default();
                    cx.stop_propagation();
                    cx.notify();
                    return;
                }
                "a" | "c" | "x" | "v" | "z" | "y" => {
                    self.apply_input_command(target, keystroke.key.as_str(), select, window, cx);
                    window.prevent_default();
                    cx.stop_propagation();
                    cx.notify();
                    return;
                }
                "home" | "end" => {
                    edit.move_document(&value, keystroke.key == "end", select);
                    self.input_edits[target.index()] = edit;
                    window.prevent_default();
                    cx.stop_propagation();
                    cx.notify();
                    return;
                }
                _ => return,
            }
        }

        let before = value.clone();
        let before_edit = edit;
        match keystroke.key.as_str() {
            "left" => edit.move_left(&value, select),
            "right" => edit.move_right(&value, select),
            "home" => edit.move_line(&value, false, select),
            "end" => edit.move_line(&value, true, select),
            "up" | "down" if multiline => {
                edit.move_vertical(&value, keystroke.key == "down", select)
            }
            "up" | "down" => {
                if target == InputTarget::CommandSearch {
                    let count = filter_commands(&self.command_query).len();
                    self.command_palette_index = next_command_index(
                        self.command_palette_index,
                        if keystroke.key == "down" { 1 } else { -1 },
                        count,
                    );
                    window.prevent_default();
                    cx.stop_propagation();
                    cx.notify();
                    return;
                }
                self.move_package_selection(target, keystroke.key == "down");
                cx.notify();
                return;
            }
            "tab" if target == InputTarget::CommandSearch => {
                return;
            }
            "backspace" => edit.delete(self.input_mut(target), false),
            "delete" => edit.delete(self.input_mut(target), true),
            "tab" if multiline => edit.insert(self.input_mut(target), "  "),
            "enter" => {
                match target {
                    InputTarget::Tap => {
                        let tap = self.tap_input.trim().to_string();
                        if valid_tap(&tap) && !self.task_phase.is_running() {
                            self.tap_input.clear();
                            self.input_edits[target.index()] = TextEditState::default();
                            self.run_write(
                                window,
                                cx,
                                format!("添加 Tap {tap}"),
                                vec!["tap".to_string(), tap],
                                AfterJob::ConfigTaps,
                            );
                        }
                    }
                    InputTarget::BrewEnv => edit.insert(self.input_mut(target), "\n"),
                    InputTarget::SavePath => self.submit_save_dialog(window, cx),
                    InputTarget::CommandSearch => {
                        let filtered = filter_commands(&self.command_query);
                        if let Some(action) = filtered
                            .get(self.command_palette_index)
                            .copied()
                            .or_else(|| filtered.first().copied())
                        {
                            self.run_command(action, window, cx);
                            window.prevent_default();
                            cx.stop_propagation();
                        }
                    }
                    InputTarget::BrewfilePath => self.submit_import_brewfile(window, cx),
                    _ => {}
                }
                cx.notify();
                return;
            }
            "escape" => {
                if matches!(
                    target,
                    InputTarget::InstalledSearch
                        | InputTarget::UpgradesSearch
                        | InputTarget::DiscoverSearch
                        | InputTarget::DesktopSearch
                ) {
                    edit.select_all(&value);
                    edit.take_selection(self.input_mut(target));
                }
            }
            _ => {
                if let Some(text) = &keystroke.key_char
                    && !text.is_empty()
                {
                    edit.insert(self.input_mut(target), text);
                }
            }
        }
        let changed = self.input(target) != before;
        let discover_changed =
            target == InputTarget::DiscoverSearch && self.discover_query != before;
        if changed {
            self.input_undo[target.index()].record(before, before_edit);
            if target == InputTarget::CommandSearch {
                self.command_palette_index = 0;
            }
        }
        self.input_edits[target.index()] = edit;
        self.ensure_selection();
        if discover_changed {
            self.schedule_discover_search(window, cx);
        }
        cx.notify();
    }

    fn schedule_discover_search(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.discover_search_generation = self.discover_search_generation.wrapping_add(1);
        let generation = self.discover_search_generation;
        let query = self.discover_query.clone();
        if query.is_empty() {
            self.discover_applied_query.clear();
            self.ensure_selection();
            return;
        }
        // Same 250ms debounce as official BrewUI; stale tasks are ignored via the
        // generation counter instead of firing a request per keystroke.
        cx.spawn_in(window, async move |this, cx| {
            cx.background_executor().timer(SEARCH_DEBOUNCE).await;
            let _ = this.update_in(cx, |this, window, cx| {
                if this.discover_search_generation != generation {
                    return;
                }
                this.discover_applied_query = query.clone();
                this.ensure_selection();
                if !query.trim().is_empty() && !this.discover_loaded && !this.discover_loading {
                    this.refresh_discover(false, window, cx);
                }
                cx.notify();
            });
        })
        .detach();
    }

    fn move_package_selection(&mut self, target: InputTarget, next: bool) {
        let (ids, selected): (Vec<String>, &mut String) = match target {
            InputTarget::InstalledSearch => (
                self.filtered_installed()
                    .iter()
                    .map(|pkg| pkg.key())
                    .collect(),
                &mut self.installed_selected,
            ),
            InputTarget::UpgradesSearch => (
                self.filtered_upgrades()
                    .iter()
                    .map(|pkg| pkg.key())
                    .collect(),
                &mut self.upgrades_selected,
            ),
            InputTarget::DiscoverSearch => (
                self.filtered_discover()
                    .iter()
                    .map(|pkg| pkg.id.clone())
                    .collect(),
                &mut self.discover_selected,
            ),
            InputTarget::DesktopSearch => (
                self.filtered_desktop()
                    .iter()
                    .map(|app| app.id.clone())
                    .collect(),
                &mut self.desktop_selected,
            ),
            _ => return,
        };
        if ids.is_empty() {
            selected.clear();
            return;
        }
        let current = ids.iter().position(|id| id == selected);
        let index = match (current, next) {
            (Some(index), true) => (index + 1).min(ids.len() - 1),
            (Some(index), false) => index.saturating_sub(1),
            (None, true) => 0,
            (None, false) => ids.len() - 1,
        };
        *selected = ids[index].clone();
    }

    fn input(&self, target: InputTarget) -> &str {
        match target {
            InputTarget::InstalledSearch => &self.installed_query,
            InputTarget::UpgradesSearch => &self.upgrades_query,
            InputTarget::DiscoverSearch => &self.discover_query,
            InputTarget::DesktopSearch => &self.desktop_query,
            InputTarget::Tap => &self.tap_input,
            InputTarget::Trust => &self.trust_input,
            InputTarget::BrewEnv => &self.brew_env_content,
            InputTarget::SavePath => &self.save_path,
            InputTarget::CommandSearch => &self.command_query,
            InputTarget::BrewfilePath => &self.brewfile_path,
        }
    }

    fn input_mut(&mut self, target: InputTarget) -> &mut String {
        match target {
            InputTarget::InstalledSearch => &mut self.installed_query,
            InputTarget::UpgradesSearch => &mut self.upgrades_query,
            InputTarget::DiscoverSearch => &mut self.discover_query,
            InputTarget::DesktopSearch => &mut self.desktop_query,
            InputTarget::Tap => &mut self.tap_input,
            InputTarget::Trust => &mut self.trust_input,
            InputTarget::BrewEnv => &mut self.brew_env_content,
            InputTarget::SavePath => &mut self.save_path,
            InputTarget::CommandSearch => &mut self.command_query,
            InputTarget::BrewfilePath => &mut self.brewfile_path,
        }
    }

    fn scroll_installed_to_key(&self, key: &str) -> bool {
        let items = self.filtered_installed();
        if let Some(index) = items.iter().position(|pkg| pkg.key() == key) {
            self.installed_scroll
                .scroll_to_item(index, ScrollStrategy::Center);
            true
        } else {
            false
        }
    }

    /// Selects a dependency/dependent from package detail, restores the unfiltered
    /// Installed view, and scrolls the left list so the selection is visible.
    pub fn select_installed_relation(&mut self, key: String, cx: &mut Context<Self>) {
        self.page = Page::Installed;
        self.installed_scope = 0;
        self.hide_dependencies = false;
        self.installed_query.clear();
        self.installed_selected = key.clone();
        self.pending_uninstall.clear();
        self.uninstall_blocked.clear();
        self.scroll_installed_to_key(&key);
        cx.notify();
    }

    pub fn ensure_selection(&mut self) {
        let installed = self.filtered_installed();
        let keys: Vec<String> = installed.iter().map(|p| p.key()).collect();
        if !keys.contains(&self.installed_selected) {
            self.installed_selected = keys.first().cloned().unwrap_or_default();
            self.pending_uninstall.clear();
            self.uninstall_blocked.clear();
        }
        let upgrades = self.filtered_upgrades();
        let upgrade_keys: Vec<String> = upgrades.iter().map(|p| p.key()).collect();
        if !upgrade_keys.contains(&self.upgrades_selected) {
            self.upgrades_selected = upgrade_keys.first().cloned().unwrap_or_default();
        }
        let discover = self.filtered_discover();
        let discover_ids: Vec<String> = discover.iter().map(|p| p.id.clone()).collect();
        if !discover_ids.contains(&self.discover_selected) {
            self.discover_selected = discover_ids.first().cloned().unwrap_or_default();
        }
        let desktop = self.filtered_desktop();
        let desktop_ids: Vec<String> = desktop.iter().map(|app| app.id.clone()).collect();
        if !desktop_ids.contains(&self.desktop_selected) {
            self.desktop_selected = desktop_ids.first().cloned().unwrap_or_default();
        }
    }

    pub fn selected_upgrade(&self) -> Option<LivePkg> {
        self.filtered_upgrades()
            .into_iter()
            .find(|p| p.key() == self.upgrades_selected)
            .or_else(|| self.filtered_upgrades().into_iter().next())
    }

    pub fn filtered_installed(&self) -> Vec<LivePkg> {
        let query = self.installed_query.trim().to_lowercase();
        let mut list: Vec<LivePkg> = self
            .packages
            .iter()
            .filter(|p| {
                scope_matches(self.installed_scope, &p.kind)
                    && (!self.hide_dependencies || p.installed_on_request)
                    && (query.is_empty()
                        || p.name.to_lowercase().contains(&query)
                        || p.full_name.to_lowercase().contains(&query)
                        || p.desc.to_lowercase().contains(&query))
            })
            .cloned()
            .collect();
        match self.installed_sort {
            1 => list.sort_by(|a, b| {
                b.install_time
                    .partial_cmp(&a.install_time)
                    .unwrap_or(std::cmp::Ordering::Equal)
            }),
            2 => list.sort_by(|a, b| {
                b.outdated
                    .cmp(&a.outdated)
                    .then_with(|| a.name.cmp(&b.name))
            }),
            _ => list.sort_by(|a, b| a.name.cmp(&b.name)),
        }
        list
    }

    pub fn filtered_upgrades(&self) -> Vec<LivePkg> {
        let query = self.upgrades_query.trim().to_lowercase();
        let mut list: Vec<LivePkg> = self
            .packages
            .iter()
            .filter(|p| {
                bulk_upgrade_eligible(p.outdated, p.pinned, p.is_self_managed())
                    && scope_matches(self.upgrades_scope, &p.kind)
                    && (query.is_empty()
                        || p.arg().to_lowercase().contains(&query)
                        || p.desc.to_lowercase().contains(&query))
            })
            .cloned()
            .collect();
        list.sort_by(|a, b| a.name.cmp(&b.name));
        list
    }

    pub fn selected_package(&self) -> Option<LivePkg> {
        self.filtered_installed()
            .into_iter()
            .find(|p| p.key() == self.installed_selected)
            .or_else(|| self.filtered_installed().into_iter().next())
    }

    pub fn dependents_of(&self, pkg: &LivePkg) -> Vec<LivePkg> {
        self.packages
            .iter()
            .filter(|candidate| {
                candidate.key() != pkg.key()
                    && candidate
                        .deps
                        .iter()
                        .any(|dependency| dependency == &pkg.name || dependency == &pkg.full_name)
            })
            .cloned()
            .collect()
    }

    pub fn outdated_count(&self) -> usize {
        self.packages
            .iter()
            .filter(|p| bulk_upgrade_eligible(p.outdated, p.pinned, p.is_self_managed()))
            .count()
    }

    fn sync_desktop_formula_flags(&mut self) {
        let formulae: Vec<(String, String, bool)> = self
            .packages
            .iter()
            .filter(|p| p.kind == "formula")
            .map(|p| (p.full_name.clone(), p.name.clone(), p.outdated))
            .collect();
        sync_desktop_formula_outdated(&mut self.desktop_apps, &formulae);
    }

    pub fn self_upgrade_package(&self) -> Option<LivePkg> {
        self.packages
            .iter()
            .find(|p| {
                p.kind == "formula"
                    && p.name == "brewui-desktop"
                    && p.outdated
                    && p.latest_version != self.dismissed_upgrade
            })
            .cloned()
    }

    pub fn filtered_services(&self) -> Vec<BrewService> {
        let mut out: Vec<BrewService> = self
            .services
            .iter()
            .filter(|s| match self.services_filter {
                1 => s.status == "started",
                2 => s.status != "started",
                _ => true,
            })
            .cloned()
            .collect();
        out.sort_by(|a, b| {
            let rank = |s: &BrewService| match s.status.as_str() {
                "error" => 0,
                "started" => 1,
                _ => 2,
            };
            rank(a).cmp(&rank(b)).then_with(|| a.name.cmp(&b.name))
        });
        out
    }

    pub fn selected_service(&self) -> Option<BrewService> {
        self.filtered_services()
            .into_iter()
            .find(|s| s.name == self.services_selected)
            .or_else(|| self.filtered_services().into_iter().next())
    }

    pub fn selected_desktop(&self) -> Option<DesktopApp> {
        self.filtered_desktop()
            .into_iter()
            .find(|app| app.id == self.desktop_selected)
            .or_else(|| self.filtered_desktop().into_iter().next())
    }

    pub fn filtered_desktop(&self) -> Vec<DesktopApp> {
        filtered_desktop_apps(
            &self.desktop_apps,
            &self.desktop_query,
            self.desktop_scope,
            self.desktop_category,
            self.desktop_sort,
        )
    }

    pub fn open_sideload_download(
        &mut self,
        id: &str,
        url: &str,
        source: &'static str,
        cx: &mut Context<BrewUi>,
    ) {
        let report = self
            .desktop_apps
            .iter_mut()
            .find(|app| app.id == id)
            .and_then(|app| app.sideload.as_mut())
            .map(|sideload| {
                sideload.download_count = Some(sideload.download_count.unwrap_or(0) + 1);
                (sideload.formula.clone(), sideload.version.clone())
            });
        if let Some((formula, version)) = report {
            host::report_sideload_download(formula, version, source);
        }
        cx.open_url(url);
        cx.notify();
    }

    pub fn filtered_discover(&self) -> Vec<CataloguePackage> {
        let searching = !self.discover_applied_query.trim().is_empty();
        let mut packages =
            host::search_catalogue(&self.discover_packages, &self.discover_applied_query);
        packages.retain(|pkg| match self.discover_kind.as_str() {
            "formula" | "cask" => pkg.kind == self.discover_kind,
            _ => true,
        });
        if searching {
            packages.truncate(50);
            return packages;
        }
        packages.sort_by(|a, b| {
            b.installs_30d
                .cmp(&a.installs_30d)
                .then_with(|| a.name.cmp(&b.name))
        });
        let formulae = packages
            .iter()
            .filter(|pkg| pkg.kind == "formula")
            .take(25)
            .cloned();
        let casks = packages
            .iter()
            .filter(|pkg| pkg.kind == "cask")
            .take(25)
            .cloned();
        formulae.chain(casks).collect()
    }

    pub fn selected_discover(&self) -> Option<CataloguePackage> {
        self.filtered_discover()
            .into_iter()
            .find(|p| p.id == self.discover_selected)
            .or_else(|| self.filtered_discover().into_iter().next())
    }

    pub fn current_finding(&self) -> Option<DoctorFinding> {
        self.doctor
            .as_ref()
            .and_then(|d| {
                d.findings
                    .get(self.doctor_selected.min(d.findings.len().saturating_sub(1)))
            })
            .cloned()
    }

    pub fn pkg_action_install(
        &mut self,
        pkg: CataloguePackage,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let label = format!("安装 {}", pkg.display_name);
        let mut argv = vec![
            "install".to_string(),
            format!("--{}", pkg.kind),
            pkg.full_name.clone(),
        ];
        if argv.len() < 3 {
            argv.push(pkg.name.clone());
        }
        self.run_write(window, cx, label, argv, AfterJob::Inventory);
    }

    pub fn pkg_action_uninstall(
        &mut self,
        pkg: LivePkg,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let label = format!("卸载 {}", pkg.name);
        let args = vec![
            "uninstall".to_string(),
            format!("--{}", pkg.kind),
            pkg.arg(),
        ];
        self.run_write(window, cx, label, args, AfterJob::Inventory);
    }

    pub fn pkg_action_upgrade(
        &mut self,
        pkg: LivePkg,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let label = format!("升级 {}", pkg.name);
        let args = vec!["upgrade".to_string(), format!("--{}", pkg.kind), pkg.arg()];
        self.run_write(window, cx, label, args, AfterJob::Inventory);
    }

    pub fn pkg_action_pin(
        &mut self,
        pkg: LivePkg,
        pin: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let label = format!("{} {}", if pin { "固定" } else { "取消固定" }, pkg.name);
        let key = pkg.key();
        let args = vec![
            if pin {
                "pin".to_string()
            } else {
                "unpin".to_string()
            },
            pkg.arg(),
        ];
        self.run_write(
            window,
            cx,
            label,
            args,
            AfterJob::PackagePin { key, pinned: pin },
        );
    }

    pub fn pkg_action_reinstall(
        &mut self,
        pkg: LivePkg,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let label = format!("重装 {}", pkg.name);
        let args = vec![
            "reinstall".to_string(),
            format!("--{}", pkg.kind),
            pkg.arg(),
        ];
        self.run_write(window, cx, label, args, AfterJob::Inventory);
    }

    pub fn upgrade_all(
        &mut self,
        list: Vec<LivePkg>,
        dry_run: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let (formulae, casks) = self.bulk_upgrade_inputs(&list);
        let plans = crate::commands::bulk_upgrade_plans(&formulae, &casks, dry_run);
        let mut queue: std::collections::VecDeque<Vec<String>> = plans.into();
        let Some(first) = queue.pop_front() else {
            return;
        };
        self.pending_upgrade_plans = queue;
        let label = bulk_upgrade_job_label(&first);
        self.run_write(window, cx, label, first, AfterJob::UpgradeRemainingCasks);
    }

    pub fn run_self_upgrade(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        self.run_write(
            window,
            cx,
            "升级 BrewUI 公式".to_string(),
            vec![
                "upgrade".to_string(),
                "--formula".to_string(),
                "brewui-desktop".to_string(),
            ],
            AfterJob::SelfUpgradeSecond,
        );
    }

    pub fn diagnose_desktop(&mut self, id: String, window: &mut Window, cx: &mut Context<Self>) {
        let Some(env) = self.require_env() else {
            return;
        };
        let id_for_job = id.clone();
        if self.console_auto_expand {
            self.console_expanded = true;
        }
        self.console_scroll.scroll_to_bottom();
        self.console_text = format!("$ ohos-app doctor {id} --json\n→ 执行中…");
        cx.notify();
        cx.spawn_in(window, async move |this, cx| {
            let env2 = env.clone();
            let id2 = id_for_job.clone();
            let result = cx
                .background_executor()
                .spawn(async move {
                    host::run_job_blocking(
                        &env2,
                        &[
                            "ohos-app".to_string(),
                            "doctor".to_string(),
                            id2,
                            "--json".to_string(),
                        ],
                        |_| {},
                    )
                })
                .await;
            let _ = this.update_in(cx, |this, _window, cx| {
                match result {
                    Ok(job) => {
                        let formatted = format_ohos_doctor(&job.output);
                        this.desktop_diagnosis = formatted.clone();
                        this.desktop_diagnosis_target = id.clone();
                        this.console_text = format!("$ ohos-app doctor {id} --json\n{formatted}");
                    }
                    Err(error) => {
                        this.desktop_diagnosis = format!("✕ 无法运行环境诊断：{error}");
                        this.desktop_diagnosis_target = id.clone();
                        this.console_text = format!("$ ohos-app doctor {id} --json\n✕ {error}");
                    }
                }
                cx.notify();
            });
        })
        .detach();
    }

    pub fn run_desktop_action(
        &mut self,
        app: DesktopApp,
        action: String,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let self_managed = app.is_self_managed();
        if !app.formula_installed
            || app.installed != Some(true)
            || self.task_phase.is_running()
            || self.desktop_loading
            || self.desktop_state_loading
            || (self_managed && action != "start")
        {
            return;
        }
        match action.as_str() {
            "start" if app.running == Some(true) => return,
            "stop" if app.running != Some(true) => return,
            "start" | "stop" | "uninstall" => {}
            _ => return,
        }
        let desktop_action = match action.as_str() {
            "start" => DesktopAppAction::Start,
            "stop" => DesktopAppAction::Stop,
            _ => DesktopAppAction::Uninstall,
        };
        let verb = match desktop_action {
            DesktopAppAction::Start => "启动",
            DesktopAppAction::Stop => "停止",
            _ => "从设备卸载",
        };
        let label = format!("{verb} {}", app.name);
        let mut command_args = vec!["ohos-app".to_string(), action.clone(), app.id.clone()];
        if action != "uninstall" {
            command_args.push("--json".to_string());
        }
        self.pending_desktop_uninstall.clear();
        self.desktop_error.clear();
        self.run_write(
            window,
            cx,
            label,
            command_args,
            AfterJob::DesktopAppDone {
                id: app.id,
                action: desktop_action,
            },
        );
    }

    pub fn confirm_desktop_uninstall(
        &mut self,
        app: DesktopApp,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.pending_desktop_uninstall != app.id {
            self.pending_desktop_uninstall = app.id;
            cx.notify();
            return;
        }
        self.run_desktop_action(app, "uninstall".to_string(), window, cx);
    }

    pub fn run_desktop_primary(
        &mut self,
        app: DesktopApp,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.task_phase.is_running() || self.desktop_loading || self.desktop_state_loading {
            return;
        }
        let steps = app.primary_steps();
        if steps.is_empty() {
            return;
        }
        self.pending_desktop_uninstall.clear();
        self.desktop_error.clear();
        self.run_desktop_steps(app.id, steps, false, window, cx);
    }

    fn run_desktop_steps(
        &mut self,
        id: String,
        steps: Vec<DesktopTaskStep>,
        formula_changed: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let Some((step, remaining)) = steps.split_first() else {
            return;
        };
        let completed = *step;
        let formula_changed = formula_changed || completed.changes_formula();
        let name = host::short_name(&id);
        let (verb, command_args) = match completed {
            DesktopTaskStep::InstallFormula => (
                l10n::text("安装 Formula", "Install formula"),
                vec!["install".to_string(), "--formula".to_string(), id.clone()],
            ),
            DesktopTaskStep::UpgradeFormula => (
                l10n::text("升级 Formula", "Upgrade formula"),
                vec!["upgrade".to_string(), "--formula".to_string(), id.clone()],
            ),
            DesktopTaskStep::Deploy => (
                l10n::text("部署到设备", "Deploy to device"),
                args(&["ohos-app", "install", id.as_str(), "--json"]),
            ),
            DesktopTaskStep::Start => (
                l10n::text("启动", "Open"),
                args(&["ohos-app", "start", id.as_str(), "--json"]),
            ),
            DesktopTaskStep::UninstallDevice => (
                l10n::text("从设备卸载", "Uninstall from device"),
                args(&["ohos-app", "uninstall", id.as_str()]),
            ),
            DesktopTaskStep::UninstallFormula => (
                l10n::text("卸载 Formula", "Uninstall formula"),
                vec!["uninstall".to_string(), "--formula".to_string(), id.clone()],
            ),
        };
        self.run_write(
            window,
            cx,
            format!("{verb} {name}"),
            command_args,
            AfterJob::DesktopSequence {
                id,
                steps: remaining.to_vec(),
                completed,
                formula_changed,
            },
        );
    }

    pub fn confirm_desktop_complete_uninstall(
        &mut self,
        app: DesktopApp,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.desktop_loading {
            return;
        }
        let key = format!("complete:{}", app.id);
        if self.pending_desktop_uninstall != key {
            self.pending_desktop_uninstall = key;
            cx.notify();
            return;
        }
        let steps = app.complete_uninstall_steps();
        self.pending_desktop_uninstall.clear();
        if steps.is_empty() {
            cx.notify();
            return;
        }
        self.desktop_error.clear();
        self.run_desktop_steps(app.id, steps, false, window, cx);
    }

    pub fn install_desktop(
        &mut self,
        app: DesktopApp,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if !app.can_install
            || !app.formula_installed
            || app.installed.is_none()
            || app.state == "device_newer"
            || self.task_phase.is_running()
            || self.desktop_loading
            || self.desktop_state_loading
        {
            return;
        }
        let label = format!("{} {}", l10n::text("重新部署", "Redeploy"), app.name);
        let command_args = args(&["ohos-app", "install", app.id.as_str(), "--json"]);
        self.run_write(
            window,
            cx,
            label,
            command_args,
            AfterJob::DesktopAppDone {
                id: app.id,
                action: DesktopAppAction::Install,
            },
        );
    }

    pub fn doctor_fix(&mut self, command: String, window: &mut Window, cx: &mut Context<Self>) {
        let Some(args) = doctor_fix_args(&command) else {
            return;
        };
        self.run_doctor_fix_args(args, window, cx);
    }

    pub fn run_doctor_fix_args(
        &mut self,
        args: Vec<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        self.run_write(
            window,
            cx,
            "执行 Doctor 修复".to_string(),
            args,
            AfterJob::Doctor,
        );
    }

    pub fn trust_change(&mut self, grant: bool, window: &mut Window, cx: &mut Context<Self>) {
        let target = self.trust_input.trim().to_string();
        if !valid_trust(&target) || self.task_phase.is_running() {
            return;
        }
        let cmd = if grant { "trust" } else { "untrust" };
        let mut args = vec![cmd.to_string()];
        if target.split('/').count() == 3 {
            args.push("--formula".to_string());
        }
        args.push(target.clone());
        let label = format!("{} {target}", if grant { "信任" } else { "撤销信任" });
        self.run_write(window, cx, label, args, AfterJob::Config);
    }
}

#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct SavedWindow {
    pub state: String,
    pub left: f32,
    pub top: f32,
    pub width: f32,
    pub height: f32,
}

pub const WINDOW_PREFS_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-window.json";

fn read_panel_width(path: &str, default: f32, panel: PanelKind) -> f32 {
    std::fs::read_to_string(path)
        .ok()
        .and_then(|text| text.trim().parse::<f32>().ok())
        .filter(|width| width.is_finite())
        .map(|width| clamp_width(panel, width))
        .unwrap_or(default)
}

fn capture_window_bounds(window: &Window) -> Option<SavedWindow> {
    let (state, bounds) = match window.inner_window_bounds() {
        WindowBounds::Windowed(b) => ("windowed", b),
        WindowBounds::Maximized(b) => ("maximized", b),
        WindowBounds::Fullscreen(b) => ("fullscreen", b),
    };
    if f32::from(bounds.size.width) < 100.0 || f32::from(bounds.size.height) < 100.0 {
        return None;
    }
    Some(SavedWindow {
        state: state.to_string(),
        left: f32::from(bounds.origin.x),
        top: f32::from(bounds.origin.y),
        width: f32::from(bounds.size.width),
        height: f32::from(bounds.size.height),
    })
}

fn write_window_bounds(saved: &SavedWindow) {
    if let Ok(json) = serde_json::to_string(saved) {
        let _ = std::fs::write(WINDOW_PREFS_PATH, json);
    }
}

fn scope_matches(scope: usize, kind: &str) -> bool {
    match scope {
        1 => kind == "formula",
        2 => kind == "cask",
        _ => true,
    }
}

fn args(items: &[&str]) -> Vec<String> {
    items.iter().map(|s| (*s).to_string()).collect()
}

pub fn display_command(args: &[String]) -> String {
    let mut out = if matches!(
        args.first().map(String::as_str),
        Some("ohos-app" | "ohos-hap" | "brew-services")
    ) {
        args.iter()
            .map(|s| shell_quote(s))
            .collect::<Vec<_>>()
            .join(" ")
    } else {
        let mut text = "brew".to_string();
        for arg in args {
            text.push(' ');
            text.push_str(&shell_quote(arg));
        }
        text
    };
    if out.is_empty() {
        out = "brew".to_string();
    }
    out
}

fn shell_quote(arg: &str) -> String {
    if !arg.is_empty()
        && arg.bytes().all(|b| {
            b.is_ascii_alphanumeric()
                || matches!(
                    b,
                    b'_' | b'@' | b'%' | b'+' | b'=' | b':' | b',' | b'.' | b'/' | b'-'
                )
        })
    {
        arg.to_string()
    } else {
        format!("'{}'", arg.replace('\'', "'\\''"))
    }
}

pub fn valid_tap(name: &str) -> bool {
    let parts: Vec<&str> = name.split('/').collect();
    parts.len() == 2 && parts.iter().all(|p| valid_segment(p))
}

pub fn valid_trust(name: &str) -> bool {
    let parts: Vec<&str> = name.split('/').collect();
    (parts.len() == 2 || parts.len() == 3) && parts.iter().all(|p| valid_segment(p))
}

fn valid_segment(segment: &str) -> bool {
    let mut chars = segment.bytes();
    let Some(first) = chars.next() else {
        return false;
    };
    if !first.is_ascii_alphanumeric() {
        return false;
    }
    chars.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'_' | b'.' | b'@' | b'-'))
}

pub(crate) use crate::commands::doctor_fix_args;

fn valid_package_name(name: &str) -> bool {
    let parts: Vec<&str> = name.split('/').collect();
    if parts.is_empty() || parts.len() > 3 {
        return false;
    }
    parts.iter().all(|p| valid_segment(p))
}

pub fn version_text(version: &str, code: i64) -> String {
    if version.is_empty() && code <= 0 {
        "—".to_string()
    } else if version.is_empty() {
        format!("({code})")
    } else {
        format!("{version} ({code})")
    }
}

pub fn format_ohos_doctor(json: &str) -> String {
    let text = json.trim();
    if text.is_empty() {
        return "诊断没有返回内容。".to_string();
    }
    let raw = text
        .lines()
        .rev()
        .map(str::trim)
        .find(|line| line.starts_with('{'))
        .unwrap_or(text);
    let Ok(value) = serde_json::from_str::<serde_json::Value>(raw) else {
        return text.to_string();
    };
    if let Some(error) = value.get("error") {
        let detail = error
            .get("detail")
            .and_then(|v| v.as_str())
            .or_else(|| error.get("code").and_then(|v| v.as_str()))
            .unwrap_or("诊断失败");
        let mut out = format!("✗ {detail}");
        append_doctor_fix(&mut out, error.get("fix"));
        return out;
    }
    let Some(checks) = value.get("checks").and_then(|v| v.as_array()) else {
        return text.to_string();
    };
    let mut lines = Vec::new();
    for check in checks {
        let status = check.get("status").and_then(|v| v.as_str()).unwrap_or("");
        let icon = match status {
            "ok" => "✓",
            "warn" => "!",
            "skipped" => "-",
            _ => "✗",
        };
        let title = check.get("title").and_then(|v| v.as_str()).unwrap_or("");
        let summary = check.get("summary").and_then(|v| v.as_str()).unwrap_or("");
        let mut line = format!("[{icon}] {title}");
        if !summary.is_empty() {
            line.push('：');
            line.push_str(summary);
        }
        lines.push(line);
        if status != "ok" {
            if let Some(detail) = check
                .get("detail")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            {
                lines.push(format!("    {detail}"));
            }
            if let Some(fix) = check.get("fix") {
                let mut fix_lines = String::new();
                append_doctor_fix(&mut fix_lines, Some(fix));
                if !fix_lines.is_empty() {
                    lines.push(fix_lines);
                }
            }
        }
    }
    let ready = value
        .get("ready")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    lines.push(if ready {
        "全部就绪".to_string()
    } else {
        "存在需要处理的问题，请按提示操作后重试。".to_string()
    });
    lines.join("\n")
}

fn append_doctor_fix(out: &mut String, fix: Option<&serde_json::Value>) {
    let Some(fix) = fix else { return };
    if let Some(command) = fix
        .get("command")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
    {
        out.push_str(&format!("\n    执行: {command}"));
    }
    if let Some(steps) = fix.get("steps").and_then(|v| v.as_array()) {
        for (index, step) in steps.iter().enumerate() {
            if let Some(text) = step.as_str() {
                out.push_str(&format!("\n    {}. {text}", index + 1));
            }
        }
    }
}

trait StringExt {
    fn if_empty(self, fallback: &str) -> String;
}

impl StringExt for String {
    fn if_empty(self, fallback: &str) -> String {
        if self.is_empty() {
            fallback.to_string()
        } else {
            self
        }
    }
}
