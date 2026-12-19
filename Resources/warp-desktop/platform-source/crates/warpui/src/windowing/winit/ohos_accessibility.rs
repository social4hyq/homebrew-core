//! ArkUI accessibility provider for Warp's self-drawn XComponent surfaces.
//!
//! WarpUI renders through a single wgpu canvas, so ArkUI cannot infer controls
//! from the component tree. This module attaches an
//! `ArkUI_AccessibilityProvider` to each XComponent and exposes a small virtual
//! node tree containing Warp's current announcement, recent announcements and
//! a few window-level actions.

use std::cell::RefCell;
use std::collections::{HashMap, HashSet, VecDeque};
use std::ffi::CStr;

use ohos_accessibility_binding::{
    AccessibleRect, AccessibilityError, ActionArguments, ActionType, ElementInfo, ElementInfoList,
    EventInfo, EventType, FocusMoveDirection, FocusType, Provider, ProviderCallbacks,
    ProviderRegistration, Result as A11yResult, SearchMode,
};
use parking_lot::Mutex;
use warpui_core::accessibility::{AccessibilityContent, WarpA11yRole};

use super::ohos::{OhosSystemAction, push_system_action};

const ROOT_ID: i32 = 0;
const CURRENT_ID: i32 = 1;
const HISTORY_BASE_ID: i32 = 2;
const ACTION_BASE_ID: i32 = HISTORY_BASE_ID + MAX_HISTORY as i32;
const ROOT_PARENT_ID: i32 = -2_100_000;
const MAX_HISTORY: usize = 8;
const MAX_MESSAGES: usize = MAX_HISTORY + 1;
const MAX_TEXT_CHARS: usize = 2048;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum QuickAction {
    NewWindow,
    NewTab,
    NewAgentConversation,
    OpenSettings,
    MinimizeWindow,
    ToggleFullscreen,
    CloseWindow,
    Quit,
}

const QUICK_ACTIONS: [(i32, QuickAction, &str); 8] = [
    (ACTION_BASE_ID, QuickAction::NewWindow, "New window"),
    (ACTION_BASE_ID + 1, QuickAction::NewTab, "New tab"),
    (
        ACTION_BASE_ID + 2,
        QuickAction::NewAgentConversation,
        "New agent conversation",
    ),
    (ACTION_BASE_ID + 3, QuickAction::OpenSettings, "Open settings"),
    (ACTION_BASE_ID + 4, QuickAction::MinimizeWindow, "Minimize window"),
    (ACTION_BASE_ID + 5, QuickAction::ToggleFullscreen, "Toggle fullscreen"),
    (ACTION_BASE_ID + 6, QuickAction::CloseWindow, "Close window"),
    (ACTION_BASE_ID + 7, QuickAction::Quit, "Quit Warp"),
];

#[derive(Clone, Debug)]
struct Message {
    value: String,
    help: Option<String>,
    role: WarpA11yRole,
}

impl Message {
    fn from_content(content: &AccessibilityContent) -> Self {
        Self {
            value: truncate_text(content.value.clone()),
            help: content
                .help
                .as_deref()
                .map(str::trim)
                .filter(|help| !help.is_empty())
                .map(|help| truncate_text(help.to_owned())),
            role: content.role,
        }
    }

    fn spoken_text(&self) -> String {
        match self.help.as_deref() {
            Some(help) if !help.is_empty() => format!("{} {help}", self.value),
            _ => self.value.clone(),
        }
    }
}

fn truncate_text(mut text: String) -> String {
    if text.chars().count() > MAX_TEXT_CHARS {
        text = text.chars().take(MAX_TEXT_CHARS).collect();
    }
    text
}

#[derive(Default)]
struct A11yState {
    messages: VecDeque<Message>,
    accessibility_focus: Option<i32>,
}

impl A11yState {
    fn history_count(&self) -> usize {
        self.messages.len().saturating_sub(1).min(MAX_HISTORY)
    }

    fn message_for_node(&self, node_id: i32) -> Option<&Message> {
        if node_id == CURRENT_ID {
            return self.messages.back();
        }
        if node_id >= HISTORY_BASE_ID {
            let index = (node_id - HISTORY_BASE_ID) as usize;
            let history_count = self.history_count();
            if index < history_count {
                // Expose history newest-first after the current message.
                let message_index = history_count - 1 - index;
                return self.messages.get(message_index);
            }
        }
        None
    }

