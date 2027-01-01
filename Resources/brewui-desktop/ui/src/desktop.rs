#[derive(Clone, Debug, Default)]
pub struct SideloadApp {
    pub available: bool,
    pub formula: String,
    pub name: String,
    pub description: String,
    pub version: String,
    pub version_code: i64,
    pub bundle_id: String,
    pub size: u64,
    pub sha256: String,
    pub download_url: String,
    pub mirror_url: String,
    pub detail_url: String,
    pub published_at: String,
    pub version_published_at: String,
    pub download_count: Option<u64>,
    pub category: String,
    pub compat: String,
    pub install_note: String,
    pub features: Vec<String>,
    pub license: String,
    pub homepage: String,
}

#[derive(Clone, Debug, Default)]
pub struct DesktopApp {
    pub id: String,
    pub name: String,
    pub desc: String,
    pub tap: String,
    pub license: String,
    pub homepage: String,
    pub deps: Vec<String>,
    pub caveats: String,
    pub catalogue_version: String,
    pub formula_version: String,
    pub formula_installed: bool,
    pub formula_outdated: bool,
    pub formula_deprecated: bool,
    pub bundle_id: String,
    pub delivered_version: String,
    pub delivered_code: i64,
    pub variant: String,
    pub can_install: bool,
    pub installed: Option<bool>,
    pub device_version: String,
    pub device_code: i64,
    pub running: Option<bool>,
    pub state: String,
    pub reason: String,
    pub error_detail: String,
    pub sideload: Option<SideloadApp>,
}

impl DesktopApp {
    pub fn apply_delivery(&mut self, delivery: &DesktopApp) {
        if !delivery.bundle_id.is_empty() {
            self.bundle_id = delivery.bundle_id.clone();
        }
        self.delivered_version = delivery.delivered_version.clone();
        self.delivered_code = delivery.delivered_code;
        if !delivery.variant.is_empty() {
            self.variant = delivery.variant.clone();
        }
        self.can_install = delivery.can_install;
        self.formula_installed = true;
        if self.formula_version.is_empty() {
            self.formula_version = delivery.delivered_version.clone();
        }
        if self.catalogue_version.is_empty() {
            self.catalogue_version = delivery.delivered_version.clone();
        }
    }

    pub fn apply_state(&mut self, state: &DesktopState) {
        if !state.bundle_id.is_empty() {
            self.bundle_id = state.bundle_id.clone();
        }
        if !state.delivered_version.is_empty() {
            self.delivered_version = state.delivered_version.clone();
            self.delivered_code = state.delivered_code;
        }
        if !state.variant.is_empty() {
            self.variant = state.variant.clone();
        }
        self.formula_installed = true;
        self.installed = state.installed;
        self.device_version = state.device_version.clone();
        self.device_code = state.device_code;
        self.running = state.running;
        self.state = state.state.clone();
        self.reason = state.reason.clone();
        self.error_detail = state.error_detail.clone();
    }

    pub fn is_self_managed(&self) -> bool {
        matches!(
            short_formula(&self.id),
            "brewui-desktop" | "brewui-app" | "harbor-app" | "harbor-desktop"
        )
    }

    /// The local Formula / `ohos-app` debug channel is present when the app was
    /// discovered from a local tap or has an installed descriptor on this host.
    pub fn has_debug_channel(&self) -> bool {
        !self.tap.is_empty() || self.formula_installed
    }

    pub fn sideload_available(&self) -> bool {
        self.sideload.as_ref().is_some_and(|app| app.available)
    }

    pub fn sideload_downloadable(&self) -> bool {
        self.sideload_available()
            && self
                .sideload
                .as_ref()
                .is_some_and(|app| !app.download_url.is_empty() || !app.detail_url.is_empty())
    }

    pub fn has_update(&self) -> bool {
        !self.is_self_managed() && (self.formula_outdated || self.state == "update_available")
    }

    pub fn needs_install(&self) -> bool {
        !self.formula_installed || self.installed == Some(false) || self.state == "not_installed"
    }

    pub fn primary_action(&self) -> Option<DesktopPrimaryAction> {
        if self.is_self_managed() {
            return (self.installed == Some(true) && self.running == Some(false))
                .then_some(DesktopPrimaryAction::Start);
        }
        if self.state == "sideload_installed" {
            return (self.installed == Some(true) && self.running == Some(false))
                .then_some(DesktopPrimaryAction::Start);
        }
        if self.state == "device_newer" {
            return (self.formula_outdated && self.can_install)
                .then_some(DesktopPrimaryAction::UpdateFormula);
        }
        if self.formula_installed && self.has_update() && self.can_install {
            return Some(DesktopPrimaryAction::Update);
        }
        if self.installed == Some(true) {
            return (self.running == Some(false)).then_some(DesktopPrimaryAction::Start);
        }
        if !self.formula_installed {
            return self.can_install.then_some(DesktopPrimaryAction::Install);
        }
        if self.installed == Some(false) || self.state == "not_installed" {
            return self
                .can_install
                .then_some(DesktopPrimaryAction::InstallDevice);
        }
        None
    }

