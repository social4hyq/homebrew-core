#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum TaskPhase {
    Idle,
    Running,
    Done,
    Failed,
    Cancelled,
}

impl TaskPhase {
    pub fn is_running(self) -> bool {
        self == TaskPhase::Running
    }
}

pub fn middle_truncate(input: &str, max_chars: usize) -> String {
    let chars: Vec<char> = input.chars().collect();
    if max_chars < 5 || chars.len() <= max_chars {
        return input.to_string();
    }
    let head = (max_chars - 1) / 2;
    let tail = max_chars - 1 - head;
    format!(
        "{}…{}",
        chars[..head].iter().collect::<String>(),
        chars[chars.len() - tail..].iter().collect::<String>()
    )
}

pub fn compact_console_layout(viewport_width: f32) -> bool {
    viewport_width < 1280.0
}

use crate::terminal::AnsiSpan;
use std::collections::BTreeSet;
use std::ops::Range;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TextSelection {
    anchor: usize,
    head: usize,
}

impl TextSelection {
    pub fn new(anchor: usize, head: usize, text: &str) -> Option<Self> {
        let selection = Self {
            anchor: clamp_boundary(text, anchor),
            head: clamp_boundary(text, head),
        };
        (selection.anchor != selection.head).then_some(selection)
    }

    pub fn clamped_to(self, text: &str) -> Option<Self> {
        Self::new(self.anchor, self.head, text)
    }

    pub fn range(self) -> Range<usize> {
        self.anchor.min(self.head)..self.anchor.max(self.head)
    }
}

fn clamp_boundary(text: &str, index: usize) -> usize {
    let mut index = index.min(text.len());
    while !text.is_char_boundary(index) {
        index -= 1;
    }
    index
}

pub fn highlight_boundaries(
    spans: &[AnsiSpan],
    selection: Option<&Range<usize>>,
    text: &str,
) -> Vec<usize> {
    let mut boundaries = BTreeSet::from([0, clamp_boundary(text, text.len())]);
    let mut offset = 0usize;
    for span in spans {
        boundaries.insert(clamp_boundary(text, offset));
        offset = offset.saturating_add(span.text.len());
        boundaries.insert(clamp_boundary(text, offset));
    }
    if let Some(selection) = selection {
        boundaries.insert(clamp_boundary(text, selection.start));
        boundaries.insert(clamp_boundary(text, selection.end));
    }
    boundaries.into_iter().collect()
}

#[derive(Clone, Debug)]
pub struct ConsoleJob {
    pub id: String,
    pub label: String,
    pub command: String,
    pub output: String,
    pub spans: Vec<AnsiSpan>,
    pub selection: Option<TextSelection>,
    pub phase: TaskPhase,
    pub exit_code: Option<i64>,
}

#[derive(Default)]
pub struct ConsoleHistory {
    pub jobs: Vec<ConsoleJob>,
    pub selected: String,
    next_local_id: u64,
}

impl ConsoleHistory {
    pub fn start(&mut self, id: String, label: String, command: String) {
        let output = format!(
            "$ {command}\n→ {}",
            crate::l10n::text("执行中…", "Running…")
        );
        let job = ConsoleJob {
            id: id.clone(),
            label,
            command,
            output,
            spans: Vec::new(),
            selection: None,
            phase: TaskPhase::Running,
            exit_code: None,
        };
        if let Some(existing) = self.jobs.iter_mut().find(|job| job.id == id) {
            *existing = job;
        } else {
            self.jobs.push(job);
        }
        self.selected = id;
    }

    pub fn start_local(&mut self, label: String, command: String) -> String {
        self.next_local_id += 1;
        let id = format!("local-{}", self.next_local_id);
        self.start(id.clone(), label, command);
        id
    }

    pub fn update(&mut self, id: &str, output: String, phase: TaskPhase) {
        self.update_with_exit(id, output, phase, None);
    }