    fn node_exists(&self, node_id: i32) -> bool {
        node_id == ROOT_ID
            || self.message_for_node(node_id).is_some()
            || QUICK_ACTIONS.iter().any(|(id, _, _)| *id == node_id)
    }

    fn children_of(&self, node_id: i32) -> Vec<i32> {
        if node_id != ROOT_ID {
            return Vec::new();
        }
        let mut children = Vec::new();
        if !self.messages.is_empty() {
            children.push(CURRENT_ID);
            for index in 0..self.history_count() {
                children.push(HISTORY_BASE_ID + index as i32);
            }
        }
        children.extend(QUICK_ACTIONS.iter().map(|(id, _, _)| *id));
        children
    }

    fn element_parent_id(&self, node_id: i32) -> Option<i32> {
        if node_id == ROOT_ID {
            Some(ROOT_PARENT_ID)
        } else if self.node_exists(node_id) {
            Some(ROOT_ID)
        } else {
            None
        }
    }

    fn search_parent(&self, node_id: i32) -> Option<i32> {
        if node_id == ROOT_ID {
            None
        } else if self.node_exists(node_id) {
            Some(ROOT_ID)
        } else {
            None
        }
    }
}

static STATE: Mutex<Option<A11yState>> = Mutex::new(None);
static KNOWN_WINDOWS: Mutex<Option<HashSet<i64>>> = Mutex::new(None);

thread_local! {
    static REGISTRATIONS: RefCell<HashMap<i64, ProviderRegistration<'static>>> =
        RefCell::new(HashMap::new());
}

fn with_state<R>(callback: impl FnOnce(&mut A11yState) -> R) -> R {
    let mut state = STATE.lock();
    callback(state.get_or_insert_with(A11yState::default))
}

pub(crate) fn record_content(content: &AccessibilityContent) {
    let message = Message::from_content(content);
    with_state(|state| {
        if state
            .messages
            .back()
            .is_some_and(|last| last.value == message.value && last.help == message.help)
        {
            return;
        }
        state.messages.push_back(message);
        while state.messages.len() > MAX_MESSAGES {
            state.messages.pop_front();
        }
        if let Some(focus) = state.accessibility_focus
            && !state.node_exists(focus)
        {
            state.accessibility_focus = None;
        }
    });
}

pub(crate) fn note_window(raw_window_id: i64) {
    let mut known = KNOWN_WINDOWS.lock();
    known
        .get_or_insert_with(HashSet::new)
        .insert(raw_window_id);
}

pub(crate) fn forget_window(raw_window_id: i64) {
    if let Some(known) = KNOWN_WINDOWS.lock().as_mut() {
        known.remove(&raw_window_id);
    }
    REGISTRATIONS.with(|registrations| {
        registrations.borrow_mut().remove(&raw_window_id);
    });
}

pub(crate) fn on_screen_reader_state_changed(enabled: bool) {
    if !enabled {
        return;
    }
    let windows: Vec<i64> = {
        let known = KNOWN_WINDOWS.lock();
        match known.as_ref() {
            Some(known) => known.iter().copied().collect(),
            None => vec![0],
        }
    };
    for window_id in windows {
        ensure_provider(window_id);
    }
}

pub(crate) fn ensure_provider(raw_window_id: i64) {
    note_window(raw_window_id);
    if REGISTRATIONS.with(|registrations| registrations.borrow().contains_key(&raw_window_id)) {
        return;
    }
    let Some(app) = super::ohos::openharmony_app() else {
        return;
    };
    let instance_id = format!("warp-ohos-{raw_window_id}");
    let result = app.with_xcomponent_for(raw_window_id, |xcomponent| {
        let native = xcomponent.native_xcomponent();
        let provider = match native.accessibility_provider() {
            Ok(provider) => provider,
            Err(error) => {
                return Err(format!("accessibility_provider failed: {error}"));
            }
        };
        let provider_raw = provider.as_raw() as usize;
        // SAFETY: the provider is owned by the live XComponent and removed when
        // the window is destroyed; the registration keeps that lifetime tied to
        // the window entry stored in REGISTRATIONS.
        let provider_static: Provider<'static> = unsafe { Provider::from_raw(provider.as_raw()) }
            .map_err(|error| format!("invalid accessibility provider: {error}"))?;
        let callbacks = OhosAccessibilityCallbacks {
            raw_window_id,
            provider_raw,
        };
        let registration = provider_static
            .register_callbacks_with_instance(&instance_id, callbacks)
            .map_err(|error| format!("register callbacks failed: {error}"))?;
        Ok(registration)
    });
    match result {
        Some(Ok(registration)) => {
            REGISTRATIONS.with(|registrations| {
                registrations
                    .borrow_mut()
                    .insert(raw_window_id, registration);
            });
            log::info!("OHOS accessibility provider registered for window {raw_window_id}");
        }
        Some(Err(error)) => {
            log::warn!(
                "OHOS accessibility provider registration failed for window {raw_window_id}: {error}"
            );
        }
        None => {
            log::debug!("OHOS accessibility provider: XComponent {raw_window_id} is not mounted yet");
        }
    }
}