    pub fn primary_steps(&self) -> Vec<DesktopTaskStep> {
        match self.primary_action() {
            Some(DesktopPrimaryAction::Install) => {
                vec![DesktopTaskStep::InstallFormula, DesktopTaskStep::Deploy]
            }
            Some(DesktopPrimaryAction::InstallDevice) => vec![DesktopTaskStep::Deploy],
            Some(DesktopPrimaryAction::Update) => {
                let mut steps = Vec::new();
                if self.formula_outdated {
                    steps.push(DesktopTaskStep::UpgradeFormula);
                }
                steps.push(DesktopTaskStep::Deploy);
                steps
            }
            Some(DesktopPrimaryAction::UpdateFormula) => vec![DesktopTaskStep::UpgradeFormula],
            Some(DesktopPrimaryAction::Start) => vec![DesktopTaskStep::Start],
            None => Vec::new(),
        }
    }

    pub fn complete_uninstall_steps(&self) -> Vec<DesktopTaskStep> {
        if self.is_self_managed() || self.installed.is_none() {
            return Vec::new();
        }
        let mut steps = Vec::new();
        if self.installed == Some(true) {
            steps.push(DesktopTaskStep::UninstallDevice);
        }
        if self.formula_installed {
            steps.push(DesktopTaskStep::UninstallFormula);
        }
        steps
    }

    /// Apply an optimistic running state after `ohos-app start|stop` succeeds,
    /// so the row updates immediately without refreshing every desktop app.
    pub fn mark_running(&mut self, running: bool) {
        self.running = Some(running);
        self.error_detail.clear();
        if running && (self.state.is_empty() || self.state == "unknown") {
            self.state = "installed".to_string();
        }
    }

    /// Apply an optimistic device-uninstall state so the row can transition
    /// immediately while a targeted state query confirms it.
    pub fn mark_device_uninstalled(&mut self) {
        self.installed = Some(false);
        self.running = Some(false);
        self.state = "not_installed".to_string();
        self.device_version.clear();
        self.device_code = 0;
        self.reason = "not_installed".to_string();
        self.error_detail.clear();
    }
}

