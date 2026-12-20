const MAX_ROWS: usize = 2_000;
const MAX_COLUMN: usize = 4_096;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) enum AnsiColor {
    Default,
    Indexed(u8),
    Rgb(u8, u8, u8),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub(crate) struct AnsiStyle {
    pub(crate) color: AnsiColor,
    pub(crate) bold: bool,
    pub(crate) dim: bool,
}

impl Default for AnsiStyle {
    fn default() -> Self {
        Self {
            color: AnsiColor::Default,
            bold: false,
            dim: false,
        }
    }
}

#[derive(Clone, Debug)]
pub(crate) struct AnsiSpan {
    pub(crate) text: String,
    pub(crate) style: AnsiStyle,
}

pub(crate) fn prepend_plain_span(prefix: &str, mut spans: Vec<AnsiSpan>) -> Vec<AnsiSpan> {
    if !prefix.is_empty() {
        spans.insert(
            0,
            AnsiSpan {
                text: prefix.to_string(),
                style: AnsiStyle::default(),
            },
        );
    }
    spans
}

#[derive(Clone)]
struct Cell {
    character: char,
    style: AnsiStyle,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ParseState {
    Text,
    Escape,
    Csi,
    Osc,
    OscEscape,
}

pub(crate) struct TerminalBuffer {
    rows: Vec<Vec<Cell>>,
    row: usize,
    column: usize,
    state: ParseState,
    sequence: String,
    style: AnsiStyle,
    revised_rows: std::collections::HashSet<usize>,
    column_before_cr: Option<usize>,
}

impl TerminalBuffer {
    pub(crate) fn new() -> Self {
        Self {
            rows: vec![Vec::new()],
            row: 0,
            column: 0,
            state: ParseState::Text,
            sequence: String::new(),
            style: AnsiStyle::default(),
            revised_rows: std::collections::HashSet::new(),
            column_before_cr: None,
        }
    }

    pub(crate) fn push_str(&mut self, input: &str) {
        for character in input.chars() {
            if character != '\n' {
                self.column_before_cr = None;
            }
            match self.state {
                ParseState::Text => self.consume_text(character),
                ParseState::Escape => self.consume_escape(character),
                ParseState::Csi => self.consume_csi(character),
                ParseState::Osc => match character {
                    '\u{7}' => self.state = ParseState::Text,
                    '\u{1b}' => self.state = ParseState::OscEscape,
                    _ => {}
                },
                ParseState::OscEscape => match character {
                    '\\' => self.state = ParseState::Text,
                    '\u{1b}' => {}
                    _ => self.state = ParseState::Osc,
                },
            }
        }
    }

    pub(crate) fn text(&self) -> String {
        self.rows
            .iter()
            .map(|row| row.iter().map(|cell| cell.character).collect::<String>())
            .collect::<Vec<_>>()
            .join("\n")
    }

    pub(crate) fn spans(&self) -> Vec<AnsiSpan> {
        let mut spans = Vec::new();
        let mut text = String::new();
        let mut style = AnsiStyle::default();
        for (row_index, row) in self.rows.iter().enumerate() {
            for cell in row {
                if cell.style != style && !text.is_empty() {
                    spans.push(AnsiSpan {
                        text: std::mem::take(&mut text),
                        style,
                    });
                }
                style = cell.style;
                text.push(cell.character);
            }
            if row_index + 1 < self.rows.len() {
                text.push('\n');
            }
        }
        if !text.is_empty() {
            spans.push(AnsiSpan { text, style });
        }
        spans
    }

    fn consume_text(&mut self, character: char) {
        match character {
            '\u{1b}' => self.state = ParseState::Escape,
            '\n' => self.new_line(),
            '\r' => {
                self.column_before_cr = Some(self.column);
                self.column = 0;
            }
            '\u{8}' => self.column = self.column.saturating_sub(1),
            '\t' => {
                let next = ((self.column / 4) + 1) * 4;
                while self.column < next {
                    self.write(' ');
                }
            }
            character if character < ' ' || character == '\u{7f}' => {}
            character => self.write(character),
        }
    }

    fn consume_escape(&mut self, character: char) {
        match character {
            '[' => {
                self.sequence.clear();
                self.state = ParseState::Csi;
            }
            ']' => self.state = ParseState::Osc,
            '\u{1b}' => {}
            _ => self.state = ParseState::Text,
        }
    }

    fn consume_csi(&mut self, character: char) {
        if ('\u{40}'..='\u{7e}').contains(&character) {
            self.apply_csi(character);
            self.sequence.clear();
            self.state = ParseState::Text;
        } else if self.sequence.len() < 64 {
            self.sequence.push(character);
        } else {
            self.sequence.clear();
            self.state = ParseState::Text;
        }
    }

    fn apply_csi(&mut self, command: char) {
        let parameters = self
            .sequence
            .split(';')
            .map(|value| value.parse::<usize>().ok())
            .collect::<Vec<_>>();
        let parameter = |fallback: usize| parameters.first().copied().flatten().unwrap_or(fallback);
        match command {
            'A' => {
                self.move_up(parameter(1).max(1));
                self.revised_rows.insert(self.row);
            }
            'B' => {
                self.move_down(parameter(1).max(1));
                self.revised_rows.insert(self.row);
            }
            'C' => self.column = (self.column + parameter(1).max(1)).min(MAX_COLUMN),
            'D' => self.column = self.column.saturating_sub(parameter(1).max(1)),
            'F' => {
                self.move_up(parameter(1).max(1));
                self.column = 0;
                self.revised_rows.insert(self.row);
            }
            'G' | '`' => {
                self.column = parameter(1).saturating_sub(1).min(MAX_COLUMN);
                self.revised_rows.insert(self.row);
            }
            'K' => self.erase_in_line(parameter(0)),
            'J' if parameter(0) >= 2 => {
                self.rows = vec![Vec::new()];
                self.row = 0;
                self.column = 0;
                self.revised_rows.clear();
            }
            'm' => self.apply_sgr(&parameters),
            _ => {}
        }
    }

    fn apply_sgr(&mut self, parameters: &[Option<usize>]) {
        let mut index = 0;
        while index < parameters.len() {
            match parameters[index] {
                None | Some(0) => self.style = AnsiStyle::default(),
                Some(1) => self.style.bold = true,
                Some(2) => self.style.dim = true,
                Some(22) => {
                    self.style.bold = false;
                    self.style.dim = false;
                }
                Some(30..=37) => {
                    self.style.color = AnsiColor::Indexed((parameters[index].unwrap() - 30) as u8)
                }
                Some(38) => {
                    if parameters.get(index + 1) == Some(&Some(2)) {
                        let red = parameters.get(index + 2).copied().flatten().unwrap_or(0) as u8;
                        let green = parameters.get(index + 3).copied().flatten().unwrap_or(0) as u8;
                        let blue = parameters.get(index + 4).copied().flatten().unwrap_or(0) as u8;
                        self.style.color = AnsiColor::Rgb(red, green, blue);
                        index += 4;
                    } else if parameters.get(index + 1) == Some(&Some(5)) {
                        let color = parameters.get(index + 2).copied().flatten().unwrap_or(0) as u8;
                        self.style.color = AnsiColor::Indexed(color);
                        index += 2;
                    }
                }
                Some(39) => self.style.color = AnsiColor::Default,
                Some(90..=97) => {
                    self.style.color =
                        AnsiColor::Indexed((parameters[index].unwrap() - 90 + 8) as u8)
                }
                _ => {}
            }
            index += 1;
        }
    }

    fn new_line(&mut self) {
        let content_column = self.column_before_cr.take().unwrap_or(self.column);
        if self.revised_rows.remove(&self.row) {
            let row = &mut self.rows[self.row];
            row.truncate(content_column.min(row.len()));
        }
        if self.row + 1 < self.rows.len() {
            self.row += 1;
        } else {
            self.rows.push(Vec::new());
            self.row = self.rows.len() - 1;
            if self.rows.len() > MAX_ROWS {
                let excess = self.rows.len() - MAX_ROWS;
                self.rows.drain(..excess);
                self.row = self.row.saturating_sub(excess);
                self.revised_rows.clear();
            }
        }
        self.column = 0;
    }

    fn move_up(&mut self, count: usize) {
        self.row = self.row.saturating_sub(count);
    }

    fn move_down(&mut self, count: usize) {
        self.row = (self.row + count).min(self.rows.len() - 1);
    }

    fn erase_in_line(&mut self, mode: usize) {
        self.revised_rows.insert(self.row);
        let row = &mut self.rows[self.row];
        match mode {
            0 => {
                if self.column < row.len() {
                    row.truncate(self.column);
                }
            }
            1 => {
                let end = (self.column + 1).min(row.len());
                for cell in &mut row[..end] {
                    *cell = Cell {
                        character: ' ',
                        style: self.style,
                    };
                }
            }
            2 => row.clear(),
            _ => {}
        }
    }

    fn write(&mut self, character: char) {
        if self.column >= MAX_COLUMN {
            return;
        }
        let cell = Cell {
            character,
            style: self.style,
        };
        let row = &mut self.rows[self.row];
        if self.column > row.len() {
            row.resize(self.column, cell.clone());
        }
        if self.column < row.len() {
            row[self.column] = cell;
        } else {
            row.push(cell);
        }
        self.column += 1;
    }
}

#[cfg(test)]
mod tests {
    use super::{AnsiColor, TerminalBuffer};

    #[test]
    fn strips_styling_and_private_modes() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("\u{1b}[32m==>\u{1b}[0m Fetching ");
        buffer.push_str("\u{1b}[?25l\u{1b}[?2026hBrewUI\u{1b}[?2026l\u{1b}[?25h");
        assert_eq!(buffer.text(), "==> Fetching BrewUI");
    }

    #[test]
    fn carriage_return_revises_progress_in_place() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("Downloading 1.0 MiB / 75.0 MiB\r");
        buffer.push_str("Downloading 2.0 MiB / 75.0 MiB");
        assert_eq!(buffer.text(), "Downloading 2.0 MiB / 75.0 MiB");
    }

    #[test]
    fn revises_a_download_block_by_row() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("first 1%\nsecond 1%\nthird 1%");
        buffer.push_str("\u{1b}[2Ffirst 2%\nsecond 2%\u{1b}[K\nthird 2%");
        assert_eq!(buffer.text(), "first 2%\nsecond 2%\nthird 2%");
    }

    #[test]
    fn erase_and_column_movement_do_not_leave_progress_fragments() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("Downloading 100.0 MiB");
        buffer.push_str("\u{1b}[GDone\u{1b}[K");
        assert_eq!(buffer.text(), "Done");
    }

    #[test]
    fn control_sequences_can_span_chunks() {
        let mut buffer = TerminalBuffer::new();
        for chunk in ["abc\u{1b}", "[2", "F", "x\u{1b}", "[0", "K"] {
            buffer.push_str(chunk);
        }
        assert_eq!(buffer.text(), "x");
    }

    #[test]
    fn warning_does_not_keep_an_old_progress_suffix() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("Bottle demo  Downloaded 75.0MB/75.0MB\u{1b}[K\u{1b}[0G");
        buffer.push_str("Warning: Sandbox unavailable!\r\n");
        assert_eq!(buffer.text(), "Warning: Sandbox unavailable!\n");
    }

    #[test]
    fn ordinary_lines_and_tabs_remain_readable() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("name\tvalue\nnext");
        assert_eq!(buffer.text(), "name    value\nnext");
    }

    #[test]
    fn sgr_colors_and_weights_are_preserved() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("\u{1b}[32m==>\u{1b}[0m plain \u{1b}[1;34mbrew\u{1b}[22m done");
        let spans = buffer.spans();
        assert_eq!(spans[0].text, "==>");
        assert_eq!(spans[0].style.color, AnsiColor::Indexed(2));
        assert!(spans.iter().any(|span| span.text == "brew"
            && span.style.bold
            && span.style.color == AnsiColor::Indexed(4)));
        assert!(!spans.last().unwrap().style.bold);
        assert_eq!(spans.last().unwrap().style.color, AnsiColor::Indexed(4));
    }

    #[test]
    fn extended_rgb_colors_are_preserved() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("\u{1b}[38;2;1;2;3mrgb");
        let spans = buffer.spans();
        assert_eq!(spans[0].style.color, AnsiColor::Rgb(1, 2, 3));
    }

    #[test]
    fn dim_text_is_preserved() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("\u{1b}[2mdim\u{1b}[22mnormal");
        let spans = buffer.spans();
        assert!(spans[0].style.dim);
        assert!(!spans[1].style.dim);
    }

    #[test]
    fn plain_prefix_keeps_spans_aligned_with_rendered_text() {
        let mut buffer = TerminalBuffer::new();
        buffer.push_str("中文\n\u{1b}[32m完成\u{1b}[0m");
        let prefix = "$ brew upgrade\n";
        let spans = super::prepend_plain_span(prefix, buffer.spans());
        let joined: String = spans.iter().map(|span| span.text.as_str()).collect();
        assert_eq!(joined, format!("{prefix}{}", buffer.text()));
        assert_eq!(spans[0].style, crate::terminal::AnsiStyle::default());
    }
}