fn component_type(role: WarpA11yRole) -> &'static str {
    match role {
        WarpA11yRole::ButtonRole => "button",
        WarpA11yRole::CheckboxRole => "checkbox",
        WarpA11yRole::HelpRole => "text",
        WarpA11yRole::ImageRole => "image",
        WarpA11yRole::LinkRole => "link",
        WarpA11yRole::ListRole => "list",
        WarpA11yRole::MenuItemRole => "menuItem",
        WarpA11yRole::MenuRole => "menu",
        WarpA11yRole::PopoverRole => "dialog",
        WarpA11yRole::ScrollareaRole => "scroll",
        WarpA11yRole::TextRole => "text",
        WarpA11yRole::TextareaRole | WarpA11yRole::TextfieldRole => "textInput",
        WarpA11yRole::WindowRole | WarpA11yRole::UserAction => "text",
    }
}

fn root_rect(raw_window_id: i64) -> AccessibleRect {
    let Some(app) = super::ohos::openharmony_app() else {
        return AccessibleRect {
            left: 0,
            top: 0,
            right: 1,
            bottom: 1,
        };
    };
    let rect = app.content_rect_for(raw_window_id);
    let right = rect.left.saturating_add(rect.width);
    let bottom = rect.top.saturating_add(rect.height);
    if right > rect.left && bottom > rect.top {
        AccessibleRect {
            left: rect.left,
            top: rect.top,
            right,
            bottom,
        }
    } else {
        AccessibleRect {
            left: 0,
            top: 0,
            right: 1,
            bottom: 1,
        }
    }
}

fn node_rect(state: &A11yState, raw_window_id: i64, node_id: i32) -> AccessibleRect {
    let root = root_rect(raw_window_id);
    if node_id == ROOT_ID {
        return root;
    }
    let children = state.children_of(ROOT_ID);
    let index = children
        .iter()
        .position(|&child| child == node_id)
        .unwrap_or(0) as i32;
    let count = children.len().max(1) as i32;
    let total_height = (root.bottom - root.top).max(1);
    let row_height = (total_height / count).max(1);
    let top = root.top.saturating_add(index.saturating_mul(row_height));
    let bottom = (top + row_height - 4).max(top + 1).min(root.bottom);
    AccessibleRect {
        left: root.left.saturating_add(8),
        top,
        right: (root.right - 8).max(root.left + 9),
        bottom,
    }
}

