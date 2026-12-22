// OHOS application menu: the tab-bar menu button toggles this themed popup.
// The menu tree comes from herdr.menu() (the same Rust model that feeds the
// native menu); this mod only renders it and handles interaction.
//
// Wide windows keep two columns: sections on the left, items on the right.
// Narrow windows collapse to a single-column drill-down with a back row.

import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex, ScrollHandle } from "gpui-base";
import { run, props, closeOverlay, theme, keys, window, spaces, agents, panes, layout, settings, menu } from "herdr";

const ICON = "mods/workspace-chrome/";
const COMPACT_WIDTH = 380;
const HOVER_DELAY_MS = 120;
const TYPEAHEAD_MS = 500;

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
    this.inSub = false;
    this.hoverTimer = null;
    this.hoverAt = null;
    this.keyboard = false;
    this.compact = false;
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
      if (this.keyboard || index === this.rootAt) return;
      this.rootAt = index;
      this.inSub = false;
      this.subAt = 0;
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
    if (!this.inSub) {
      const matches = s => (s.label ?? "").toLowerCase().startsWith(prefix);
      let i = matchIndex(listSections, this.rootAt, prefix, repeat, matches);
      if (i < 0 && prefix !== lower) {
        prefix = lower;
        this.typeBuffer = lower;
        i = matchIndex(listSections, this.rootAt, lower, false, s => (s.label ?? "").toLowerCase().startsWith(lower));
      }
      if (i >= 0) {
        this.rootAt = i;
        this.subAt = 0;
        this.rootScroll?.scroll_to_item?.(i);
      }
      return;
    }
    const list = listSections[this.rootAt]?.items ?? [];
    const matches = item => selectable(item) && (item.label ?? "").toLowerCase().startsWith(prefix);
    let i = matchIndex(list, this.subAt, prefix, repeat, matches);
    if (i < 0 && prefix !== lower) {
      prefix = lower;
      this.typeBuffer = lower;
      i = matchIndex(list, this.subAt, lower, false, item => selectable(item) && (item.label ?? "").toLowerCase().startsWith(lower));
    }
    if (i >= 0) {
      this.subAt = i;
      this.subScroll?.scroll_to_item?.(i);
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
      if (this.compact && this.inSub) {
        this.inSub = false;
        cx.stop_propagation();
        cx.notify();
      } else {
        cx.stop_propagation();
        this.close();
      }
      return;
    }
    this.cancelHover();
    this.keyboard = true;
    const rootCount = Math.max(1, listSections.length);
    if (key === "down" || key === "up") {
      const delta = key === "down" ? 1 : -1;
      if (!this.inSub) {
        this.rootAt = (this.rootAt + delta + rootCount) % rootCount;
        this.subAt = 0;
        this.rootScroll?.scroll_to_item?.(this.rootAt);
      } else {
        this.subAt = move(list, this.subAt, delta);
        this.subScroll?.scroll_to_item?.(this.subAt);
      }
    } else if (key === "home" || key === "end") {
      if (!this.inSub) {
        this.rootAt = key === "home" ? 0 : Math.max(0, listSections.length - 1);
        this.subAt = 0;
        this.rootScroll?.scroll_to_item?.(this.rootAt);
      } else {
        this.subAt = key === "home" ? firstSelectable(list) : lastSelectable(list);
        this.subScroll?.scroll_to_item?.(this.subAt);
      }
    } else if (key === "tab") {
      const delta = e.modifiers?.shift ? -1 : 1;
      if (!this.inSub) {
        this.rootAt = (this.rootAt + delta + rootCount) % rootCount;
        this.subAt = 0;
        this.rootScroll?.scroll_to_item?.(this.rootAt);
      } else {
        this.subAt = move(list, this.subAt, delta);
        this.subScroll?.scroll_to_item?.(this.subAt);
      }
    } else if (key === "right" || key === "enter" || key === " " || key === "space") {
      if (!this.inSub) {
        this.inSub = true;
        this.subAt = normalize(list, 0);
        this.subScroll?.scroll_to_item?.(this.subAt);
      } else if (key === "enter" || key === " " || key === "space") {
        const item = list[this.subAt];
        if (item && selectable(item)) {
          cx.stop_propagation();
          this.choose(item, cx);
          return;
        }
      } else {
        return;
      }
    } else if (key === "left") {
      if (!this.inSub) {
        cx.stop_propagation();
        return;
      }
      this.inSub = false;
      this.rootScroll?.scroll_to_item?.(this.rootAt);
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
    const compact = this.compact;
    const rowHeight = compact ? 40 : 31;

    const rootRow = (s, i) => {
      const active = i === this.rootAt;
      return h_flex().id(`app-menu-${i}`).role("menu_item").h(rowHeight).px(8).gap(6).rounded(7).flex_none().items_center().justify_between()
        .text_color(t.foreground)
        .when(active, el => el.bg(t.selected))
        .when(!active, el => el.hover(s => s.bg(t.hover)))
        .on_hover((hovered, cx) => {
          if (!hovered) {
            if (this.hoverAt === i) this.cancelHover();
            return;
          }
          if (this.keyboard || i === this.rootAt) return;
          this.hoverRoot(i, cx);
        })
        .on_click((_e, cx) => {
          cx.stop_propagation();
          this.cancelHover();
          this.keyboard = false;
          this.rootAt = i;
          this.inSub = true;
          this.subAt = normalize(listSections[i]?.items ?? [], 0);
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
      if (item.separator) return div().role("label").mx(7).my(4).h(1).bg(t.border);
      if (item.heading) return div().role("label").px(8).pt(8).pb(4).text_size(11).text_color(t.dim).accessibility_label(item.heading).child(item.heading);
      const hint = shortcut(item);
      const iconName = item.checked ? "check" : item.icon;
      const selected = this.inSub && i === this.subAt && !item.disabled;
      const why = item.disabled ? disableReason(item) : "";
      const row = h_flex().id(`app-menu-item-${i}`).role("menu_item").h(rowHeight).px(8).gap(9).rounded(7).flex_none().items_center().justify_between()
        .text_color(item.disabled ? t.dim : t.foreground)
        .when(selected, el => el.bg(t.selected))
        .when(!selected && !item.disabled, el => el.hover(s => s.bg(t.hover)))
        .when(item.disabled, el => el.disabled(true).tooltip(why))
        .on_hover((hovered, cx) => {
          if (!hovered || item.disabled || this.keyboard) return;
          this.cancelHover();
          if (!this.inSub || this.subAt !== i) {
            this.inSub = true;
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
        .child(iconName ? svg(`${ICON}${iconName}.svg`).size(14).flex_none().text_color(item.checked ? t.accent : t.muted) : div().size(14).flex_none())
        .child(div().flex_1().min_w(0).truncate().child(item.label));
      return hint ? row.child(div().text_size(11).text_color(t.dim).flex_none().child(hint)) : row;
    };

    const backRow = h_flex().id("app-menu-back").role("button").h(rowHeight).px(8).gap(6).rounded(7).flex_none().items_center()
      .hover(s => s.bg(t.hover))
      .on_click((_e, cx) => {
        cx.stop_propagation();
        this.cancelHover();
        this.keyboard = false;
        this.inSub = false;
        cx.notify();
      })
      .accessibility_label(`Back to ${section.label} menu`)
      .child(svg(`${ICON}chevron-left.svg`).size(12).flex_none().text_color(t.dim))
      .child(div().flex_1().min_w(0).truncate().text_color(t.foreground).child(section.label));

    const rootList = v_flex().id("app-menu-root-list").role("menu").flex_none().min_h(0).max_h_full()
      .when(compact, el => el.w_full()).when(!compact, el => el.w(150))
      .overflow_y_scrollbar().mode("hover").track_scroll(this.rootScroll)
      .children(listSections.map(rootRow));
    const subList = v_flex().id("app-menu-sub-list").role("menu").flex_1().min_w(0).min_h(0).max_h_full()
      .overflow_y_scrollbar().mode("hover").track_scroll(this.subScroll)
      .children(list.map(subRow));

    const body = compact
      ? (this.inSub
          ? v_flex().w_full().min_h(0).gap(4).child(backRow).child(subList)
          : v_flex().w_full().min_h(0).child(rootList))
      : h_flex().w_full().min_h(0).gap(6).items_start().child(rootList).child(subList);

    return h_flex().id("app-menu").role("menu").accessibility_label("Application menu")
      .track_focus(this.handle).w_full().min_h(0).max_h_full().p(5).gap(6).items_start().bg(t.popover).text_size(12.8)
      .on_size_change((size, cx) => {
        const width = typeof size === "object" ? size?.width : size;
        const zoom = settings()?.zoom ?? 1;
        const logical = typeof width === "number" && width > 0 ? width / (zoom || 1) : 0;
        const next = logical > 0 && logical < COMPACT_WIDTH;
        if (next !== this.compact) {
          this.compact = next;
          this.inSub = false;
          cx.notify();
        }
      })
      .on_key_down((e, cx) => this.handleKey(e, cx))
      .child(body);
  }
}
