//! OpenHarmony file dialogs through the ability FilesBridgePlugin: the system
//! DocumentViewPicker, with extension filters and save default directory/name.

use std::path::{Path, PathBuf};

use anyhow::{Context as _, Result};
use futures::channel::oneshot;
use gpui::App;
use openharmony_ability_plugin_files::{
    FileDialogFilter, FileDialogOptions, FilesExt as _, dialog_type,
};

use super::{FileDialog, default_location};

fn filters(dialog: &FileDialog) -> Vec<FileDialogFilter> {
    dialog
        .filters
        .iter()
        .map(|(name, extensions)| {
            let pattern = if extensions.is_empty() || extensions.iter().any(|ext| ext == "*") {
                "*".to_owned()
            } else {
                extensions
                    .iter()
                    .map(|ext| ext.trim_start_matches('.'))
                    .filter(|ext| !ext.is_empty())
                    .collect::<Vec<_>>()
                    .join(";")
            };
            FileDialogFilter::new()
                .name(name.clone())
                .pattern(if pattern.is_empty() { "*".to_owned() } else { pattern })
        })
        .collect()
}

fn path_uri(path: &Path) -> Option<String> {
    ohos_fileuri_binding::get_uri_from_path(path.to_str()?).ok()
}

fn resolve_paths(uris: Vec<String>) -> Result<Vec<PathBuf>> {
    uris.iter()
        .map(|uri| {
            let path = ohos_fileuri_binding::get_path_from_uri(uri)
                .with_context(|| format!("Resolve file URI {uri}"))?;
            let path = PathBuf::from(path);
            anyhow::ensure!(path.is_absolute(), "File URI resolved to a non-absolute path");
            Ok(path)
        })
        .collect()
}

fn picker_kind(dialog: &FileDialog) -> &'static str {
    match (dialog.files, dialog.folders) {
        (true, true) => dialog_type::OPEN_MIXED,
        (false, true) => dialog_type::OPEN_FOLDER,
        _ => dialog_type::OPEN_FILE,
    }
}

pub(super) fn show_open_dialog(dialog: FileDialog, cx: &App) -> oneshot::Receiver<Vec<PathBuf>> {
    let picked = try_show_open_dialog(dialog, cx);
    let (sender, receiver) = oneshot::channel();
    cx.foreground_executor()
        .spawn(async move {
            let paths = match picked.await {
                Ok(Ok(paths)) => paths,
                Ok(Err(error)) => {
                    log::warn!("[file dialog] {error:#}");
                    Vec::new()
                }
                Err(_) => Vec::new(),
            };
            let _ = sender.send(paths);
        })
        .detach();
    receiver
}

pub(super) fn try_show_open_dialog(dialog: FileDialog, cx: &App) -> oneshot::Receiver<Result<Vec<PathBuf>>> {
    let (sender, receiver) = oneshot::channel();
    let Some(app) = crate::ohos_entry::dialog_app() else {
        let _ = sender.send(Err(anyhow::anyhow!(
            "OpenHarmony ability handle is unavailable for the file dialog"
        )));
        return receiver;
    };
    let mut options = FileDialogOptions::new(picker_kind(&dialog))
        .allow_many(dialog.multiple)
        .filters(filters(&dialog));
    let (directory, _) = default_location(dialog.default_path.as_deref());
    if let Some(uri) = directory.as_deref().and_then(path_uri) {
        options = options.default_location(uri);
    }
    cx.background_executor()
        .spawn(async move {
            let result = app
                .show_file_dialog(options)
                .await
                .map_err(|error| anyhow::anyhow!("OpenHarmony file dialog failed: {error}"))
                .and_then(|response| resolve_paths(response.files));
            if let Err(error) = &result {
                log::warn!("[file dialog] {error:#}");
            }
            let _ = sender.send(result);
        })
        .detach();
    receiver
}

pub(super) fn show_save_dialog(dialog: FileDialog, cx: &App) -> oneshot::Receiver<Option<PathBuf>> {
    let (sender, receiver) = oneshot::channel();
    let Some(app) = crate::ohos_entry::dialog_app() else {
        log::warn!("[file dialog] OpenHarmony ability handle is unavailable for the save dialog");
        let _ = sender.send(None);
        return receiver;
    };
    let (directory, name) = default_location(dialog.default_path.as_deref());
    let directory = directory.or_else(crate::command_home_dir);
    let mut options = FileDialogOptions::new(dialog_type::SAVE_FILE).filters(filters(&dialog));
    if let Some(uri) = directory.as_deref().and_then(path_uri) {
        options = options.default_location(uri);
    }
    if let Some(name) = name.as_deref().filter(|name| !name.trim().is_empty()) {
        options = options.suggested_name(name);
    }
    cx.background_executor()
        .spawn(async move {
            let path = match app.show_file_dialog(options).await {
                Ok(response) => resolve_paths(response.files)
                    .unwrap_or_else(|error| {
                        log::warn!("[file dialog] {error:#}");
                        Vec::new()
                    })
                    .into_iter()
                    .next(),
                Err(error) => {
                    log::warn!("[file dialog] OpenHarmony save dialog failed: {error}");
                    None
                }
            };
            let _ = sender.send(path);
        })
        .detach();
    receiver
}
