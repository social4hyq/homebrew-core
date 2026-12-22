// OHOS application menu: the tab-bar menu button toggles this themed popup.
// The menu tree comes from herdr.menu() (the same Rust model that feeds the
// native menu); this mod only renders it and handles interaction.
//
// It follows a desktop menu: a narrow panel lists the menu sections and a
// flyout panel opens to the right for the hovered/selected section. Each panel
// carries its own surface, border and shadow while the overlay frame is bare.

import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex, ScrollHandle } from "gpui-base";
import { run, props, closeOverlay, theme, keys, window, spaces, agents, panes, layout, menu } from "herdr";

const ICON = "mods/workspace-chrome/";
const HOVER_DELAY_MS = 120;
const TYPEAHEAD_MS = 500;
const ROW_HEIGHT = 28;
const ROOT_WIDTH = 148;
const SUB_WIDTH = 268;

function formatShortcut(bindings, mac) {
  const labels = mac
    ? { control: "⌃", alt: "⌥", shift: "⇧", platform: "⌘", function: "Fn" }
    : { control: "Ctrl", alt: "Alt", shift: "Shift", platform: "Super", function: "Fn" };
  const modifier = new Map([
    ["ctrl", "control"], ["alt", "alt"], ["shift", "shift"], ["fn", "function"],
    ["cmd", "platform"], ["super", "platform"], ["win", "platform"],
    ["secondary", mac ? "platform" : "control"],
  ]);
  const keyLabels = new Map([...Object.entries(labels), ["escape", "Esc"], ["pageup", "Page Up"], ["pagedown", "Page Down"]]);
  const lowerAscii = text => text.replace(/[A-Z]/g, letter => letter.toLowerCase());

  return (bindings ?? "").split(/\p{White_Space}+/u).filter(Boolean).map(stroke => {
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
    const mods = Object.keys(labels).filter(mod => held.has(mod)).map(mod => labels[mod]);
    return [...mods, label].join(mac ? "" : "+");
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

function flatten(items) {
  const rows = [];
  for (const item of items ?? []) {
    if (item?.submenu) {
      rows.push({ heading: item.submenu.label });
      rows.push(...flatten(item.submenu.items));
    } else {
      rows.push(item);
    }
  }
  return rows;
}

function layoutNode(node, id) {
  if (!node || typeof node !== "object") return null;
  if (node.id === id) return node;
  for (const child of node.children ?? []) {
    const hit = layoutNode(child, id);
    if (hit) return hit;
  }
  return null;
}

function resolveContext() {
  const spaceList = spaces() ?? [];
  const paneList = panes() ?? [];
  return {
    win: window() ?? {},
    spaceList,
    activeSpace: spaceList.find(space => space.active),
    agents: agents() ?? [],
    focusedPane: paneList.find(pane => pane.focused),
    sidebar: layoutNode(layout(), "sidebar"),
  };
}

function resolveItem(base, ctx) {
  if (!base || base.separator || base.heading || base.submenu) return base;
  const item = { ...base };
  if (item.cmd === "window.maximize" && ctx.win.maximized) item.label = "Restore";
  if (item.cmd === "window.fullscreen") item.checked = Boolean(ctx.win.fullscreen);
  if (item.cmd === "layout.toggle" && item.args?.id === "sidebar" && ctx.sidebar) {
    item.checked = ctx.sidebar.hidden !== true;
  }
  if (item.cmd === "pane.zoom") {
    item.disabled = !ctx.focusedPane;
    if (ctx.focusedPane) item.checked = Boolean(ctx.focusedPane.zoomed);
  }
  if (item.cmd === "pane.close") item.disabled = !ctx.focusedPane;
  if ((item.cmd === "space.next" || item.cmd === "space.prev") && ctx.spaceList.length < 2) item.disabled = true;
  if (item.cmd === "space.close" && !ctx.activeSpace) item.disabled = true;
  if ((item.cmd === "tab.next" || item.cmd === "tab.prev") && (ctx.activeSpace?.tabs?.length ?? 1) < 2) item.disabled = true;
  if (item.cmd === "tab.close" && (!ctx.activeSpace || (ctx.activeSpace.tabs?.length ?? 0) === 0)) item.disabled = true;
  if ((item.cmd === "agent.next" || item.cmd === "agent.prev") && ctx.agents.length < 2) item.disabled = true;
  return item;
}

function sections(ctx = resolveContext()) {
  const raw = menu();
  const list = Array.isArray(raw) ? raw : raw?.sections ?? [];
  return list.map(section => ({
    ...section,
    items: flatten(section.items).map(item => resolveItem(item, ctx)),
  }));
}

function disableReason(item) {
  switch (item.cmd) {
    case "pane.close":
    case "pane.zoom": return "no focused pane";
    case "tab.close": return "no tab to close";
    case "space.close": return "no space to close";
    case "tab.next":
    case "tab.prev": return "no other tab";
    case "space.next":
    case "space.prev": return "no other space";
    case "agent.next":
    case "agent.prev": return "no other agent";
    default: return "not available";
  }
}

function itemLabel(item, hint) {
  const parts = [item.label];
  if (item.checked) parts.push("checked");
  if (item.disabled) parts.push(`unavailable: ${disableReason(item)}`);
  if (hint) parts.push(hint);
  return parts.join(", ");
}

function selectable(item) {
  return Boolean(item) && !item.separator && !item.heading && !item.disabled;
}

function normalize(list, index) {
  if (!list.length) return 0;
  const i = Math.min(Math.max(0, index), list.length - 1);
  if (selectable(list[i])) return i;
  const first = list.findIndex(selectable);
  return first >= 0 ? first : i;
}

function firstSelectable(list) {
  const i = list.findIndex(selectable);
  return i >= 0 ? i : 0;
}

function lastSelectable(list) {
  for (let i = list.length - 1; i >= 0; i--) {
    if (selectable(list[i])) return i;
  }
  return 0;
}

function move(list, index, delta) {
  for (let n = 0; n < list.length; n++) {
    index = (index + delta + list.length) % list.length;
    if (selectable(list[index])) return index;
  }
  return index;
}

function matchIndex(items, current, prefix, cycle, matches) {
  const count = items.length;
  if (!count) return -1;
  const start = cycle ? 1 : 0;
  const end = cycle ? count + 1 : count;
  for (let n = start; n < end; n++) {
    const i = (current + n) % count;
    if (matches(items[i])) return i;
  }
  return -1;
}

export default class AppMenu extends View {
  init(_props, cx) {
    this.rootAt = 0;
    this.subAt = 0;
    this.openSub = false;
    this.hoverTimer = null;
    this.hoverAt = null;
    this.keyboard = false;
    this.typeBuffer = "";
    this.typeAt = 0;
    this.rootScroll = ScrollHandle.new();
    this.subScroll = ScrollHandle.new();
    this.handle = cx.focus_handle();
    this.handle.focus();
  }

  close() {
    closeOverlay(props().overlay);
  }

  cancelHover() {
    this.hoverTimer?.cancel?.();
    this.hoverTimer = null;
    this.hoverAt = null;
  }

  hoverRoot(index, cx) {
    this.cancelHover();
    this.hoverAt = index;
    this.hoverTimer = cx.timer.after(HOVER_DELAY_MS, cx => {
      this.hoverTimer = null;
      this.hoverAt = null;
      if (this.keyboard) return;
      const listSections = sections();
      const i = Math.min(Math.max(0, index), Math.max(0, listSections.length - 1));
      const changed = i !== this.rootAt;
      this.rootAt = i;
      if (changed) this.subAt = 0;
      if (!this.openSub || changed) {
        const list = listSections[i]?.items ?? [];
        this.openSub = true;
        this.subAt = normalize(list, this.subAt);
        this.subScroll?.scroll_to_item?.(this.subAt);
      }
      cx.notify();
    });
  }

  choose(item, cx) {
    if (!selectable(item)) return;
    this.cancelHover();
    this.keyboard = false;
    this.close();
    if (item.args) run(item.cmd, item.args);
    else run(item.cmd);
  }

  typeahead(text, ctx) {
    const now = Date.now();
    const lower = text.toLowerCase();
    const fresh = now - this.typeAt > TYPEAHEAD_MS || !this.typeBuffer;
    const repeat = !fresh && this.typeBuffer === lower;
    let prefix = fresh || repeat ? lower : this.typeBuffer + lower;
    this.typeAt = now;
    this.typeBuffer = prefix;
    const listSections = sections(ctx);
    this.rootAt = Math.min(Math.max(0, this.rootAt), Math.max(0, listSections.length - 1));
    const items = this.openSub ? (listSections[this.rootAt]?.items ?? []) : listSections;
    const current = this.openSub ? this.subAt : this.rootAt;
    const matches = prefixText => item => {
      const label = (item.label ?? "").toLowerCase();
      return (!this.openSub || selectable(item)) && label.startsWith(prefixText);
    };
    let i = matchIndex(items, current, prefix, repeat, matches(prefix));
    if (i < 0 && prefix !== lower) {
      prefix = lower;
      this.typeBuffer = lower;
      i = matchIndex(items, current, lower, false, matches(lower));
    }
    if (i < 0) return;
    if (this.openSub) {
      this.subAt = i;
      this.subScroll?.scroll_to_item?.(i);
    } else {
      this.rootAt = i;
      this.subAt = 0;
      this.rootScroll?.scroll_to_item?.(i);
    }
  }

  handleKey(e, cx) {
    const key = e.key;
    const ctx = resolveContext();
    const listSections = sections(ctx);
    this.rootAt = Math.min(Math.max(0, this.rootAt), Math.max(0, listSections.length - 1));
    const list = listSections[this.rootAt]?.items ?? [];
    if (key === "escape") {
      this.cancelHover();
      cx.stop_propagation();
      this.close();
      return;
    }
    this.cancelHover();
    this.keyboard = true;
    const rootCount = Math.max(1, listSections.length);
    if (!this.openSub) {
      if (key === "down" || key === "up") {
        this.rootAt = (this.rootAt + (key === "down" ? 1 : -1) + rootCount) % rootCount;
        this.subAt = 0;
        this.rootScroll?.scroll_to_item?.(this.rootAt);
      } else if (key === "home" || key === "end") {
        this.rootAt = key === "home" ? 0 : Math.max(0, listSections.length - 1);
        this.subAt = 0;
        this.rootScroll?.scroll_to_item?.(this.rootAt);
      } else if (key === "tab") {
        const delta = e.modifiers?.shift ? -1 : 1;
        this.rootAt = (this.rootAt + delta + rootCount) % rootCount;
        this.subAt = 0;
        this.rootScroll?.scroll_to_item?.(this.rootAt);
      } else if (key === "right" || key === "enter" || key === " " || key === "space") {
        this.openSub = true;
        this.subAt = normalize(list, this.subAt);
        this.subScroll?.scroll_to_item?.(this.subAt);
      } else if (key === "left") {
        cx.stop_propagation();
        return;
      } else if (typeof key === "string" && key.length === 1 && key !== " " && !(e.modifiers?.control || e.modifiers?.alt || e.modifiers?.platform)) {
        this.typeahead(key, ctx);
      } else {
        return;
      }
    } else if (key === "down" || key === "up") {
      this.subAt = move(list, this.subAt, key === "down" ? 1 : -1);
      this.subScroll?.scroll_to_item?.(this.subAt);
    } else if (key === "home" || key === "end") {
      this.subAt = key === "home" ? firstSelectable(list) : lastSelectable(list);
      this.subScroll?.scroll_to_item?.(this.subAt);
    } else if (key === "tab") {
      this.subAt = move(list, this.subAt, e.modifiers?.shift ? -1 : 1);
      this.subScroll?.scroll_to_item?.(this.subAt);
    } else if (key === "enter" || key === " " || key === "space") {
      const item = list[this.subAt];
      if (item && selectable(item)) {
        cx.stop_propagation();
        this.choose(item, cx);
        return;
      }
      cx.stop_propagation();
      return;
    } else if (key === "left") {
      this.openSub = false;
      this.rootScroll?.scroll_to_item?.(this.rootAt);
    } else if (key === "right") {
      cx.stop_propagation();
      return;
    } else if (typeof key === "string" && key.length === 1 && key !== " " && !(e.modifiers?.control || e.modifiers?.alt || e.modifiers?.platform)) {
      this.typeahead(key, ctx);
    } else {
      return;
    }
    cx.stop_propagation();
    cx.notify();
  }

  render(cx) {
    const t = theme();
    const ctx = resolveContext();
    const listSections = sections(ctx);
    this.rootAt = Math.min(Math.max(0, this.rootAt), Math.max(0, listSections.length - 1));
    const section = listSections[this.rootAt] ?? { label: "", items: [] };
    const list = section.items ?? [];
    this.subAt = normalize(list, this.subAt);
    const stop = (_e, cx) => cx.stop_propagation();

    const rootRow = (s, i) => {
      const active = i === this.rootAt;
      return h_flex().id(`app-menu-${i}`).role("menu_item").h(ROW_HEIGHT).mx(4).px(8).gap(6).rounded(5).flex_none().items_center().justify_between()
        .text_color(t.foreground)
        .when(active, el => el.bg(t.selected))
        .when(!active, el => el.hover(s => s.bg(t.hover)))
        .on_hover((hovered, cx) => {
          if (!hovered) {
            if (this.hoverAt === i) this.cancelHover();
            return;
          }
          if (this.keyboard || (i === this.rootAt && this.openSub)) return;
          this.hoverRoot(i, cx);
        })
        .on_click((_e, cx) => {
          cx.stop_propagation();
          this.cancelHover();
          this.keyboard = false;
          const changed = i !== this.rootAt;
          this.rootAt = i;
          if (changed) this.subAt = 0;
          this.openSub = true;
          this.subAt = normalize(listSections[i]?.items ?? [], this.subAt);
          this.subScroll?.scroll_to_item?.(this.subAt);
          cx.notify();
        })
        .aria_selected(active)
        .when(active, el => el.aria_active_descendant())
        .accessibility_label(`${s.label} menu${active ? ", selected" : ""}`)
        .child(div().flex_1().min_w(0).truncate().child(s.label))
        .child(svg(`${ICON}chevron-right.svg`).size(12).flex_none().text_color(active ? t.foreground : t.dim));
    };

    const subRow = (item, i) => {
      if (item.separator) return div().role("label").my(4).w_full().h(1).bg(t.border);
      if (item.heading) return div().role("label").mx(4).px(8).pt(6).pb(2).text_size(11).text_color(t.dim).accessibility_label(item.heading).child(item.heading);
      const hint = shortcut(item);
      const selected = this.openSub && i === this.subAt && !item.disabled;
      const why = item.disabled ? disableReason(item) : "";
      const gutter = item.checked ? svg(`${ICON}check.svg`).size(13).flex_none().text_color(t.accent) : div().size(14).flex_none();
      const row = h_flex().id(`app-menu-item-${i}`).role("menu_item").h(ROW_HEIGHT).mx(4).px(8).gap(8).rounded(5).flex_none().items_center()
        .text_color(item.disabled ? t.dim : t.foreground)
        .when(selected, el => el.bg(t.selected))
        .when(!selected && !item.disabled, el => el.hover(s => s.bg(t.hover)))
        .when(item.disabled, el => el.disabled(true).tooltip(why))
        .on_hover((hovered, cx) => {
          if (!hovered || item.disabled || this.keyboard) return;
          this.cancelHover();
          if (!this.openSub || this.subAt !== i) {
            this.openSub = true;
            this.subAt = i;
            cx.notify();
          }
        })
        .on_click((_e, cx) => {
          cx.stop_propagation();
          if (item.disabled) return;
          this.keyboard = false;
          this.subAt = i;
          this.choose(item, cx);
        })
        .aria_selected(selected)
        .when(selected, el => el.aria_active_descendant())
        .accessibility_label(itemLabel(item, hint))
        .child(gutter)
        .child(div().flex_1().min_w(0).truncate().child(item.label));
      return hint ? row.child(div().text_size(11).text_color(t.dim).flex_none().child(hint)) : row;
    };

    const panel = (id, width, rows, scroll) => div().w(width).flex_none().flex().flex_col().min_h(0).max_h_full()
      .bg(t.popover).border_1().border_color(t.border).rounded(8).shadow_md().overflow_hidden()
      .on_mouse_down("left", stop)
      .child(v_flex().id(id).role("menu").w_full().min_h(0).max_h_full().py(4)
        .overflow_y_scrollbar().mode("hover").track_scroll(scroll)
        .children(rows));

    const rootPanel = panel("app-menu-root-list", ROOT_WIDTH, listSections.map(rootRow), this.rootScroll);
    const subPanel = this.openSub ? panel("app-menu-sub-list", SUB_WIDTH, list.map(subRow), this.subScroll).mt(4 + this.rootAt * ROW_HEIGHT) : null;

    return h_flex().id("app-menu").role("menu").accessibility_label("Application menu")
      .track_focus(this.handle).w_full().min_h(0).max_h_full().p(4).gap(2).items_start().text_size(13)
      .on_mouse_down("left", (_e, cx) => {
        cx.stop_propagation();
        this.close();
      })
      .on_key_down((e, cx) => this.handleKey(e, cx))
      .child(rootPanel)
      .when(Boolean(subPanel), el => el.child(subPanel));
  }
}