fn populate_element(
    element: &mut ElementInfo<'_>,
    state: &A11yState,
    raw_window_id: i64,
    node_id: i32,
) -> A11yResult<()> {
    let is_root = node_id == ROOT_ID;
    let is_action = QUICK_ACTIONS.iter().any(|(id, _, _)| *id == node_id);
    let message = state.message_for_node(node_id);
    let action = QUICK_ACTIONS
        .iter()
        .find(|(id, _, _)| *id == node_id)
        .map(|(_, action, _)| *action);

    let parent_id = state
        .element_parent_id(node_id)
        .ok_or(AccessibilityError::BadParameter)?;
    let child_ids: Vec<i64> = state
        .children_of(node_id)
        .into_iter()
        .map(i64::from)
        .collect();

    element
        .set_element_id(node_id)?
        .set_parent_id(parent_id)?
        .set_component_type(if is_root {
            "root"
        } else if is_action {
            "button"
        } else {
            component_type(message.map(|m| m.role).unwrap_or(WarpA11yRole::TextRole))
        })?
        .set_enabled(true)?
        .set_visible(true)?
        .set_focusable(!is_root)?
        .set_focused(false)?
        .set_accessibility_focused(state.accessibility_focus == Some(node_id))?
        .set_selected(false)?
        .set_clickable(!is_root)?
        .set_long_clickable(false)?
        .set_scrollable(false)?
        .set_editable(false)?
        .set_password(false)?
        .set_accessibility_level(if is_root { "no" } else { "yes" })?
        .set_screen_rect(node_rect(state, raw_window_id, node_id))?;

    if !child_ids.is_empty() {
        element.set_child_node_ids(&child_ids)?;
    }

    if is_root {
        element
            .set_accessibility_text("Warp")?
            .set_contents("Warp")?;
    } else if let Some(action) = action {
        let label = QUICK_ACTIONS
            .iter()
            .find(|(_, candidate, _)| *candidate == action)
            .map(|(_, _, label)| *label)
            .unwrap_or("Action");
        element
            .set_accessibility_text(label)?
            .set_contents(label)?;
    } else if let Some(message) = message {
        element
            .set_accessibility_text(&message.value)?
            .set_contents(&message.value)?;
        if let Some(help) = message.help.as_deref() {
            element.set_accessibility_description(help)?;
        }
    } else {
        return Err(AccessibilityError::BadParameter);
    }

    if !is_root {
        let mut actions = Vec::with_capacity(2);
        if state.accessibility_focus == Some(node_id) {
            actions.push((
                ActionType::ClearAccessibilityFocus,
                c"clear accessibility focus",
            ));
        } else {
            actions.push((
                ActionType::GainAccessibilityFocus,
                c"gain accessibility focus",
            ));
        }
        actions.push((ActionType::Click, c"click"));
        element.set_operation_actions(&actions)?;
    }
    Ok(())
}

fn search_node_ids(state: &A11yState, target_id: i32, mode: SearchMode) -> Vec<i32> {
    let mut result = Vec::new();
    let mut push = |id: i32, result: &mut Vec<i32>| {
        if !result.contains(&id) {
            result.push(id);
        }
    };
    push(target_id, &mut result);
    if mode.contains(SearchMode::PREDECESSORS) {
        let mut parent = state.search_parent(target_id);
        while let Some(id) = parent {
            push(id, &mut result);
            parent = state.search_parent(id);
        }
    }
    if mode.contains(SearchMode::SIBLINGS)
        && let Some(parent_id) = state.search_parent(target_id)
    {
        for child in state.children_of(parent_id) {
            push(child, &mut result);
        }
    }
    if mode.contains(SearchMode::CHILDREN) {
        for child in state.children_of(target_id) {
            push(child, &mut result);
        }
    }
    if mode.contains(SearchMode::RECURSIVE_CHILDREN) {
        // Match ArkUI's expected pre-order traversal and contiguous element ids.
        let mut stack: Vec<i32> = state.children_of(target_id).into_iter().rev().collect();
        while let Some(id) = stack.pop() {
            push(id, &mut result);
            let children = state.children_of(id);
            stack.extend(children.into_iter().rev());
        }
    }
    result
}

fn focusable_nodes(state: &A11yState) -> Vec<i32> {
    state.children_of(ROOT_ID)
}

fn node_search_text(state: &A11yState, node_id: i32) -> String {
    if node_id == ROOT_ID {
        return "Warp".to_owned();
    }
    if let Some((_, _, label)) = QUICK_ACTIONS.iter().find(|(id, _, _)| *id == node_id) {
        return (*label).to_owned();
    }
    if let Some(message) = state.message_for_node(node_id) {
        return match message.help.as_deref() {
            Some(help) => format!("{} {help}", message.value),
            None => message.value.clone(),
        };
    }
    String::new()
}

fn quick_action_for_node(node_id: i32) -> Option<QuickAction> {
    QUICK_ACTIONS
        .iter()
        .find(|(id, _, _)| *id == node_id)
        .map(|(_, action, _)| *action)
}

#[derive(Clone, Copy)]
struct OhosAccessibilityCallbacks {
    raw_window_id: i64,
    provider_raw: usize,
}

impl OhosAccessibilityCallbacks {
    fn send_node_event(&self, state: &A11yState, node_id: i32, event_type: EventType) -> A11yResult<()> {
        let mut element = ElementInfo::new()?;
        populate_element(
            &mut element,
            state,
            self.raw_window_id,
            node_id,
        )?;
        let mut event = EventInfo::new()?;
        event.set_event_type(event_type)?;
        event.set_element_info(&element)?;
        let provider = unsafe { Provider::from_raw(self.provider_raw as *mut _)? };
        provider.send_event(&event, None);
        Ok(())
    }
}

