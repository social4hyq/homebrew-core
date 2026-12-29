use crate::l10n;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum CommandAction {
    GoInstalled,
    GoUpgrades,
    GoDiscover,
    GoDesktopApps,
    GoServices,
    GoDoctor,
    GoConfig,
    Refresh,
    UpgradeAll,
    Find,
    SelectAll,
    Copy,
    Cut,
    Paste,
    Undo,
    Redo,
    Console,
    AutoExpandConsole,
    FontBigger,
    FontSmaller,
    FontReset,
    Brewfile,
    ImportBrewfile,
    SaveConsole,
    CleanupPreview,
    CancelTask,
    Documentation,
    Feedback,
    Shortcuts,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum ActionGroup {
    Packages,
    Navigation,
    Edit,
    View,
    Tools,
    Help,
}

impl CommandAction {
    pub const ALL: [Self; 29] = [
        Self::Refresh,
        Self::UpgradeAll,
        Self::GoInstalled,
        Self::GoUpgrades,
        Self::GoDiscover,
        Self::GoDesktopApps,
        Self::GoServices,
        Self::GoDoctor,
        Self::GoConfig,
        Self::Find,
        Self::SelectAll,
        Self::Copy,
        Self::Cut,
        Self::Paste,
        Self::Undo,
        Self::Redo,
        Self::Console,
        Self::AutoExpandConsole,
        Self::FontBigger,
        Self::FontSmaller,
        Self::FontReset,
        Self::Brewfile,
        Self::ImportBrewfile,
        Self::SaveConsole,
        Self::CleanupPreview,
        Self::CancelTask,
        Self::Documentation,
        Self::Feedback,
        Self::Shortcuts,
    ];

    pub fn label(self) -> &'static str {
        match self {
            Self::GoInstalled => l10n::text("已安装", "Installed"),
            Self::GoUpgrades => l10n::text("升级", "Upgrades"),
            Self::GoDiscover => l10n::text("发现", "Discover"),
            Self::GoDesktopApps => l10n::text("桌面应用", "Desktop Apps"),
            Self::GoServices => l10n::text("服务", "Services"),
            Self::GoDoctor => l10n::text("Doctor 诊断", "Doctor"),
            Self::GoConfig => l10n::text("配置", "Configuration"),
            Self::Refresh => l10n::text("刷新", "Refresh"),
            Self::UpgradeAll => l10n::text("全部升级", "Upgrade All"),
            Self::Find => l10n::text("查找", "Find"),
            Self::SelectAll => l10n::text("全选", "Select All"),
            Self::Copy => l10n::text("复制", "Copy"),
            Self::Cut => l10n::text("剪切", "Cut"),
            Self::Paste => l10n::text("粘贴", "Paste"),
            Self::Undo => l10n::text("撤销", "Undo"),
            Self::Redo => l10n::text("重做", "Redo"),
            Self::Console => l10n::text("显示/隐藏控制台", "Toggle Console"),
            Self::AutoExpandConsole => l10n::text("自动展开控制台", "Expand Console Automatically"),
            Self::FontBigger => l10n::text("放大界面文字", "Make Text Bigger"),
            Self::FontSmaller => l10n::text("缩小界面文字", "Make Text Smaller"),
            Self::FontReset => l10n::text("恢复默认字号", "Actual Size"),
            Self::Brewfile => l10n::text("导出 Brewfile…", "Save Brewfile…"),
            Self::ImportBrewfile => l10n::text("从 Brewfile 安装…", "Install from Brewfile…"),
            Self::SaveConsole => l10n::text("保存控制台输出…", "Save Console Output…"),
            Self::CleanupPreview => l10n::text("清理 Homebrew…", "Clean Up Homebrew…"),
            Self::CancelTask => l10n::text("取消当前任务", "Cancel Current Task"),
            Self::Documentation => l10n::text("Homebrew 文档", "Homebrew Documentation"),
            Self::Feedback => l10n::text("反馈问题…", "Report an Issue…"),
            Self::Shortcuts => l10n::text("键盘快捷键", "Keyboard Shortcuts"),
        }
    }

    pub fn group(self) -> ActionGroup {
        match self {
            Self::Refresh | Self::UpgradeAll => ActionGroup::Packages,
            Self::GoInstalled
            | Self::GoUpgrades
            | Self::GoDiscover
            | Self::GoDesktopApps
            | Self::GoServices
            | Self::GoDoctor
            | Self::GoConfig => ActionGroup::Navigation,
            Self::Find
            | Self::SelectAll
            | Self::Copy
            | Self::Cut
            | Self::Paste
            | Self::Undo
            | Self::Redo => ActionGroup::Edit,
            Self::Console
            | Self::AutoExpandConsole
            | Self::FontBigger
            | Self::FontSmaller
            | Self::FontReset => ActionGroup::View,
            Self::Brewfile
            | Self::ImportBrewfile
            | Self::SaveConsole
            | Self::CleanupPreview
            | Self::CancelTask => ActionGroup::Tools,
            Self::Documentation | Self::Feedback | Self::Shortcuts => ActionGroup::Help,
        }
    }

    pub fn group_label(self) -> &'static str {
        match self.group() {
            ActionGroup::Packages => l10n::text("软件包", "Packages"),
            ActionGroup::Navigation => l10n::text("导航", "Navigate"),
            ActionGroup::Edit => l10n::text("编辑", "Edit"),
            ActionGroup::View => l10n::text("视图", "View"),
            ActionGroup::Tools => l10n::text("工具", "Tools"),
            ActionGroup::Help => l10n::text("帮助", "Help"),
        }
    }

    pub fn shortcut(self) -> &'static str {
        match self {
            Self::GoInstalled => "Ctrl+1",
            Self::GoUpgrades => "Ctrl+2",
            Self::GoDiscover => "Ctrl+3",
            Self::GoDesktopApps => "Ctrl+4",
            Self::GoServices => "Ctrl+5",
            Self::GoDoctor => "Ctrl+6",
            Self::GoConfig => "Ctrl+7",
            Self::Refresh => "Ctrl+R",
            Self::UpgradeAll => "Ctrl+Shift+U",
            Self::Find => "Ctrl+F",
            Self::SelectAll => "Ctrl+A",
            Self::Copy => "Ctrl+C",
            Self::Cut => "Ctrl+X",
            Self::Paste => "Ctrl+V",
            Self::Undo => "Ctrl+Z",
            Self::Redo => "Ctrl+Shift+Z",
            Self::Console => "Ctrl+`",
            Self::FontBigger => "Ctrl+=",
            Self::FontSmaller => "Ctrl+-",
            Self::FontReset => "Ctrl+0",
            Self::SaveConsole => "Ctrl+S",
            Self::CancelTask => "",
            Self::Shortcuts => "",
            _ => "",
        }
    }

    fn keywords(self) -> &'static str {
        match self {
            Self::GoInstalled => "installed formulae casks",
            Self::GoUpgrades => "upgrades update outdated",
            Self::GoDiscover => "discover search browse catalogue",
            Self::GoDesktopApps => "desktop apps sideload",
            Self::GoServices => "services daemons",
            Self::GoDoctor => "doctor diagnose health",
            Self::GoConfig => "configuration settings preferences taps trust",
            Self::Refresh => "refresh reload sync update index",
            Self::UpgradeAll => "upgrade all update packages",
            Self::Console => "console terminal log panel show hide",
            Self::CleanupPreview => "cleanup clean cache prune clear disk",
            Self::Brewfile => "brewfile export bundle dump save",
            Self::ImportBrewfile => "brewfile import bundle install restore",
            Self::Documentation => "docs help documentation website",
            Self::Feedback => "issue bug report feedback github",
            _ => "",
        }
    }

    pub fn matches(self, query: &str) -> bool {
        let query = query.trim().to_lowercase();
        if query.is_empty() {
            return true;
        }
        self.label().to_lowercase().contains(&query)
            || self.keywords().contains(&query)
            || self.group_label().to_lowercase().contains(&query)
    }
}

