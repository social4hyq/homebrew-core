// OHOS application menu: the tab-bar menu button opens this themed popup.
// Top-level sections stay on the left; hovering or clicking one shows its
// items on the right in Herdr's own menu style.

import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { run, props, closeOverlay, theme, keys, window, shared, layouts } from "herdr";

function formatShortcut(keys, mac) {
  const labels = mac
    ? { control: "⌃", alt: "⌥", shift: "⇧", platform: "⌘", function: "Fn" }
    : { control: "Ctrl", alt: "Alt", shift: "⇧", platform: "Super", function: "Fn" };
  const modifier = new Map([
    ["ctrl", "control"], ["alt", "alt"], ["shift", "shift"], ["fn", "function"],
    ["cmd", "platform"], ["super", "platform"], ["win", "platform"],
    ["secondary", mac ? "platform" : "control"],
  ]);
  const keyLabels = new Map([...Object.entries(labels), ["escape", "Esc"], ["pageup", "Page Up"], ["pagedown", "Page Down"]]);
  const lowerAscii = text => text.replace(/[A-Z]/g, letter => letter.toLowerCase());

  return (keys ?? "").split(/\p{White_Space}+/u).filter(Boolean).map(stroke => {
    const parts = stroke.split("-");
    const held = new Set();
    let key;
    for (let i = 0; i < parts.length; i++) {
      const part = parts[i];
      const lower = lowerAscii(part);
      const mod = modifier.get(lower);
      if (mod) {
        held.add(mod);
      } else if (i === parts.length - 1) {
        if (/^[A-Z]$/.test(part)) held.add("shift");
        key = lower;
      } else if (parts[i + 1] === "" && stroke.endsWith("-")) {
        key = "-";
        break;
      } else if (parts[i + 1].length > 1 && parts[i + 1].startsWith(">")) {
        key = part;
        i++;
      } else {
        return stroke;
      }
    }
    if (key === undefined) {
      key = ["shift", "control", "alt", "platform", "function"].find(mod => held.has(mod));
      if (key === undefined) return stroke;
      held.delete(key);
    }
    const first = [...key][0] ?? "";
    const label = keyLabels.get(key) ?? first.toUpperCase() + key.slice(first.length);
    return [...Object.keys(labels).filter(mod => held.has(mod)).map(mod => labels[mod]), label].join(mac ? "" : " ");
  }).join(", ");
}

function shortcut(item) {
  const value = item.args && typeof item.args === "object" ? Object.values(item.args)[0] : undefined;
  const action = value === undefined ? item.cmd : `${item.cmd}:${value}`;
  const bound = keys().filter(b => b.action === action);
  // Prefer the global binding, then the primary terminal binding over insert-key aliases.
  const k = bound.find(b => b.section === "global")
    ?? bound.find(b => b.section === "terminal" && b.keys.startsWith("ctrl-shift-"))
    ?? bound.find(b => b.section === "terminal");
  return formatShortcut(k?.keys, window()?.platform === "macos");
}

const ICON = "mods/workspace-chrome/";
const item = (label, cmd, args, icon, extra = {}) => ({ label, cmd, args, icon: icon ? `${ICON}${icon}.svg` : null, ...extra });
const sep = { separator: true };

function layoutRows() {
  const active = shared("layout") ?? "main";
  return [
    { heading: "Layout" },
    ...layouts().map(name => ({
      label: name,
      cmd: "layout.switch",
      args: { name },
      icon: name === active ? `${ICON}check.svg` : null,
      checked: name === active,
    })),
    item("Next Layout", "layout.switch", null, "layers"),
  ];
}