impl ProviderCallbacks for OhosAccessibilityCallbacks {
    fn find_node_infos_by_id(
        &self,
        element_id: i64,
        mode: SearchMode,
        _request_id: i32,
        elements: &mut ElementInfoList<'_>,
    ) -> A11yResult<()> {
        let target_id = if element_id == -1 {
            ROOT_ID
        } else {
            i32::try_from(element_id).map_err(|_| AccessibilityError::BadParameter)?
        };
        let ids = with_state(|state| {
            if !state.node_exists(target_id) {
                return Err(AccessibilityError::BadParameter);
            }
            Ok(search_node_ids(state, target_id, mode))
        })?;
        with_state(|state| {
            for id in ids {
                let mut element = elements.add()?;
                if let Err(error) = populate_element(&mut element, state, self.raw_window_id, id) {
                    log::warn!(
                        "OHOS a11y populate failed window={} node={id}: {error}",
                        self.raw_window_id
                    );
                    return Err(error);
                }
            }
            Ok(())
        })
    }

    fn find_node_infos_by_text(
        &self,
        element_id: i64,
        text: &CStr,
        _request_id: i32,
        elements: &mut ElementInfoList<'_>,
    ) -> A11yResult<()> {
        let needle = text.to_string_lossy().to_lowercase();
        if needle.is_empty() {
            return Err(AccessibilityError::BadParameter);
        }
        let target_id = if element_id == -1 {
            ROOT_ID
        } else {
            i32::try_from(element_id).map_err(|_| AccessibilityError::BadParameter)?
        };
        with_state(|state| {
            if !state.node_exists(target_id) {
                return Err(AccessibilityError::BadParameter);
            }
            let mut ids = vec![target_id];
            let mut stack = state.children_of(target_id);
            stack.reverse();
            while let Some(id) = stack.pop() {
                ids.push(id);
                let mut children = state.children_of(id);
                children.reverse();
                stack.extend(children);
            }
            for id in ids {
                if !node_search_text(state, id).to_lowercase().contains(&needle) {
                    continue;
                }
                let mut element = elements.add()?;
                populate_element(&mut element, state, self.raw_window_id, id)?;
            }
            Ok(())
        })
    }

    fn find_focused_node(
        &self,
        _element_id: i64,
        focus_type: FocusType,
        _request_id: i32,
        element: &mut ElementInfo<'_>,
    ) -> A11yResult<()> {
        with_state(|state| {
            let node_id = match focus_type {
                FocusType::Input => {
                    if state.messages.is_empty() {
                        ROOT_ID
                    } else {
                        CURRENT_ID
                    }
                }
                FocusType::Accessibility => state
                    .accessibility_focus
                    .filter(|id| state.node_exists(*id))
                    .ok_or(AccessibilityError::Failed)?,
                FocusType::Invalid => return Err(AccessibilityError::BadParameter),
            };
            populate_element(element, state, self.raw_window_id, node_id)
        })
    }

    fn find_next_focus_node(
        &self,
        element_id: i64,
        direction: FocusMoveDirection,
        _request_id: i32,
        element: &mut ElementInfo<'_>,
    ) -> A11yResult<()> {
        let current_id = if element_id == -1 {
            ROOT_ID
        } else {
            i32::try_from(element_id).map_err(|_| AccessibilityError::BadParameter)?
        };
        with_state(|state| {
            if !state.node_exists(current_id) {
                return Err(AccessibilityError::BadParameter);
            }
            let focusable = focusable_nodes(state);
            if focusable.is_empty() {
                return Err(AccessibilityError::Failed);
            }
            let next_id = if current_id == ROOT_ID {
                match direction {
                    FocusMoveDirection::Backward
                    | FocusMoveDirection::Left
                    | FocusMoveDirection::Up => *focusable
                        .last()
                        .ok_or(AccessibilityError::Failed)?,
                    FocusMoveDirection::Forward
                    | FocusMoveDirection::Right
                    | FocusMoveDirection::Down => focusable[0],
                    FocusMoveDirection::Invalid => return Err(AccessibilityError::BadParameter),
                }
            } else {
                let index = focusable
                    .iter()
                    .position(|&id| id == current_id)
                    .ok_or(AccessibilityError::Failed)?;
                match direction {
                    FocusMoveDirection::Forward
                    | FocusMoveDirection::Right
                    | FocusMoveDirection::Down => focusable
                        .get(index + 1)
                        .copied()
                        .ok_or(AccessibilityError::Failed)?,
                    FocusMoveDirection::Backward
                    | FocusMoveDirection::Left
                    | FocusMoveDirection::Up => index
                        .checked_sub(1)
                        .and_then(|index| focusable.get(index))
                        .copied()
                        .ok_or(AccessibilityError::Failed)?,
                    FocusMoveDirection::Invalid => return Err(AccessibilityError::BadParameter),
                }
            };
            populate_element(element, state, self.raw_window_id, next_id)
        })
    }