    pub fn update_with_exit(
        &mut self,
        id: &str,
        output: String,
        phase: TaskPhase,
        exit_code: Option<i64>,
    ) {
        if let Some(job) = self.jobs.iter_mut().find(|job| job.id == id) {
            job.selection = job.selection.and_then(|selection| {
                TextSelection::new(selection.anchor, selection.head, &output)
            });
            job.output = output;
            job.phase = phase;
            job.exit_code = if phase.is_running() { None } else { exit_code };
        }
    }

    pub fn active_job(&self) -> Option<&ConsoleJob> {
        self.jobs.iter().rev().find(|job| job.phase.is_running())
    }

    pub fn status_job(&self) -> Option<&ConsoleJob> {
        self.active_job().or_else(|| self.jobs.last())
    }

    pub fn update_spans(&mut self, id: &str, spans: Vec<AnsiSpan>) {
        if let Some(job) = self.jobs.iter_mut().find(|job| job.id == id) {
            job.spans = spans;
        }
    }

    pub fn selected(&self) -> Option<&ConsoleJob> {
        self.jobs.iter().find(|job| job.id == self.selected)
    }

    pub fn select_text(&mut self, anchor: usize, head: usize) {
        if let Some(job) = self.jobs.iter_mut().find(|job| job.id == self.selected) {
            job.selection = TextSelection::new(anchor, head, &job.output);
        }
    }

    #[cfg(test)]
    pub fn selected_text(&self) -> Option<&str> {
        let job = self.selected()?;
        let range = job.selection?.range();
        job.output.get(range)
    }

    pub fn select(&mut self, id: &str) -> Option<&ConsoleJob> {
        if self.jobs.iter().any(|job| job.id == id) {
            self.selected = id.to_string();
        }
        self.selected()
    }

    pub fn clear_completed(&mut self) {
        self.jobs.retain(|job| job.phase.is_running());
        self.repair_selection();
    }

    pub fn dismiss(&mut self, id: &str) {
        if self
            .jobs
            .iter()
            .any(|job| job.id == id && !job.phase.is_running())
        {
            self.jobs.retain(|job| job.id != id);
            self.repair_selection();
        }
    }

