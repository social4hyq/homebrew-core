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

use crate::terminal::AnsiSpan;

#[derive(Clone, Debug)]
pub struct ConsoleJob {
    pub id: String,
    pub label: String,
    pub output: String,
    pub spans: Vec<AnsiSpan>,
    pub phase: TaskPhase,
}

#[derive(Default)]
pub struct ConsoleHistory {
    pub jobs: Vec<ConsoleJob>,
    pub selected: String,
    next_local_id: u64,
}

impl ConsoleHistory {
    pub fn start(&mut self, id: String, label: String, command: String) {
        let output = format!("$ {command}\n→ 执行中…");
        let job = ConsoleJob {
            id: id.clone(),
            label,
            output,
            spans: Vec::new(),
            phase: TaskPhase::Running,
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
        if let Some(job) = self.jobs.iter_mut().find(|job| job.id == id) {
            job.output = output;
            job.phase = phase;
        }
    }

    pub fn update_spans(&mut self, id: &str, spans: Vec<AnsiSpan>) {
        if let Some(job) = self.jobs.iter_mut().find(|job| job.id == id) {
            job.spans = spans;
        }
    }

    pub fn selected(&self) -> Option<&ConsoleJob> {
        self.jobs.iter().find(|job| job.id == self.selected)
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
    use super::{ConsoleHistory, TaskPhase};

    #[test]
    fn selecting_a_job_keeps_its_output_while_another_job_updates() {
        let mut history = ConsoleHistory::default();
        history.start("one".into(), "first".into(), "brew info one".into());
        history.start("two".into(), "second".into(), "brew info two".into());
        history.select("one");
        history.update("two", "second output".into(), TaskPhase::Done);
        assert_eq!(
            history.selected().unwrap().output,
            "$ brew info one\n→ 执行中…"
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
    fn local_failures_have_unique_ids() {
        let mut history = ConsoleHistory::default();
        let first = history.start_local("first".into(), "one".into());
        let second = history.start_local("second".into(), "two".into());
        assert_ne!(first, second);
        assert_eq!(history.jobs.len(), 2);
    }
}