function sections() {
  return [
    { id: "herdr", label: "Herdr", items: [
      item("What's New", "app.whats_new", null, "clock"),
      item("Check for Updates…", "app.settings", { section: "updates" }, "settings"),
      sep,
      item("Settings…", "app.settings", null, "settings"),
      item("App Permissions…", "app.open_permissions", null, "server"),
      sep,
      item("Hide Herdr", "app.hide", null, "minus"),
      sep,
      item("Quit Herdr", "app.quit", null, "x"),
    ]},
    { id: "file", label: "File", items: [
      item("New Tab", "tab.new", null, "plus"),
      item("New Space", "space.new", null, "folder-plus"),
      sep,
      item("Split Right", "pane.split", { direction: "right" }, "panel-right"),
      item("Split Down", "pane.split", { direction: "down" }, "panel-bottom"),
      sep,
      item("Rename Tab…", "tab.rename", null, "square-pen"),
      item("Rename Space…", "space.rename", null, "square-pen"),
      sep,
      item("Close Pane", "pane.close", null, "x"),
      item("Close Tab", "tab.close", null, "x"),
      item("Close Space", "space.close", null, "x"),
    ]},
    { id: "edit", label: "Edit", items: [
      item("Copy", "terminal.copy", null, "files"),
      item("Paste", "terminal.paste", null, "file-text"),
      sep,
      item("Find…", "terminal.search", null, "search"),
    ]},
    { id: "view", label: "View", items: [
      ...layoutRows(),
      sep,
      item("Toggle Sidebar", "layout.toggle", { id: "sidebar" }, "sidebar"),
      item("Zoom Pane", "pane.zoom", null, "square"),
      sep,
      item("Actual Size", "app.zoom_reset", null, "square"),
      item("Zoom In", "app.zoom_in", null, "plus"),
      item("Zoom Out", "app.zoom_out", null, "minus"),
      sep,
      item("Toggle Full Screen", "window.fullscreen", null, "monitor"),
      item("Command Palette…", "app.palette", null, "search"),
    ]},
    { id: "window", label: "Window", items: [
      item("Minimize", "window.minimize", null, "minus"),
      item(window()?.maximized ? "Restore" : "Maximize", "window.maximize", null, "monitor"),
      sep,
      item("Go to Tab…", "mod.open", { name: "picker" }, "layers"),
      item("Next Tab", "tab.next", null, "chevron-right"),
      item("Previous Tab", "tab.prev", null, "chevron-left"),
      item("Next Space", "space.next", null, "chevron-right"),
      item("Previous Space", "space.prev", null, "chevron-left"),
      item("Next Agent", "agent.next", null, "terminal"),
      item("Previous Agent", "agent.prev", null, "terminal"),
    ]},
    { id: "help", label: "Help", items: [
      item("Keyboard Shortcuts", "app.help", null, "terminal"),
      item("Welcome to Herdr", "app.welcome", null, "layers"),
      sep,
      item("Send Feedback…", "app.feedback", null, "square-pen"),
    ]},
  ];
}

function selectable(it) {
  return Boolean(it) && !it.separator && !it.heading;
}

function normalize(list, index) {
  if (!list.length) return 0;
  const i = Math.min(Math.max(0, index), list.length - 1);
  if (selectable(list[i])) return i;
  const first = list.findIndex(selectable);
  return first >= 0 ? first : 0;
}

function move(list, index, delta) {
  for (let n = 0; n < list.length; n++) {
    index = (index + delta + list.length) % list.length;
    if (selectable(list[index])) return index;
  }
  return index;
}

export default class AppMenu extends View {
  init(_props, cx) {
    this.rootAt = 0;
    this.subAt = 0;
    this.inSub = false;
    this.hoverTimer = null;
    this.handle = cx.focus_handle();
    this.handle.focus();
  }

  choose(it, cx) {
    if (!selectable(it)) return;
    closeOverlay(props().overlay);
    if (it.args) run(it.cmd, it.args);
    else run(it.cmd);
  }

