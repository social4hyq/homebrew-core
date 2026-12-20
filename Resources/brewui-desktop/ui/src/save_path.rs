use std::path::{Component, Path};

pub fn valid_save_path(home: &Path, requested: &str) -> bool {
    if requested.is_empty() || requested.len() > 4096 || requested.contains('\0') {
        return false;
    }
    let path = Path::new(requested);
    let Ok(relative) = path.strip_prefix(home) else {
        return false;
    };
    !relative.as_os_str().is_empty()
        && path.file_name().is_some()
        && relative
            .components()
            .all(|component| matches!(component, Component::Normal(_)))
}

pub fn default_save_path(home: &Path, filename: &str) -> String {
    home.join(".local/state/brewui/exports")
        .join(filename)
        .to_string_lossy()
        .to_string()
}

#[cfg(test)]
mod tests {
    use super::{default_save_path, valid_save_path};
    use std::path::Path;

    #[test]
    fn save_paths_must_stay_inside_home() {
        let home = Path::new("/storage/Users/currentUser");
        assert!(valid_save_path(
            home,
            "/storage/Users/currentUser/Downloads/BrewUI/Brewfile"
        ));
        assert!(!valid_save_path(home, "/tmp/Brewfile"));
        assert!(!valid_save_path(
            home,
            "/storage/Users/currentUser/../other/Brewfile"
        ));
        assert!(!valid_save_path(home, "Downloads/Brewfile"));
        assert!(!valid_save_path(home, "/storage/Users/currentUser"));
        assert!(!valid_save_path(home, "/storage/Users/currentUser/"));
    }

    #[test]
    fn default_paths_use_the_writable_state_folder() {
        assert_eq!(
            default_save_path(Path::new("/home/user"), "Brewfile"),
            "/home/user/.local/state/brewui/exports/Brewfile"
        );
    }
}