pub fn filter_commands(query: &str) -> Vec<CommandAction> {
    CommandAction::ALL
        .into_iter()
        .filter(|action| action.matches(query))
        .collect()
}

pub fn next_command_index(current: usize, direction: isize, count: usize) -> usize {
    if count == 0 {
        return 0;
    }
    (current as isize + direction).rem_euclid(count as isize) as usize
}

pub fn cleanup_args(prune_all: bool, dry_run: bool) -> Vec<String> {
    let mut args = vec!["cleanup".to_string()];
    if dry_run {
        args.push("--dry-run".to_string());
    }
    if prune_all {
        args.push("--prune=all".to_string());
    }
    args
}

pub fn bulk_upgrade_display(formulae: &[String], casks: &[String]) -> String {
    fn compact(names: &[String]) -> String {
        if names.len() <= 4 {
            names.join(" ")
        } else {
            format!("{} …", names[..4].join(" "))
        }
    }
    match (formulae.is_empty(), casks.is_empty()) {
        (false, true) => format!("brew upgrade --formula {}", compact(formulae)),
        (true, false) => format!("brew upgrade --cask {}", compact(casks)),
        _ => "brew upgrade".to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::{
        CommandAction, bulk_upgrade_display, cleanup_args, filter_commands, next_command_index,
    };

    #[test]
    fn command_navigation_wraps_within_filtered_count() {
        assert_eq!(next_command_index(0, -1, 3), 2);
        assert_eq!(next_command_index(2, 1, 3), 0);
        assert_eq!(next_command_index(5, 1, 0), 0);
    }

    #[test]
    fn every_command_has_a_label() {
        assert!(
            CommandAction::ALL
                .iter()
                .all(|action| !action.label().is_empty())
        );
    }

    #[test]
    fn command_filter_matches_english_and_chinese_and_handles_empty() {
        assert_eq!(filter_commands("").len(), CommandAction::ALL.len());
        assert_eq!(filter_commands("   ").len(), CommandAction::ALL.len());
        let cleanup = filter_commands("CLEANUP");
        assert!(cleanup.contains(&CommandAction::CleanupPreview));
        let zh = filter_commands("Brewfile");
        assert!(zh.contains(&CommandAction::Brewfile));
        assert!(zh.contains(&CommandAction::ImportBrewfile));
        assert!(filter_commands("no-such-brewui-command-xyz").is_empty());
    }

    #[test]
    fn cleanup_args_match_host_allowlist_shapes() {
        assert_eq!(cleanup_args(false, true), ["cleanup", "--dry-run"]);
        assert_eq!(
            cleanup_args(true, true),
            ["cleanup", "--dry-run", "--prune=all"]
        );
        assert_eq!(cleanup_args(false, false), ["cleanup"]);
        assert_eq!(cleanup_args(true, false), ["cleanup", "--prune=all"]);
    }

    #[test]
    fn bulk_upgrade_command_reflects_kind_scope() {
        let f = vec!["git".to_string(), "rust".to_string()];
        assert_eq!(
            bulk_upgrade_display(&f, &[]),
            "brew upgrade --formula git rust"
        );
        let c = vec!["codex".to_string()];
        assert_eq!(bulk_upgrade_display(&[], &c), "brew upgrade --cask codex");
        assert_eq!(bulk_upgrade_display(&f, &c), "brew upgrade");
        assert_eq!(bulk_upgrade_display(&[], &[]), "brew upgrade");
    }
}