#[derive(Clone, Debug, Default)]
pub struct DesktopState {
    pub id: String,
    pub bundle_id: String,
    pub delivered_version: String,
    pub delivered_code: i64,
    pub variant: String,
    pub installed: Option<bool>,
    pub device_version: String,
    pub device_code: i64,
    pub running: Option<bool>,
    pub state: String,
    pub reason: String,
    pub error_detail: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DesktopPrimaryAction {
    Install,
    InstallDevice,
    Update,
    UpdateFormula,
    Start,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DesktopTaskStep {
    InstallFormula,
    UpgradeFormula,
    Deploy,
    Start,
    UninstallDevice,
    UninstallFormula,
}

impl DesktopTaskStep {
    pub fn changes_formula(self) -> bool {
        matches!(
            self,
            DesktopTaskStep::InstallFormula
                | DesktopTaskStep::UpgradeFormula
                | DesktopTaskStep::UninstallFormula
        )
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DesktopAppAction {
    Install,
    Start,
    Stop,
    Uninstall,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct DesktopCompletionRefresh {
    /// The installed package inventory changed (formula install/upgrade/uninstall).
    pub inventory: bool,
    /// Desktop formula metadata must be reloaded (formula changed).
    pub desktop_inventory: bool,
    /// Query device state for just the affected app.
    pub single_app_state: bool,
    /// Optimistically set the app's running state.
    pub mark_running: Option<bool>,
    /// Optimistically mark the app as uninstalled from the device.
    pub mark_uninstalled: bool,
}

pub fn desktop_completion_refresh(
    completed: DesktopTaskStep,
    formula_changed: bool,
    success: bool,
) -> DesktopCompletionRefresh {
    let mut plan = DesktopCompletionRefresh {
        inventory: formula_changed,
        desktop_inventory: formula_changed,
        single_app_state: completed != DesktopTaskStep::UninstallFormula,
        ..Default::default()
    };
    if success {
        match completed {
            DesktopTaskStep::Start => plan.mark_running = Some(true),
            DesktopTaskStep::UninstallDevice => plan.mark_uninstalled = true,
            _ => {}
        }
    }
    plan
}

pub fn desktop_action_refresh(action: DesktopAppAction, success: bool) -> DesktopCompletionRefresh {
    let mut plan = DesktopCompletionRefresh {
        single_app_state: true,
        ..Default::default()
    };
    if success {
        match action {
            DesktopAppAction::Start => plan.mark_running = Some(true),
            DesktopAppAction::Stop => plan.mark_running = Some(false),
            DesktopAppAction::Uninstall => plan.mark_uninstalled = true,
            DesktopAppAction::Install => {}
        }
    }
    plan
}

pub fn bulk_upgrade_eligible(outdated: bool, pinned: bool, self_managed: bool) -> bool {
    outdated && !pinned && !self_managed
}

/// Sync formula outdated flags from the installed package inventory, which is
/// refreshed after every package write. Entries are `(full_name, name, outdated)`.
pub fn sync_desktop_formula_outdated(apps: &mut [DesktopApp], formulae: &[(String, String, bool)]) {
    for app in apps.iter_mut().filter(|app| app.formula_installed) {
        let short = short_formula(&app.id);
        let matched = formulae
            .iter()
            .find(|(full_name, _, _)| !full_name.is_empty() && full_name == &app.id)
            .or_else(|| {
                if app.id.contains('/') {
                    None
                } else {
                    formulae.iter().find(|(_, name, _)| name == short)
                }
            });
        if let Some((_, _, outdated)) = matched {
            app.formula_outdated = *outdated;
        }
    }
}

fn short_formula(id: &str) -> &str {
    id.rsplit('/').next().unwrap_or(id)
}

pub fn merge_desktop_inventory(
    catalogue: Vec<DesktopApp>,
    delivered: Vec<DesktopApp>,
) -> Vec<DesktopApp> {
    let mut apps = catalogue;
    for delivery in delivered {
        if let Some(app) = apps.iter_mut().find(|app| app.id == delivery.id) {
            app.apply_delivery(&delivery);
        } else {
            let mut app = DesktopApp {
                id: delivery.id.clone(),
                name: delivery.name.clone(),
                ..DesktopApp::default()
            };
            app.apply_delivery(&delivery);
            apps.push(app);
        }
    }
    apps.sort_by(|left, right| left.name.cmp(&right.name));
    apps
}

/// Degraded catalogue for devices without Harmonybrew: keep the website's
/// sideload store usable while all brew-backed debug inventory stays empty.
pub fn sideload_only_catalogue(sideload: Vec<SideloadApp>) -> Vec<DesktopApp> {
    merge_sideload_catalogue(Vec::new(), sideload)
}

/// Merge the website's sideload `.app` catalogue into the local debug
/// catalogue. Apps are matched by Formula name so both channels appear on one
/// row; sideload-only apps remain visible even without a local tap entry.
pub fn merge_sideload_catalogue(
    mut apps: Vec<DesktopApp>,
    sideload: Vec<SideloadApp>,
) -> Vec<DesktopApp> {
    for entry in sideload {
        let formula = entry.formula.clone();
        if let Some(app) = apps
            .iter_mut()
            .find(|app| short_formula(&app.id) == formula.as_str())
        {
            if !entry.name.is_empty() {
                app.name = entry.name.clone();
            }
            if app.desc.is_empty() {
                app.desc = entry.description.clone();
            }
            if app.bundle_id.is_empty() {
                app.bundle_id = entry.bundle_id.clone();
            }
            if app.homepage.is_empty() {
                app.homepage = entry.homepage.clone();
            }
            if app.license.is_empty() {
                app.license = entry.license.clone();
            }
            app.sideload = Some(entry);
        } else {
            let sideload_state = if entry.available {
                "sideload".to_string()
            } else {
                "unavailable".to_string()
            };
            apps.push(DesktopApp {
                id: format!("social4hyq/core/{formula}"),
                name: if entry.name.is_empty() {
                    formula.clone()
                } else {
                    entry.name.clone()
                },
                desc: entry.description.clone(),
                license: entry.license.clone(),
                homepage: entry.homepage.clone(),
                bundle_id: entry.bundle_id.clone(),
                can_install: false,
                state: sideload_state,
                sideload: Some(entry),
                ..DesktopApp::default()
            });
        }
    }
    apps.sort_by(|left, right| {
        left.name
            .to_lowercase()
            .cmp(&right.name.to_lowercase())
            .then_with(|| left.id.cmp(&right.id))
    });
    apps
}

pub fn next_desktop_steps(
    success: bool,
    steps: Vec<DesktopTaskStep>,
) -> Option<Vec<DesktopTaskStep>> {
    (success && !steps.is_empty()).then_some(steps)
}

pub fn apply_download_counts(
    apps: &mut [SideloadApp],
    counts: &std::collections::HashMap<String, u64>,
) {
    for app in apps.iter_mut() {
        if let Some(count) = counts.get(&app.formula) {
            app.download_count = Some(*count);
        }
    }
}

fn sideload_published(app: &DesktopApp) -> &str {
    app.sideload
        .as_ref()
        .map_or("", |sideload| sideload.published_at.as_str())
}

fn sideload_version_published(app: &DesktopApp) -> &str {
    app.sideload.as_ref().map_or("", |sideload| {
        if sideload.version_published_at.is_empty() {
            sideload.published_at.as_str()
        } else {
            sideload.version_published_at.as_str()
        }
    })
}

fn desktop_name_order(left: &DesktopApp, right: &DesktopApp) -> std::cmp::Ordering {
    left.name
        .to_lowercase()
        .cmp(&right.name.to_lowercase())
        .then_with(|| left.id.cmp(&right.id))
}

pub fn compare_desktop_apps(
    left: &DesktopApp,
    right: &DesktopApp,
    sort: usize,
) -> std::cmp::Ordering {
    match sort {
        1 => sideload_published(right)
            .cmp(sideload_published(left))
            .then_with(|| desktop_name_order(left, right)),
        2 => right
            .sideload
            .as_ref()
            .and_then(|sideload| sideload.download_count)
            .cmp(
                &left
                    .sideload
                    .as_ref()
                    .and_then(|sideload| sideload.download_count),
            )
            .then_with(|| sideload_published(right).cmp(sideload_published(left)))
            .then_with(|| desktop_name_order(left, right)),
        3 => sideload_version_published(right)
            .cmp(sideload_version_published(left))
            .then_with(|| sideload_published(right).cmp(sideload_published(left)))
            .then_with(|| desktop_name_order(left, right)),
        _ => desktop_name_order(left, right),
    }
}

pub fn filtered_desktop_apps(
    apps: &[DesktopApp],
    query: &str,
    scope: usize,
    category: usize,
    sort: usize,
) -> Vec<DesktopApp> {
    let query = query.trim().to_lowercase();
    let category_key = match category {
        1 => "self",
        2 => "oss",
        3 => "compat",
        _ => "",
    };
    let mut filtered: Vec<DesktopApp> = apps
        .iter()
        .filter(|app| {
            let scope_matches = match scope {
                1 => app.needs_install(),
                2 => app.installed == Some(true),
                3 => app.has_update(),
                _ => true,
            };
            let category_matches = category_key.is_empty()
                || app
                    .sideload
                    .as_ref()
                    .is_some_and(|sideload| sideload.category == category_key);
            scope_matches
                && category_matches
                && (query.is_empty()
                    || app.name.to_lowercase().contains(&query)
                    || app.id.to_lowercase().contains(&query)
                    || app.bundle_id.to_lowercase().contains(&query)
                    || app.desc.to_lowercase().contains(&query)
                    || app.tap.to_lowercase().contains(&query))
        })
        .cloned()
        .collect();
    filtered.sort_by(|left, right| compare_desktop_apps(left, right, sort));
    filtered
}

#[cfg(test)]
mod tests {
    use super::*;

    fn app(id: &str) -> DesktopApp {
        DesktopApp {
            id: id.to_string(),
            name: id.rsplit('/').next().unwrap_or(id).to_string(),
            can_install: true,
            ..DesktopApp::default()
        }
    }

    #[test]
    fn install_and_update_steps_are_recoverable() {
        let mut available = app("social4hyq/core/demo-desktop");
        assert_eq!(
            available.primary_steps(),
            vec![DesktopTaskStep::InstallFormula, DesktopTaskStep::Deploy]
        );
        available.formula_installed = true;
        available.installed = Some(false);
        available.state = "not_installed".into();
        assert_eq!(available.primary_steps(), vec![DesktopTaskStep::Deploy]);
        available.formula_outdated = true;
        assert_eq!(
            available.primary_steps(),
            vec![DesktopTaskStep::UpgradeFormula, DesktopTaskStep::Deploy]
        );
        available.formula_outdated = false;
        available.state = "update_available".into();
        available.installed = Some(true);
        assert_eq!(available.primary_steps(), vec![DesktopTaskStep::Deploy]);

        available.state = "sideload_installed".into();
        available.running = Some(false);
        assert_eq!(available.primary_steps(), vec![DesktopTaskStep::Start]);
        available.running = Some(true);
        assert!(available.primary_steps().is_empty());
    }

    #[test]
    fn failed_steps_stop_the_sequence_and_refresh_actual_state() {
        let remaining = vec![DesktopTaskStep::UninstallFormula];
        assert_eq!(next_desktop_steps(true, remaining.clone()), Some(remaining));
        assert_eq!(
            next_desktop_steps(false, vec![DesktopTaskStep::UninstallFormula]),
            None
        );
        assert_eq!(next_desktop_steps(true, Vec::new()), None);
    }

    #[test]
    fn device_newer_never_schedules_a_downgrade() {
        let mut newer = app("social4hyq/core/demo-desktop");
        newer.formula_installed = true;
        newer.installed = Some(true);
        newer.state = "device_newer".into();
        assert_eq!(newer.primary_action(), None);
        newer.formula_outdated = true;
        assert_eq!(newer.primary_steps(), vec![DesktopTaskStep::UpgradeFormula]);
    }

    #[test]
    fn start_and_complete_uninstall_follow_device_state() {
        let mut installed = app("social4hyq/core/demo-desktop");
        installed.formula_installed = true;
        installed.installed = Some(true);
        installed.running = Some(false);
        assert_eq!(installed.primary_steps(), vec![DesktopTaskStep::Start]);
        assert_eq!(
            installed.complete_uninstall_steps(),
            vec![
                DesktopTaskStep::UninstallDevice,
                DesktopTaskStep::UninstallFormula,
            ]
        );
        installed.installed = Some(false);
        assert_eq!(
            installed.complete_uninstall_steps(),
            vec![DesktopTaskStep::UninstallFormula]
        );
        installed.installed = None;
        assert!(installed.complete_uninstall_steps().is_empty());
    }

    #[test]
    fn terminal_managed_apps_do_not_offer_direct_installation() {
        let mut harbor = app("social4hyq/core/harbor-desktop");
        harbor.can_install = false;
        assert_eq!(harbor.primary_action(), None);
        harbor.formula_installed = true;
        harbor.installed = Some(false);
        assert_eq!(harbor.primary_action(), None);
    }

    #[test]
    fn self_managed_apps_only_offer_start() {
        let mut brewui = app("social4hyq/core/brewui-desktop");
        brewui.formula_installed = true;
        brewui.formula_outdated = true;
        brewui.installed = Some(true);
        brewui.running = Some(true);
        assert_eq!(brewui.primary_action(), None);
        assert!(brewui.complete_uninstall_steps().is_empty());
        brewui.running = Some(false);
        assert_eq!(brewui.primary_action(), Some(DesktopPrimaryAction::Start));
    }

    #[test]
    fn catalogue_delivery_and_state_remain_separate() {
        let mut catalogue = app("social4hyq/core/avalonia-openharmony");
        catalogue.desc = "Counter sample".into();
        catalogue.catalogue_version = "12.2.2".into();
        let mut delivery = app("social4hyq/core/avalonia-openharmony");
        delivery.delivered_version = "12.2.2".into();
        delivery.bundle_id = "org.avalonia.openharmony.upstreamcounter".into();
        delivery.variant = "basic".into();
        let mut merged = merge_desktop_inventory(vec![catalogue], vec![delivery]);
        assert_eq!(merged.len(), 1);
        assert!(merged[0].formula_installed);
        assert_eq!(merged[0].desc, "Counter sample");
        assert_eq!(
            merged[0].bundle_id,
            "org.avalonia.openharmony.upstreamcounter"
        );
        assert_eq!(merged[0].installed, None);
        let id = merged[0].id.clone();
        merged[0].apply_state(&DesktopState {
            id,
            installed: Some(false),
            state: "not_installed".into(),
            ..DesktopState::default()
        });
        assert_eq!(merged[0].installed, Some(false));
        assert_eq!(merged[0].catalogue_version, "12.2.2");
    }

    #[test]
    fn delivered_only_apps_survive_missing_catalogue_metadata() {
        let mut delivery = app("social4hyq/core/legacy-app");
        delivery.delivered_version = "1.0.0".into();
        let merged = merge_desktop_inventory(Vec::new(), vec![delivery]);
        assert_eq!(merged.len(), 1);
        assert!(merged[0].formula_installed);
        assert_eq!(merged[0].catalogue_version, "1.0.0");
    }

    #[test]
    fn start_only_refreshes_the_affected_app() {
        let plan = desktop_completion_refresh(DesktopTaskStep::Start, false, true);
        assert!(!plan.inventory);
        assert!(!plan.desktop_inventory);
        assert!(plan.single_app_state);
        assert_eq!(plan.mark_running, Some(true));
        assert!(!plan.mark_uninstalled);
    }

    #[test]
    fn formula_steps_refresh_inventory_and_metadata_only_when_needed() {
        let install = desktop_completion_refresh(DesktopTaskStep::InstallFormula, true, true);
        assert!(install.inventory);
        assert!(install.desktop_inventory);
        assert!(install.single_app_state);

        let deploy = desktop_completion_refresh(DesktopTaskStep::Deploy, false, true);
        assert!(!deploy.inventory);
        assert!(!deploy.desktop_inventory);
        assert!(deploy.single_app_state);

        let uninstall_formula =
            desktop_completion_refresh(DesktopTaskStep::UninstallFormula, true, true);
        assert!(uninstall_formula.inventory);
        assert!(uninstall_formula.desktop_inventory);
        assert!(!uninstall_formula.single_app_state);
    }

    #[test]
    fn failed_steps_reconcile_without_optimistic_state() {
        let plan = desktop_completion_refresh(DesktopTaskStep::Start, false, false);
        assert!(!plan.inventory);
        assert!(!plan.desktop_inventory);
        assert!(plan.single_app_state);
        assert_eq!(plan.mark_running, None);
    }

    #[test]
    fn stop_and_device_uninstall_are_targeted() {
        let stop = desktop_action_refresh(DesktopAppAction::Stop, true);
        assert!(!stop.inventory);
        assert!(!stop.desktop_inventory);
        assert!(stop.single_app_state);
        assert_eq!(stop.mark_running, Some(false));

        let uninstall = desktop_action_refresh(DesktopAppAction::Uninstall, true);
        assert!(!uninstall.inventory);
        assert!(!uninstall.desktop_inventory);
        assert!(uninstall.mark_uninstalled);
    }

    #[test]
    fn optimistic_running_and_uninstall_updates_are_local() {
        let mut demo = app("social4hyq/core/demo-desktop");
        demo.formula_installed = true;
        demo.installed = Some(true);
        demo.running = Some(false);
        demo.state = "installed".into();
        demo.mark_running(true);
        assert_eq!(demo.running, Some(true));
        demo.mark_running(false);
        assert_eq!(demo.running, Some(false));
        demo.mark_device_uninstalled();
        assert_eq!(demo.installed, Some(false));
        assert_eq!(demo.running, Some(false));
        assert_eq!(demo.state, "not_installed");
    }

    #[test]
    fn bulk_upgrade_excludes_pinned_and_self_managed_packages() {
        assert!(bulk_upgrade_eligible(true, false, false));
        assert!(!bulk_upgrade_eligible(false, false, false));
        assert!(!bulk_upgrade_eligible(true, true, false));
        assert!(!bulk_upgrade_eligible(true, false, true));
    }

    #[test]
    fn desktop_updates_ignore_self_managed_apps() {
        let mut brewui = app("social4hyq/core/brewui-desktop");
        brewui.formula_installed = true;
        brewui.installed = Some(true);
        brewui.formula_outdated = true;
        brewui.state = "update_available".into();
        assert!(!brewui.has_update());
        assert!(filtered_desktop_apps(&[brewui], "", 3, 0, 0).is_empty());

        let mut harbor = app("social4hyq/core/harbor-desktop");
        harbor.formula_installed = true;
        harbor.installed = Some(true);
        harbor.state = "update_available".into();
        assert!(!harbor.has_update());

        let mut normal = app("social4hyq/core/demo-desktop");
        normal.formula_installed = true;
        normal.installed = Some(true);
        normal.state = "update_available".into();
        assert!(normal.has_update());
    }

    #[test]
    fn formula_outdated_syncs_from_latest_package_inventory() {
        let mut stale = app("social4hyq/core/orca-desktop");
        stale.formula_installed = true;
        stale.installed = Some(true);
        stale.formula_outdated = true;
        stale.state = "installed".into();
        let mut other_tap = app("other/core/orca-desktop");
        other_tap.formula_installed = true;
        other_tap.formula_outdated = true;
        let mut apps = vec![stale, other_tap];
        let formulae = vec![
            (
                "social4hyq/core/orca-desktop".to_string(),
                "orca-desktop".to_string(),
                false,
            ),
            (
                "other/core/orca-desktop".to_string(),
                "orca-desktop".to_string(),
                true,
            ),
        ];
        sync_desktop_formula_outdated(&mut apps, &formulae);
        assert!(!apps[0].formula_outdated);
        assert!(!apps[0].has_update());
        assert!(apps[1].formula_outdated);

        sync_desktop_formula_outdated(
            &mut apps,
            &[(
                "social4hyq/core/orca-desktop".to_string(),
                "orca-desktop".to_string(),
                true,
            )],
        );
        assert!(apps[0].formula_outdated);
        assert!(apps[0].has_update());
    }

    #[test]
    fn filters_cover_discovery_installation_and_updates() {
        let mut available = app("social4hyq/core/available-desktop");
        available.desc = "Useful editor".into();
        let mut delivered = app("social4hyq/core/delivered-desktop");
        delivered.formula_installed = true;
        delivered.installed = Some(false);
        delivered.state = "not_installed".into();
        let mut installed = app("social4hyq/core/installed-desktop");
        installed.formula_installed = true;
        installed.installed = Some(true);
        installed.running = Some(true);
        let mut outdated = app("social4hyq/core/outdated-desktop");
        outdated.formula_installed = true;
        outdated.formula_outdated = true;
        outdated.installed = Some(true);
        let apps = vec![available, delivered, installed, outdated];
        assert_eq!(filtered_desktop_apps(&apps, "", 0, 0, 0).len(), 4);
        assert_eq!(filtered_desktop_apps(&apps, "", 1, 0, 0).len(), 2);
        assert_eq!(filtered_desktop_apps(&apps, "", 2, 0, 0).len(), 2);
        assert_eq!(filtered_desktop_apps(&apps, "", 3, 0, 0).len(), 1);
        let found = filtered_desktop_apps(&apps, "editor", 0, 0, 0);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].name, "available-desktop");
    }

    fn sideload(formula: &str, title: &str, version: &str) -> SideloadApp {
        SideloadApp {
            available: true,
            formula: formula.to_string(),
            name: title.to_string(),
            description: "Website description".into(),
            version: version.to_string(),
            version_code: 4004,
            bundle_id: "com.example.demo".into(),
            size: 9_674_396,
            sha256: "abc123".into(),
            download_url: "https://atomgit.com/social4hyq/homebrew-core/releases/download/demo.app"
                .into(),
            mirror_url: "https://github.com/social4hyq/homebrew-core/releases/download/demo.tar.xz"
                .into(),
            detail_url: "https://hybrora.com/hmapp/apps/demo-desktop.html".into(),
            ..SideloadApp::default()
        }
    }

    #[test]
    fn sideload_catalogue_merges_by_formula_and_keeps_channels_separate() {
        let mut debug = app("social4hyq/core/demo-desktop");
        debug.tap = "social4hyq/core".into();
        debug.formula_installed = true;
        debug.installed = Some(true);
        debug.running = Some(false);
        let merged =
            merge_sideload_catalogue(vec![debug], vec![sideload("demo-desktop", "Demo", "1.2.0")]);
        assert_eq!(merged.len(), 1);
        let demo = &merged[0];
        assert_eq!(demo.name, "Demo");
        assert!(demo.has_debug_channel());
        assert!(demo.sideload_downloadable());
        assert_eq!(demo.sideload.as_ref().unwrap().version, "1.2.0");
        assert_eq!(demo.installed, Some(true));
        assert_eq!(demo.primary_action(), Some(DesktopPrimaryAction::Start));
    }

    #[test]
    fn website_only_apps_are_visible_without_debug_installation() {
        let merged =
            merge_sideload_catalogue(Vec::new(), vec![sideload("demo-desktop", "Demo", "1.2.0")]);
        assert_eq!(merged.len(), 1);
        let demo = &merged[0];
        assert_eq!(demo.id, "social4hyq/core/demo-desktop");
        assert_eq!(demo.name, "Demo");
        assert_eq!(demo.desc, "Website description");
        assert!(!demo.has_debug_channel());
        assert!(demo.sideload_downloadable());
        assert_eq!(demo.primary_action(), None);
        assert!(demo.complete_uninstall_steps().is_empty());
    }

    #[test]
    fn no_brew_degraded_view_keeps_sideload_store_downloadable() {
        let merged = sideload_only_catalogue(vec![sideload("demo-desktop", "Demo", "1.2.0")]);
        assert_eq!(merged.len(), 1);
        assert!(merged[0].sideload_downloadable());
        assert!(!merged[0].formula_installed);
        assert!(!merged[0].has_debug_channel());
    }

    #[test]
    fn self_managed_detection_uses_formula_id_not_website_title() {
        let sideload = sideload("brewui-desktop", "BrewUI", "0.4.0");
        let mut brewui = app("social4hyq/core/brewui-desktop");
        brewui.tap = "social4hyq/core".into();
        brewui.formula_installed = true;
        brewui.installed = Some(true);
        brewui.running = Some(true);
        let merged = merge_sideload_catalogue(vec![brewui], vec![sideload]);
        assert_eq!(merged[0].name, "BrewUI");
        assert_eq!(merged[0].primary_action(), None);
        assert!(merged[0].complete_uninstall_steps().is_empty());
    }

    fn catalogued(
        formula: &str,
        published_at: &str,
        version_published_at: &str,
        download_count: Option<u64>,
        category: &str,
    ) -> DesktopApp {
        let mut desktop = app(&format!("social4hyq/core/{formula}"));
        desktop.name = formula.to_string();
        desktop.sideload = Some(SideloadApp {
            available: true,
            formula: formula.to_string(),
            published_at: published_at.to_string(),
            version_published_at: version_published_at.to_string(),
            download_count,
            category: category.to_string(),
            ..SideloadApp::default()
        });
        desktop
    }

    fn names(apps: &[DesktopApp]) -> Vec<&str> {
        apps.iter().map(|app| app.name.as_str()).collect()
    }

    #[test]
    fn sideload_sorts_match_hmapp_ordering_semantics() {
        let apps = vec![
            catalogued(
                "repackaged",
                "2026-12-26T02:00:00Z",
                "2026-12-12T06:00:00Z",
                Some(5),
                "oss",
            ),
            catalogued(
                "brand-new",
                "2026-12-27T02:00:00Z",
                "2026-12-27T01:00:00Z",
                Some(2),
                "self",
            ),
            catalogued(
                "popular",
                "2026-12-20T02:00:00Z",
                "2026-12-01T06:00:00Z",
                Some(30),
                "compat",
            ),
            app("social4hyq/core/local-only"),
        ];
        assert_eq!(
            names(&filtered_desktop_apps(&apps, "", 0, 0, 1)),
            vec!["brand-new", "repackaged", "popular", "local-only"]
        );
        assert_eq!(
            names(&filtered_desktop_apps(&apps, "", 0, 0, 2)),
            vec!["popular", "repackaged", "brand-new", "local-only"]
        );
        assert_eq!(
            names(&filtered_desktop_apps(&apps, "", 0, 0, 3)),
            vec!["brand-new", "repackaged", "popular", "local-only"]
        );
        assert_eq!(
            names(&filtered_desktop_apps(&apps, "", 0, 0, 0)),
            vec!["brand-new", "local-only", "popular", "repackaged"]
        );
    }

    #[test]
    fn popular_ties_break_by_update_and_unknown_counts_stay_last() {
        let apps = vec![
            catalogued(
                "older-high",
                "2026-12-20T00:00:00Z",
                "2026-12-20T00:00:00Z",
                Some(10),
                "oss",
            ),
            catalogued(
                "newer-high",
                "2026-12-25T00:00:00Z",
                "2026-12-25T00:00:00Z",
                Some(10),
                "oss",
            ),
            catalogued(
                "zero-count",
                "2026-12-26T00:00:00Z",
                "2026-12-26T00:00:00Z",
                Some(0),
                "oss",
            ),
            catalogued(
                "uncounted",
                "2026-12-27T00:00:00Z",
                "2026-12-27T00:00:00Z",
                None,
                "oss",
            ),
        ];
        assert_eq!(
            names(&filtered_desktop_apps(&apps, "", 0, 0, 2)),
            vec!["newer-high", "older-high", "zero-count", "uncounted"]
        );
    }

    #[test]
    fn download_stats_override_counts_and_category_combines_with_scope_and_search() {
        let mut first = catalogued(
            "alpha-desktop",
            "2026-12-27T00:00:00Z",
            "2026-12-20T00:00:00Z",
            Some(3),
            "self",
        );
        first.formula_installed = true;
        first.installed = Some(true);
        first.formula_outdated = true;
        first.desc = "Editor".into();
        let mut second = catalogued(
            "beta-desktop",
            "2026-12-26T00:00:00Z",
            "2026-12-26T00:00:00Z",
            Some(3),
            "oss",
        );
        second.formula_installed = true;
        second.installed = Some(true);
        second.desc = "Editor".into();
        let mut apps = vec![first, second];
        let mut counts = std::collections::HashMap::new();
        counts.insert("alpha-desktop".to_string(), 42);
        apps[0].sideload.as_mut().unwrap().download_count = Some(42);
        let mut sideloads: Vec<SideloadApp> =
            apps.iter().filter_map(|app| app.sideload.clone()).collect();
        apply_download_counts(&mut sideloads, &counts);
        assert_eq!(sideloads[0].download_count, Some(42));
        assert_eq!(sideloads[1].download_count, Some(3));
        assert_eq!(
            names(&filtered_desktop_apps(&apps, "editor", 3, 1, 0)),
            vec!["alpha-desktop"]
        );
        assert!(filtered_desktop_apps(&apps, "editor", 3, 2, 0).is_empty());
        assert!(filtered_desktop_apps(&apps, "editor", 3, 3, 0).is_empty());
    }
}
