#[derive(Clone, Copy, PartialEq, Eq)]
pub enum CommandAction {
    Refresh,
    Brewfile,
    CleanupPreview,
    Documentation,
    Feedback,
    Shortcuts,
    Console,
}

impl CommandAction {
    pub const ALL: [Self; 7] = [
        Self::Refresh,
        Self::Brewfile,
        Self::CleanupPreview,
        Self::Documentation,
        Self::Feedback,
        Self::Shortcuts,
        Self::Console,
    ];

    pub fn label(self) -> &'static str {
        match self {
            Self::Refresh => "刷新全部数据",
            Self::Brewfile => "导出 Brewfile",
            Self::CleanupPreview => "预览缓存清理",
            Self::Documentation => "Homebrew 文档",
            Self::Feedback => "反馈问题",
            Self::Shortcuts => "键盘快捷键",
            Self::Console => "展开或收起控制台",
        }
    }

    pub fn shortcut(self) -> &'static str {
        match self {
            Self::Refresh => "Ctrl/Cmd R",
            Self::Brewfile => "",
            Self::CleanupPreview => "",
            Self::Documentation => "",
            Self::Feedback => "",
            Self::Shortcuts => "Ctrl/Cmd K",
            Self::Console => "Ctrl/Cmd `",
        }
    }
}

pub fn next_command_index(current: usize, direction: isize) -> usize {
    let count = CommandAction::ALL.len() as isize;
    (current as isize + direction).rem_euclid(count) as usize
}

#[cfg(test)]
mod tests {
    use super::{CommandAction, next_command_index};

    #[test]
    fn command_navigation_wraps_in_both_directions() {
        assert_eq!(next_command_index(0, -1), CommandAction::ALL.len() - 1);
        assert_eq!(next_command_index(CommandAction::ALL.len() - 1, 1), 0);
        assert_eq!(next_command_index(2, 1), 3);
    }

    #[test]
    fn every_command_has_a_label() {
        assert!(
            CommandAction::ALL
                .iter()
                .all(|action| !action.label().is_empty())
        );
    }
}
