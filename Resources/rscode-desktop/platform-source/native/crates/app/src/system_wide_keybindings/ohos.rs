//! OpenHarmony system-wide shortcuts through the `ohos.global-shortcut` bridge plugin
//! (`inputConsumer.on('hotkeyChange')`). Registration is asynchronous because the bridge
//! calls ArkTS on the main thread; unsupported chords are rejected synchronously.

use std::collections::HashMap;
use std::sync::mpsc::{self, Sender};

use futures::channel::mpsc::UnboundedSender;
use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_plugin_global_shortcut::GlobalShortcutExt;

use super::{Candidate, ShortcutRegistry};
use crate::keybindings;

enum Command {
    Register { id: u32, modifiers: Vec<String>, key: String },
    Unregister { id: u32 },
}

pub struct HotKeys {
    commands: Option<Sender<Command>>,
    hot_keys: HashMap<String, u32>,
    next_id: u32,
}

impl HotKeys {
    /// Starts the bridge worker on first use; the worker lives as long as the app's keybindings.
    pub fn new(presses: UnboundedSender<u32>) -> HotKeys {
        let commands = crate::ohos_entry::app_handle().and_then(|app| {
            let (sender, receiver) = mpsc::channel();
            std::thread::Builder::new()
                .name("ohos-shortcuts".into())
                .spawn(move || shortcut_worker(app, presses, receiver))
                .ok()
                .map(|_| sender)
        });
        HotKeys { commands, hot_keys: HashMap::new(), next_id: 1 }
    }

    pub fn accelerator(&self, id: u32) -> Option<&str> {
        self.hot_keys.iter().find(|(_, hot_key_id)| **hot_key_id == id).map(|(accelerator, _)| accelerator.as_str())
    }
}

impl ShortcutRegistry for HotKeys {
    fn register(&mut self, binding: &Candidate) -> bool {
        let Some(commands) = &self.commands else { return false };
        let Some((modifiers, key)) = shortcut_parts(binding) else { return false };
        let id = self.next_id;
        if commands.send(Command::Register { id, modifiers, key }).is_err() {
            return false;
        }
        self.next_id += 1;
        self.hot_keys.insert(binding.accelerator.clone(), id);
        true
    }

    fn unregister(&mut self, accelerator: &str) {
        let Some(id) = self.hot_keys.remove(accelerator) else { return };
        if let Some(commands) = &self.commands {
            let _ = commands.send(Command::Unregister { id });
        }
    }
}

fn shortcut_worker(app: OpenHarmonyApp, presses: UnboundedSender<u32>, commands: mpsc::Receiver<Command>) {
    let client = match app.global_shortcut() {
        Ok(client) => client,
        Err(error) => {
            eprintln!("[GlobalKeybindings] OHOS global-shortcut bridge is unavailable: {error}");
            return;
        }
    };
    let events = client.event_receiver();
    let _ = std::thread::Builder::new().name("ohos-shortcut-events".into()).spawn(move || {
        while let Ok(event) = events.recv() {
            // `inputConsumer` reports only key-down; the plugin synthesizes a Released after Pressed.
            if event.state == "Pressed" && presses.unbounded_send(event.id).is_err() {
                break;
            }
        }
    });
    while let Ok(command) = commands.recv() {
        match command {
            Command::Register { id, modifiers, key } => {
                if let Err(error) = futures::executor::block_on(client.register(id, &modifiers, &key)) {
                    eprintln!("[GlobalKeybindings] OHOS failed to register shortcut {key} ({modifiers:?}): {error}");
                }
            }
            Command::Unregister { id } => {
                if let Err(error) = futures::executor::block_on(client.unregister(id)) {
                    eprintln!("[GlobalKeybindings] OHOS failed to unregister shortcut {id}: {error}");
                }
            }
        }
    }
    let _ = futures::executor::block_on(client.unregister_all());
}

/// Maps one Electron accelerator chord to the plugin's modifier names and key name.
/// `inputConsumer` requires 1–2 modifiers and has no keyboard Home key.
fn shortcut_parts(binding: &Candidate) -> Option<(Vec<String>, String)> {
    let chord = &binding.chord;
    let mut modifiers = Vec::new();
    if chord.ctrl {
        modifiers.push("Control".to_owned());
    }
    if chord.shift {
        modifiers.push("Shift".to_owned());
    }
    if chord.alt {
        modifiers.push("Alt".to_owned());
    }
    if chord.meta {
        modifiers.push("Super".to_owned());
    }
    if modifiers.is_empty() || modifiers.len() > 2 {
        return None;
    }
    let key = match keybindings::electron_key(chord.key)? {
        "Left" => "ArrowLeft",
        "Right" => "ArrowRight",
        "Up" => "ArrowUp",
        "Down" => "ArrowDown",
        key @ ("A" | "B" | "C" | "D" | "E" | "F" | "G" | "H" | "I" | "J" | "K" | "L" | "M" | "N" | "O" | "P" | "Q" | "R" | "S" | "T" | "U" | "V" | "W" | "X" | "Y" | "Z" | "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "Space" | "Enter" | "Escape" | "Tab" | "Backspace" | "Delete" | "Insert" | "Home" | "End" | "PageUp" | "PageDown") => key,
        key if key.starts_with('F') && key[1..].parse::<u8>().is_ok_and(|number| (1..=24).contains(&number)) => key,
        _ => return None,
    };
    Some((modifiers, key.to_owned()))
}
