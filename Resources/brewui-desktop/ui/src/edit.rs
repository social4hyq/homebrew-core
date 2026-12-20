use std::ops::Range;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TextEditState {
    pub cursor: usize,
    anchor: Option<usize>,
}

impl TextEditState {
    pub fn synced(mut self, text: &str) -> Self {
        self.cursor = clamp_boundary(text, self.cursor);
        self.anchor = self.anchor.map(|anchor| clamp_boundary(text, anchor));
        if self.anchor == Some(self.cursor) {
            self.anchor = None;
        }
        self
    }

    pub fn selection_range(self, text: &str) -> Option<Range<usize>> {
        let state = self.synced(text);
        let anchor = state.anchor?;
        (anchor != state.cursor).then(|| anchor.min(state.cursor)..anchor.max(state.cursor))
    }

    pub fn selected_text<'a>(self, text: &'a str) -> Option<&'a str> {
        self.selection_range(text).and_then(|range| text.get(range))
    }

    pub fn select_all(&mut self, text: &str) {
        self.anchor = (!text.is_empty()).then_some(0);
        self.cursor = text.len();
    }

    pub fn click(&mut self, text: &str, index: usize, select: bool) {
        let index = clamp_boundary(text, index);
        self.move_to(index, select);
    }

    pub fn move_left(&mut self, text: &str, select: bool) {
        if !select && let Some(range) = self.selection_range(text) {
            self.move_to(range.start, false);
            return;
        }
        let cursor = self.synced(text).cursor;
        let target = text[..cursor]
            .char_indices()
            .next_back()
            .map(|(index, _)| index)
            .unwrap_or(0);
        self.move_to(target, select);
    }

    pub fn move_right(&mut self, text: &str, select: bool) {
        if !select && let Some(range) = self.selection_range(text) {
            self.move_to(range.end, false);
            return;
        }
        let cursor = self.synced(text).cursor;
        let target = text[cursor..]
            .chars()
            .next()
            .map(|character| cursor + character.len_utf8())
            .unwrap_or(text.len());
        self.move_to(target, select);
    }

    pub fn move_line(&mut self, text: &str, end: bool, select: bool) {
        let cursor = self.synced(text).cursor;
        let target = if end {
            text[cursor..]
                .find('\n')
                .map(|offset| cursor + offset)
                .unwrap_or(text.len())
        } else {
            text[..cursor]
                .rfind('\n')
                .map(|index| index + 1)
                .unwrap_or(0)
        };
        self.move_to(target, select);
    }

    pub fn move_document(&mut self, text: &str, end: bool, select: bool) {
        self.move_to(if end { text.len() } else { 0 }, select);
    }

    pub fn move_vertical(&mut self, text: &str, down: bool, select: bool) {
        let cursor = self.synced(text).cursor;
        let line_start = text[..cursor]
            .rfind('\n')
            .map(|index| index + 1)
            .unwrap_or(0);
        let line_end = text[cursor..]
            .find('\n')
            .map(|offset| cursor + offset)
            .unwrap_or(text.len());
        let column = cursor - line_start;
        let target = if down {
            if line_end == text.len() {
                text.len()
            } else {
                let next_start = line_end + 1;
                let next_end = text[next_start..]
                    .find('\n')
                    .map(|offset| next_start + offset)
                    .unwrap_or(text.len());
                next_start + column.min(next_end - next_start)
            }
        } else if line_start == 0 {
            0
        } else {
            let previous_end = line_start - 1;
            let previous_start = text[..previous_end]
                .rfind('\n')
                .map(|index| index + 1)
                .unwrap_or(0);
            previous_start + column.min(previous_end - previous_start)
        };
        self.move_to(clamp_boundary(text, target), select);
    }

    pub fn insert(&mut self, text: &mut String, inserted: &str) {
        let range = self
            .selection_range(text)
            .unwrap_or(self.cursor..self.cursor);
        text.replace_range(range.clone(), inserted);
        self.cursor = range.start + inserted.len();
        self.anchor = None;
    }

    pub fn delete(&mut self, text: &mut String, forward: bool) {
        let range = self.selection_range(text).unwrap_or_else(|| {
            if forward {
                let end = text[self.cursor..]
                    .chars()
                    .next()
                    .map(|character| self.cursor + character.len_utf8())
                    .unwrap_or(self.cursor);
                self.cursor..end
            } else {
                let start = text[..self.cursor]
                    .char_indices()
                    .next_back()
                    .map(|(index, _)| index)
                    .unwrap_or(0);
                start..self.cursor
            }
        });
        text.replace_range(range.clone(), "");
        self.cursor = range.start;
        self.anchor = None;
    }

    pub fn take_selection(&mut self, text: &mut String) -> String {
        let selected = self.selected_text(text).unwrap_or_default().to_string();
        if !selected.is_empty() {
            self.insert(text, "");
        }
        selected
    }

    fn move_to(&mut self, index: usize, select: bool) {
        if select {
            self.anchor.get_or_insert(self.cursor);
        } else {
            self.anchor = None;
        }
        self.cursor = index;
        if self.anchor == Some(self.cursor) {
            self.anchor = None;
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct EditSnapshot {
    text: String,
    state: TextEditState,
}

#[derive(Default)]
pub struct EditHistory {
    undo: Vec<EditSnapshot>,
    redo: Vec<EditSnapshot>,
}

impl EditHistory {
    pub fn record(&mut self, text: String, state: TextEditState) {
        self.undo.push(EditSnapshot { text, state });
        if self.undo.len() > 100 {
            self.undo.remove(0);
        }
        self.redo.clear();
    }

    pub fn undo(
        &mut self,
        current_text: String,
        current_state: TextEditState,
    ) -> Option<(String, TextEditState)> {
        let snapshot = self.undo.pop()?;
        self.redo.push(EditSnapshot {
            text: current_text,
            state: current_state,
        });
        Some((snapshot.text, snapshot.state))
    }

    pub fn redo(
        &mut self,
        current_text: String,
        current_state: TextEditState,
    ) -> Option<(String, TextEditState)> {
        let snapshot = self.redo.pop()?;
        self.undo.push(EditSnapshot {
            text: current_text,
            state: current_state,
        });
        Some((snapshot.text, snapshot.state))
    }
}

fn clamp_boundary(text: &str, index: usize) -> usize {
    let mut index = index.min(text.len());
    while !text.is_char_boundary(index) {
        index -= 1;
    }
    index
}

#[cfg(test)]
mod tests {
    use super::{EditHistory, TextEditState};

    #[test]
    fn utf8_cursor_movement_and_deletion_use_character_boundaries() {
        let mut text = "a鸿b".to_string();
        let mut edit = TextEditState::default();
        edit.move_right(&text, false);
        edit.move_right(&text, false);
        assert_eq!(edit.cursor, 4);
        edit.move_right(&text, false);
        edit.delete(&mut text, false);
        assert_eq!(text, "a鸿");
        edit.delete(&mut text, false);
        assert_eq!(text, "a");
        edit.delete(&mut text, true);
        assert_eq!(text, "a");
    }

    #[test]
    fn reversed_selection_can_be_replaced_and_cut() {
        let mut text = "brew 鸿蒙".to_string();
        let mut edit = TextEditState::default();
        edit.click(&text, 1, false);
        edit.click(&text, text.len(), true);
        assert_eq!(edit.selected_text(&text), Some("rew 鸿蒙"));
        assert_eq!(edit.take_selection(&mut text), "rew 鸿蒙");
        assert_eq!(text, "b");
        assert_eq!(edit.cursor, 1);
        edit.insert(&mut text, "中");
        assert_eq!(text, "b中");
        assert_eq!(edit.cursor, 4);
    }

    #[test]
    fn arrows_collapse_selection_but_shift_arrows_extend_it() {
        let text = "abcd";
        let mut edit = TextEditState::default();
        edit.click(text, 1, false);
        edit.click(text, 3, true);
        edit.move_left(text, false);
        assert_eq!(edit.cursor, 1);
        assert_eq!(edit.selection_range(text), None);
        edit.move_right(text, true);
        edit.move_right(text, true);
        assert_eq!(edit.selected_text(text), Some("bc"));
        edit.move_right(text, false);
        assert_eq!(edit.cursor, 3);
    }

    #[test]
    fn line_document_and_vertical_navigation_work() {
        let text = "one\ntwo\nlast";
        let mut edit = TextEditState::default();
        edit.move_document(text, true, false);
        edit.move_line(text, false, false);
        assert_eq!(edit.cursor, 8);
        edit.move_vertical(text, true, false);
        assert_eq!(edit.cursor, 12);
        edit.move_vertical(text, false, false);
        assert_eq!(edit.cursor, 7);
        edit.move_line(text, true, false);
        assert_eq!(edit.cursor, 7);
        edit.move_document(text, false, false);
        edit.move_line(text, true, false);
        assert_eq!(edit.cursor, 3);
    }

    #[test]
    fn undo_and_redo_restore_text_and_cursor_state() {
        let mut history = EditHistory::default();
        let mut text = String::new();
        let mut edit = TextEditState::default();
        for character in ["a", "鸿", "b"] {
            let previous_text = text.clone();
            let previous_edit = edit;
            edit.insert(&mut text, character);
            history.record(previous_text, previous_edit);
        }
        assert_eq!(text, "a鸿b");
        let (text, edit) = history.undo(text, edit).unwrap();
        assert_eq!(text, "a鸿");
        assert_eq!(edit.cursor, 4);
        let (text, edit) = history.undo(text, edit).unwrap();
        assert_eq!(text, "a");
        let (text, edit) = history.redo(text, edit).unwrap();
        assert_eq!(text, "a鸿");
        assert_eq!(edit.cursor, 4);
    }

    #[test]
    fn recording_after_undo_clears_redo() {
        let mut history = EditHistory::default();
        history.record("old".into(), TextEditState::default());
        let (_, state) = history
            .undo("new".into(), TextEditState::default())
            .unwrap();
        history.record("other".into(), state);
        assert!(history.redo("current".into(), state).is_none());
    }

    #[test]
    fn select_all_and_clamping_survive_programmatic_changes() {
        let mut edit = TextEditState::default();
        edit.select_all("鸿蒙");
        assert_eq!(edit.selected_text("鸿蒙"), Some("鸿蒙"));
        let edit = edit.synced("x");
        assert_eq!(edit.selected_text("x"), Some("x"));
        assert_eq!(edit.cursor, 1);
        let edit = edit.synced("");
        assert_eq!(edit.selection_range(""), None);
        assert_eq!(edit.cursor, 0);
    }
}