    fn repair_selection(&mut self) {
        if !self.jobs.iter().any(|job| job.id == self.selected) {
            self.selected = self
                .jobs
                .last()
                .map(|job| job.id.clone())
                .unwrap_or_default();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{ConsoleHistory, TaskPhase, compact_console_layout};

    #[test]
    fn selecting_a_job_keeps_its_output_while_another_job_updates() {
        let mut history = ConsoleHistory::default();
        history.start("one".into(), "first".into(), "brew info one".into());
        history.start("two".into(), "second".into(), "brew info two".into());
        history.select("one");
        history.update("two", "second output".into(), TaskPhase::Done);
        assert_eq!(
            history.selected().unwrap().output,
            format!(
                "$ brew info one\n→ {}",
                crate::l10n::text("执行中…", "Running…")
            )
        );
        assert_eq!(history.selected().unwrap().phase, TaskPhase::Running);
    }

    #[test]
    fn clearing_completed_preserves_the_active_job_and_selection() {
        let mut history = ConsoleHistory::default();
        history.start("one".into(), "first".into(), "one".into());
        history.update("one", "done".into(), TaskPhase::Done);
        history.start("two".into(), "second".into(), "two".into());
        history.select("one");
        history.clear_completed();
        assert_eq!(history.jobs.len(), 1);
        assert_eq!(history.selected, "two");
        assert!(history.selected().unwrap().phase.is_running());
    }

    #[test]
    fn dismissing_finished_jobs_repairs_selection_and_never_removes_active_work() {
        let mut history = ConsoleHistory::default();
        history.start("one".into(), "first".into(), "one".into());
        history.update("one", "done".into(), TaskPhase::Done);
        history.start("two".into(), "second".into(), "two".into());
        history.dismiss("two");
        assert_eq!(history.jobs.len(), 2);
        history.dismiss("one");
        assert_eq!(history.jobs.len(), 1);
        assert_eq!(history.selected, "two");
    }

    #[test]
    fn selections_support_reversed_dragging_and_utf8_text() {
        let mut history = ConsoleHistory::default();
        history.start("one".into(), "first".into(), "one".into());
        history.update("one", "下载 鸿蒙 complete".into(), TaskPhase::Running);
        history.select_text(13, 3);
        assert_eq!(history.selected_text(), Some("载 鸿蒙"));
        history.select_text(8, 11);
        assert_eq!(history.selected_text(), Some("鸿"));
        history.select_text(4, 4);
        assert_eq!(history.selected_text(), None);
    }

    #[test]
    fn output_updates_clamp_selection_without_touching_other_jobs() {
        let mut history = ConsoleHistory::default();
        history.start("one".into(), "first".into(), "one".into());
        history.update("one", "abcdef".into(), TaskPhase::Running);
        history.select_text(2, 6);
        history.start("two".into(), "second".into(), "two".into());
        history.update("two", "second output".into(), TaskPhase::Running);
        history.select_text(0, 6);
        history.update("two", "xy".into(), TaskPhase::Running);
        assert_eq!(history.selected_text(), Some("xy"));
        history.select("one");
        assert_eq!(history.selected_text(), Some("cdef"));
    }

    #[test]
    fn middle_truncate_keeps_both_ends_on_utf8_boundaries() {
        use super::middle_truncate;
        assert_eq!(middle_truncate("short", 20), "short");
        assert_eq!(middle_truncate("abcdefghij", 7), "abc…hij");
        let zh = middle_truncate("升级软件包一二三四五六七八", 9);
        assert!(zh.contains('…') && zh.starts_with('升') && zh.ends_with('八'));
        assert_eq!(zh.chars().count(), 9);
    }

    #[test]
    fn console_layout_compacts_only_narrow_windows() {
        assert!(compact_console_layout(1000.0));
        assert!(compact_console_layout(1279.0));
        assert!(!compact_console_layout(1280.0));
        assert!(!compact_console_layout(3120.0));
    }

    #[test]
    fn local_failures_have_unique_ids() {
        let mut history = ConsoleHistory::default();
        let first = history.start_local("first".into(), "one".into());
        let second = history.start_local("second".into(), "two".into());
        assert_ne!(first, second);
        assert_eq!(history.jobs.len(), 2);
    }

    #[test]
    fn status_job_prefers_active_then_last_while_body_keeps_selection() {
        let mut history = ConsoleHistory::default();
        history.start("one".into(), "one label".into(), "brew upgrade one".into());
        history.update_with_exit("one", "ok".into(), TaskPhase::Done, Some(0));
        history.start("two".into(), "two label".into(), "brew upgrade two".into());
        history.select("one");
        assert_eq!(
            history.selected().map(|job| job.id.as_str()),
            Some("one"),
            "expanded body keeps the user's explicit tab selection"
        );
        assert_eq!(
            history.status_job().map(|job| job.command.as_str()),
            Some("brew upgrade two"),
            "collapsed status bar shows the active command, not the stale selection"
        );
        history.update_with_exit("two", "failed".into(), TaskPhase::Failed, Some(7));
        let last = history.status_job().unwrap();
        assert_eq!(last.id, "two");
        assert_eq!(last.exit_code, Some(7));
    }

    #[test]
    fn highlight_boundaries_stay_on_utf8_char_boundaries() {
        use super::highlight_boundaries;
        use crate::terminal::{AnsiSpan, AnsiStyle};

        let text = "$ 升级\n中文进度";
        let spans = vec![AnsiSpan {
            text: "进度".into(),
            style: AnsiStyle::default(),
        }];
        let boundaries = highlight_boundaries(&spans, None, text);
        assert_eq!(boundaries.first(), Some(&0));
        assert_eq!(boundaries.last(), Some(&text.len()));
        assert!(boundaries.windows(2).all(|pair| pair[0] < pair[1]));
        assert!(boundaries.iter().all(|&index| text.is_char_boundary(index)));

        let selection = 2..7;
        let with_selection = highlight_boundaries(&spans, Some(&selection), text);
        assert!(
            with_selection
                .iter()
                .all(|&index| text.is_char_boundary(index))
        );
    }
}
