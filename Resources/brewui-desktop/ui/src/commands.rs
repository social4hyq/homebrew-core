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
            Self::GoDoctor => l10n::text("诊断", "Doctor"),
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

pub fn bulk_upgrade_plans(
    formulae: &[String],
    casks: &[String],
    dry_run: bool,
) -> Vec<Vec<String>> {
    let mut plans = Vec::new();
    for (kind, names) in [("formula", formulae), ("cask", casks)] {
        if names.is_empty() {
            continue;
        }
        let mut args = vec!["upgrade".to_string()];
        if dry_run {
            args.push("--dry-run".to_string());
        }
        args.push(format!("--{kind}"));
        args.extend(names.iter().cloned());
        plans.push(args);
    }
    plans
}

pub fn bulk_upgrade_command_lines(formulae: &[String], casks: &[String]) -> Vec<String> {
    bulk_upgrade_plans(formulae, casks, false)
        .into_iter()
        .map(|args| format!("brew {}", args.join(" ")))
        .collect()
}

fn valid_fix_package(target: &str) -> bool {
    let bytes = target.as_bytes();
    if bytes.is_empty() || bytes.len() > 256 {
        return false;
    }
    let lower = target.to_ascii_lowercase();
    if lower.ends_with(".rb") || lower.ends_with(".json") {
        return false;
    }
    let segments: Vec<&str> = target.split('/').collect();
    if segments.is_empty() || segments.len() > 3 {
        return false;
    }
    for segment in &segments {
        if segment.is_empty() || *segment == "." || *segment == ".." {
            return false;
        }
        let mut chars = segment.bytes();
        let Some(first) = chars.next() else {
            return false;
        };
        if !first.is_ascii_alphanumeric() {
            return false;
        }
        if !chars
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'+' | b'_' | b'.' | b'@' | b'-'))
        {
            return false;
        }
    }
    true
}

pub fn valid_fix_argv(values: &[&str]) -> bool {
    let Some(sub) = values.first().copied() else {
        return false;
    };
    match sub {
        "update" => values == ["update"] || values == ["update", "--quiet"],
        "cleanup" => values == ["cleanup"] || values == ["cleanup", "--prune=all"],
        "link" | "unlink" => {
            let names = &values[1..];
            !names.is_empty() && names.len() <= 20 && names.iter().all(|n| valid_fix_package(n))
        }
        "install" => {
            let rest = &values[1..];
            let names = match rest.first().copied() {
                Some("--formula" | "--cask") => &rest[1..],
                _ => rest,
            };
            if names.is_empty() || names.len() > 20 || !names.iter().all(|n| valid_fix_package(n)) {
                return false;
            }
            names.iter().all(|n| matches!(n.split('/').count(), 1 | 3))
        }
        _ => false,
    }
}

pub fn doctor_fix_args(command: &str) -> Option<Vec<String>> {
    let trimmed = command.trim();
    let rest = trimmed.strip_prefix("brew ")?;
    if rest.chars().any(|c| {
        matches!(
            c,
            '\n' | '\r' | ';' | '|' | '&' | '<' | '>' | '$' | '`' | '\\'
        )
    }) {
        return None;
    }
    let parts: Vec<&str> = rest.split_whitespace().collect();
    if parts.is_empty() || !valid_fix_argv(&parts) {
        return None;
    }
    Some(parts.iter().map(|s| (*s).to_string()).collect())
}

pub fn doctor_remediation_prose(text: &str, commands: &[String]) -> String {
    let mut kept: Vec<&str> = Vec::new();
    for line in text.lines() {
        let t = line.trim();
        if t.starts_with("You can solve this by running:") || commands.iter().any(|c| c == t) {
            continue;
        }
        if t.is_empty() && kept.last().is_some_and(|last| last.trim().is_empty()) {
            continue;
        }
        kept.push(line.trim_end());
    }
    while kept.first().is_some_and(|line| line.trim().is_empty()) {
        kept.remove(0);
    }
    while kept.last().is_some_and(|line| line.trim().is_empty()) {
        kept.pop();
    }
    kept.join("\n")
}