  render(cx) {
    const t = theme();
    const listSections = sections();
    this.rootAt = Math.min(Math.max(0, this.rootAt), listSections.length - 1);
    const section = listSections[this.rootAt] ?? listSections[0];
    const list = section?.items ?? [];
    this.subAt = normalize(list, this.subAt);

    const rootRow = (s, i) => h_flex().id(`app-menu-${i}`).h(31).px(8).gap(6).rounded(7).flex_none().items_center().justify_between()
      .text_color(t.foreground)
      .when(i === this.rootAt, el => el.bg(t.selected))
      .hover(s => s.bg(t.hover))
      .on_hover((hovered, cx) => {
        if (!hovered || i === this.rootAt) return;
        this.hoverTimer?.cancel?.();
        this.hoverTimer = cx.timer.after(90, (cx) => {
          this.hoverTimer = null;
          this.rootAt = i;
          this.inSub = false;
          this.subAt = 0;
          cx.notify();
        });
      })
      .on_click((_e, cx) => {
        cx.stop_propagation();
        this.hoverTimer?.cancel?.();
        this.hoverTimer = null;
        this.rootAt = i;
        this.inSub = true;
        this.subAt = 0;
        cx.notify();
      })
      .child(div().flex_1().min_w(0).truncate().child(s.label))
      .child(svg(`${ICON}chevron-right.svg`).size(12).flex_none().text_color(i === this.rootAt ? t.foreground : t.dim));

    const subRow = (it, i) => {
      if (it.separator) return div().mx(7).my(4).h(1).bg(t.border);
      if (it.heading) return div().px(8).pt(8).pb(4).text_size(11).text_color(t.dim).child(it.heading);
      const hint = it.checked ? "In use" : shortcut(it);
      return h_flex().id(`app-menu-item-${i}`).h(31).px(8).gap(9).rounded(7).flex_none().items_center().justify_between()
        .text_color(t.foreground)
        .when(this.inSub && i === this.subAt, el => el.bg(t.selected))
        .hover(s => s.bg(t.hover))
        .on_hover((hovered, cx) => {
          if (!hovered) return;
          this.hoverTimer?.cancel?.();
          this.hoverTimer = null;
          if (!this.inSub || this.subAt !== i) {
            this.inSub = true;
            this.subAt = i;
            cx.notify();
          }
        })
        .on_click((_e, cx) => {
          cx.stop_propagation();
          this.subAt = i;
          this.choose(it, cx);
        })
        .child(it.icon ? svg(it.icon).size(14).flex_none().text_color(it.checked ? t.accent : t.muted) : div().size(14).flex_none())
        .child(div().flex_1().min_w(0).truncate().child(it.label))
        .when(Boolean(hint), el => el.child(div().text_size(11).text_color(t.dim).flex_none().child(hint)));
    };

    return h_flex().id("app-menu").track_focus(this.handle).w_full().min_h(0).p(5).gap(6).items_start().bg(t.popover).text_size(12.8)
      .on_key_down((e, cx) => {
        this.hoverTimer?.cancel?.();
        this.hoverTimer = null;
        if (e.key === "escape") {
          closeOverlay(props().overlay);
          return;
        }
        if (!this.inSub) {
          if (e.key === "down" || e.key === "up") {
            this.rootAt = (this.rootAt + (e.key === "down" ? 1 : listSections.length - 1)) % listSections.length;
            this.subAt = 0;
          } else if (e.key === "right" || e.key === "enter") {
            this.inSub = true;
            this.subAt = normalize(list, 0);
          } else {
            return;
          }
        } else if (e.key === "down" || e.key === "up") {
          this.subAt = move(list, this.subAt, e.key === "down" ? 1 : -1);
        } else if (e.key === "left") {
          this.inSub = false;
        } else if (e.key === "enter") {
          const it = list[this.subAt];
          if (it) {
            cx.stop_propagation();
            this.choose(it, cx);
            return;
          }
        } else {
          return;
        }
        cx.stop_propagation();
        cx.notify();
      })
      .child(v_flex().w(150).flex_none().children(listSections.map(rootRow)))
      .child(v_flex().flex_1().min_w(0).children(list.map(subRow)));
  }
}