    fn execute_action(
        &self,
        element_id: i64,
        action: ActionType,
        _arguments: &ActionArguments<'_>,
        _request_id: i32,
    ) -> A11yResult<()> {
        let node_id = i32::try_from(element_id).map_err(|_| AccessibilityError::BadParameter)?;
        match action {
            ActionType::GainAccessibilityFocus => with_state(|state| {
                if node_id == ROOT_ID || !state.node_exists(node_id) {
                    return Err(AccessibilityError::BadParameter);
                }
                state.accessibility_focus = Some(node_id);
                self.send_node_event(state, node_id, EventType::AccessibilityFocused)
            }),
            ActionType::ClearAccessibilityFocus => with_state(|state| {
                if !state.node_exists(node_id) {
                    return Err(AccessibilityError::BadParameter);
                }
                if state.accessibility_focus == Some(node_id) {
                    state.accessibility_focus = None;
                }
                self.send_node_event(state, node_id, EventType::AccessibilityFocusCleared)
            }),
            ActionType::Click => {
                if node_id == ROOT_ID {
                    return Err(AccessibilityError::Unsupported);
                }
                let (message_text, quick_action) = with_state(|state| {
                    if !state.node_exists(node_id) {
                        return Err(AccessibilityError::BadParameter);
                    }
                    let text = state
                        .message_for_node(node_id)
                        .map(Message::spoken_text);
                    Ok((text, quick_action_for_node(node_id)))
                })?;
                if let Some(action) = quick_action {
                    match action {
                        QuickAction::NewWindow => {
                            push_system_action(OhosSystemAction::NewWindow);
                        }
                        QuickAction::NewTab => {
                            push_system_action(OhosSystemAction::OpenUri(
                                "warposs://action/new_tab?path=~".to_owned(),
                            ));
                        }
                        QuickAction::NewAgentConversation => {
                            push_system_action(OhosSystemAction::OpenUri(
                                "warposs://action/new_agent_conversation".to_owned(),
                            ));
                        }
                        QuickAction::OpenSettings => {
                            push_system_action(OhosSystemAction::OpenUri(
                                "warposs://settings".to_owned(),
                            ));
                        }
                        QuickAction::MinimizeWindow => {
                            push_system_action(OhosSystemAction::RootAction(
                                "root_view:minimize_window".to_owned(),
                            ));
                        }
                        QuickAction::ToggleFullscreen => {
                            push_system_action(OhosSystemAction::RootAction(
                                "root_view:toggle_fullscreen".to_owned(),
                            ));
                        }
                        QuickAction::CloseWindow => {
                            push_system_action(OhosSystemAction::RootAction(
                                "root_view:close_window".to_owned(),
                            ));
                        }
                        QuickAction::Quit => {
                            push_system_action(OhosSystemAction::Quit);
                        }
                    }
                    log::info!("OHOS accessibility quick action activated: {action:?}");
                } else if let Some(text) = message_text {
                    super::ohos::announce_accessibility(text);
                }
                with_state(|state| {
                    self.send_node_event(state, node_id, EventType::Clicked)
                })?;
                Ok(())
            }
            _ => Err(AccessibilityError::Unsupported),
        }
    }

    fn clear_focused_node(&self) -> A11yResult<()> {
        with_state(|state| {
            let Some(node_id) = state.accessibility_focus.take() else {
                return Ok(());
            };
            self.send_node_event(state, node_id, EventType::AccessibilityFocusCleared)
        })
    }

    fn cursor_position(&self, _element_id: i64, _request_id: i32) -> A11yResult<i32> {
        Err(AccessibilityError::Unsupported)
    }
}