pub fn group_brew_config(entries: &[(String, String)]) -> Vec<(u8, Vec<(String, String)>)> {
    const HOME_KEYS: &[&str] = &[
        "HOMEBREW_VERSION",
        "ORIGIN",
        "HEAD",
        "Last commit",
        "Branch",
        "Core tap JSON",
        "Core cask tap JSON",
        "HOMEBREW_PREFIX",
        "Homebrew Ruby",
    ];
    const BUILD_KEYS: &[&str] = &[
        "HOMEBREW_CASK_OPTS",
        "HOMEBREW_DOWNLOAD_CONCURRENCY",
        "HOMEBREW_MAKE_JOBS",
        "HOMEBREW_FORBID_PACKAGES_FROM_PATHS",
    ];
    let mut groups: [Vec<(String, String)>; 3] = [Vec::new(), Vec::new(), Vec::new()];
    for (k, v) in entries {
        let idx = if HOME_KEYS.contains(&k.as_str()) {
            0
        } else if BUILD_KEYS.contains(&k.as_str()) {
            2
        } else {
            1
        };
        groups[idx].push((k.clone(), v.clone()));
    }
    groups
        .into_iter()
        .enumerate()
        .filter(|(_, rows)| !rows.is_empty())
        .map(|(i, rows)| (i as u8, rows))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{
        CommandAction, bulk_upgrade_command_lines, bulk_upgrade_plans, cleanup_args,
        doctor_fix_args, doctor_remediation_prose, filter_commands, group_brew_config,
        next_command_index,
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
    fn bulk_upgrade_commands_are_exact_and_untruncated() {
        let f = vec!["git".to_string(), "rust".to_string()];
        assert_eq!(
            bulk_upgrade_command_lines(&f, &[]),
            vec!["brew upgrade --formula git rust".to_string()]
        );
        let many: Vec<String> = (0..6).map(|i| format!("pkg{i}")).collect();
        let mixed = bulk_upgrade_command_lines(&many, &["codex".to_string()]);
        assert_eq!(mixed.len(), 2);
        assert_eq!(
            mixed[0],
            "brew upgrade --formula pkg0 pkg1 pkg2 pkg3 pkg4 pkg5".to_string()
        );
        assert_eq!(mixed[1], "brew upgrade --cask codex".to_string());
        assert!(bulk_upgrade_command_lines(&[], &[]).is_empty());

        let dry = bulk_upgrade_plans(&f, &[], true);
        assert_eq!(dry.len(), 1);
        assert_eq!(dry[0][..3], ["upgrade", "--dry-run", "--formula"]);
    }

    #[test]
    fn doctor_fix_args_cover_sanctioned_remediations_only() {
        assert_eq!(
            doctor_fix_args("brew link dotnet@11"),
            Some(vec!["link".to_string(), "dotnet@11".to_string()])
        );
        assert!(doctor_fix_args("brew install eigen icu4c@79 libunwind plutovg").is_some());
        assert!(doctor_fix_args("brew install --formula libnghttp2 libngtcp2").is_some());
        assert!(doctor_fix_args("brew install --cask codex").is_some());
        assert!(doctor_fix_args("brew cleanup --prune=all").is_some());
        assert!(doctor_fix_args("brew update").is_some());

        assert!(doctor_fix_args("sudo brew link x").is_none());
        assert!(doctor_fix_args("brew install --force x").is_none());
        assert!(doctor_fix_args("brew uninstall x").is_none());
        assert!(doctor_fix_args("brew tap user/tap").is_none());
        assert!(doctor_fix_args("brew link a; rm -rf x").is_none());
        assert!(doctor_fix_args("brew link a\nbrew uninstall b").is_none());
        assert!(doctor_fix_args("brew install foo/bar").is_none());
        assert!(doctor_fix_args("brew install").is_none());
    }

    #[test]
    fn doctor_prose_and_config_grouping_are_clean() {
        let cmds = vec!["brew link dotnet@11".to_string()];
        let text = "You have unlinked kegs:\n  foo\nYou can solve this by running:\n  brew link dotnet@11\n";
        assert_eq!(
            doctor_remediation_prose(text, &cmds),
            "You have unlinked kegs:\n  foo"
        );

        let entries = vec![
            ("HOMEBREW_VERSION".to_string(), "7.0".to_string()),
            ("CPU".to_string(), "arm64".to_string()),
            ("HOMEBREW_MAKE_JOBS".to_string(), "8".to_string()),
        ];
        let groups = group_brew_config(&entries);
        assert_eq!(groups.len(), 3);
        assert_eq!(groups[0].0, 0);
        assert_eq!(groups[1].0, 1);
        assert_eq!(groups[2].0, 2);
    }
}
