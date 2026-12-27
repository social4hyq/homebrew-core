#!/usr/bin/env python3
"""Regenerate README's upstream migration and tap PR statistics SVG charts.

Inputs:
- README.md's official-core migration table (rows marked with checkmark and
  packages/#formula/<name> links plus their primary MR links).
- GitCode PR metadata for those primary MRs (migration timeline dates).
- GitHub closed/merged PRs of social4hyq/homebrew-core plus git file history
  on origin/main for per-formula first PR and update PR counts.

Requires Python 3 stdlib and git. Token resolution for GitHub API:
GITHUB_TOKEN / GH_TOKEN env var, then `gh auth token` locally.
"""
import concurrent.futures
import html
import json
import os
import pathlib
import re
import subprocess
import time
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
README_PATH = ROOT / "README.md"
IMAGES_DIR = ROOT / "docs/images"
GITHUB_REPO = "social4hyq/homebrew-core"
GITEE_PR_URL = "https://gitcode.com/api/v5/repos/Harmonybrew/homebrew-core/pulls"

FONT_STACK = "-apple-system, BlinkMacSystemFont, 'Segoe UI', 'Noto Sans CJK SC', 'Microsoft YaHei', sans-serif"
MONO_STACK = "ui-monospace, 'SFMono-Regular', Consolas, monospace"

LIGHT = {
    "bg": "#ffffff", "border": "#d8dee4", "title": "#1f2937", "sub": "#576574",
    "blue_box": "#eaf2ff", "blue_text": "#2463bd", "green_box": "#e8f6ee",
    "green_text": "#147650", "green_line": "#b4d8c6", "card_bg": "#f6f8fa",
    "pill_bg": "#ffffff", "accent": "#147650", "accent_soft": "#e8f6ee",
    "track": "#eef2f6", "bar": "#2f9e68",
}

DARK = {
    "bg": "#0d1117", "border": "#30363d", "title": "#e6edf3", "sub": "#9da9b6",
    "blue_box": "#152b46", "blue_text": "#79b8ff", "green_box": "#16352d",
    "green_text": "#7ee2b8", "green_line": "#285c4a", "card_bg": "#161b22",
    "pill_bg": "#0d1117", "accent": "#7ee2b8", "accent_soft": "#16352d",
    "track": "#21262d", "bar": "#3fb97f",
}


def github_token():
    tok = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    if tok:
        return tok.strip()
    return subprocess.check_output(["gh", "auth", "token"], text=True).strip()


def http_json(url, headers=None, timeout=30):
    last_err = None
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers=headers or {"User-Agent": "upstream-charts-script"})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.load(resp), dict(resp.headers.items())
        except Exception as exc:
            last_err = exc
            time.sleep(1.5 * (attempt + 1))
    raise last_err


def parse_migration_rows(text):
    sec = text.split("## 官方 core 迁移")[1].split("## 迁移说明")[0]
    rows = []
    for line in sec.splitlines():
        if not line.startswith("| ") or line.startswith("|---") or line.startswith("| Formula"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) < 4 or "✅" not in cells[2]:
            continue
        name_m = re.search(r"`([^`]+)`", cells[0])
        mr_m = re.search(r"!(\d+)\]\(https://gitcode.com/Harmonybrew/homebrew-core/merge_requests/\d+\)", cells[3])
        if name_m and mr_m:
            rows.append((name_m.group(1), int(mr_m.group(1))))
    return rows


def fetch_primary_mr_dates(mr_numbers):
    def one(num):
        data, _ = http_json(f"{GITEE_PR_URL}/{num}")
        merged_at = data.get("merged_at") or ""
        if not merged_at:
            raise SystemExit(f"MR !{num} has no merged_at")
        return num, merged_at[:10]

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        return dict(ex.map(one, mr_numbers))


def fetch_github_merged_prs(token):
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "User-Agent": "upstream-charts-script",
    }

    def page(num):
        url = f"https://api.github.com/repos/{GITHUB_REPO}/pulls?state=closed&per_page=100&page={num}"
        return num, *http_json(url, headers=headers)

    _, first, hdrs = page(1)
    link = hdrs.get("Link") or hdrs.get("link") or ""
    m = re.search(r'page=(\d+)>; rel="last"', link)
    last_page = int(m.group(1)) if m else 1
    pages = {1: first}
    rest = list(range(2, last_page + 1))
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        for num, data, _ in ex.map(page, rest):
            pages[num] = data
    return [pr for p in range(1, last_page + 1) for pr in pages[p] if pr.get("merged_at")]


def compute_tap_pr_stats(migrated_names):
    prs = fetch_github_merged_prs(github_token())
    pr_by_num = {p["number"]: p for p in prs}
    sha_to_pr = {p["merge_commit_sha"]: p["number"] for p in prs if p.get("merge_commit_sha")}

    raw = subprocess.check_output(
        ["git", "log", "origin/main", "--first-parent", "-m", "-M", "--format=@@%H", "--name-status", "--", "Formula/"],
        cwd=ROOT, text=True,
    )
    path_prs = {}
    parent_of = {}
    cur_sha = None
    for line in raw.splitlines():
        if line.startswith("@@"):
            cur_sha = line[2:].strip()
            continue
        if not line.strip():
            continue
        parts = line.split("\t")
        status = parts[0]
        if status.startswith("R") and len(parts) >= 3:
            parent_of[parts[2]] = parts[1]
        path = parts[-1]
        if not path.endswith(".rb") or not path.startswith("Formula/"):
            continue
        pr_num = sha_to_pr.get(cur_sha)
        if pr_num:
            path_prs.setdefault(path, set()).add(pr_num)

    def chain_prs(path):
        seen, acc, stack = set(), set(), [path]
        while stack:
            cur = stack.pop()
            if cur in seen:
                continue
            seen.add(cur)
            acc |= path_prs.get(cur, set())
            if cur in parent_of:
                stack.append(parent_of[cur])
        return acc

    tracked = subprocess.check_output(
        ["git", "ls-files", "Formula"], cwd=ROOT, text=True
    ).splitlines()
    cur_map = {p.split("/")[-1][:-3]: p for p in tracked if p.endswith(".rb")}

    out_current, out_migrated = [], []
    for name, path in sorted(cur_map.items()):
        nums = chain_prs(path)
        plist = sorted((pr_by_num[n] for n in nums), key=lambda x: (x["merged_at"], x["number"]))
        if not plist:
            continue
        item = {
            "name": name,
            "first_date": plist[0]["merged_at"][:10],
            "first_pr": plist[0]["number"],
            "updates": len(plist) - 1,
        }
        out_current.append(item)

    for name in sorted(migrated_names):
        if name in cur_map:
            continue
        acc = set()
        for p in path_prs:
            if p.endswith(f"/{name}.rb") and p.split("/")[-1][:-3] == name:
                acc |= chain_prs(p)
        plist = sorted((pr_by_num[n] for n in acc), key=lambda x: (x["merged_at"], x["number"]))
        if plist:
            out_migrated.append({
                "name": name,
                "first_date": plist[0]["merged_at"][:10],
                "first_pr": plist[0]["number"],
                "updates": len(plist) - 1,
            })
        else:
            out_migrated.append({"name": name, "first_date": "—", "first_pr": None, "updates": None})

    out_current.sort(key=lambda x: (x["first_date"], x["first_pr"]))
    out_migrated.sort(key=lambda x: (x["first_date"] == "—", x["first_date"], x["first_pr"] or 0))
    return out_current, out_migrated


def esc(s):
    return html.escape(str(s), quote=True)


def month_label(ym):
    y, m = ym.split("-")
    return f"{y} 年 {int(m)} 月"


def render_roadmap_svg(palette, items):
    by_month = {}
    for name, date in items:
        by_month.setdefault(date[:7], []).append(name)
    months = sorted(by_month.keys())

    cards = []
    y = 264
    for ym in months:
        names = by_month[ym]
        lines = []
        cur, cur_w = [], 0
        for n in names:
            w = max(46, int(len(n) * 9.2) + 26)
            add_w = w if not cur else w + 10
            if cur and cur_w + add_w > 780:
                lines.append(cur)
                cur, cur_w = [(n, w)], w
            else:
                cur.append((n, w))
                cur_w += add_w
        if cur:
            lines.append(cur)
        h = 78 + (len(lines) - 1) * 36
        cards.append({"ym": ym, "y": y, "h": h, "lines": lines})
        y += h + 12

    reentry_notes = []
    if any(n == "lunasvg" for n, _ in items):
        reentry_notes.append("注：时间线按迁移表首个 MR 的合入日期归月；lunasvg 曾于 5 月进入官方 core，后经清理于 12 月重新合入。")
    else:
        reentry_notes.append("注：时间线按下方迁移表各条目首个 MR 的合入日期归月。")
    foot_lines = reentry_notes + ["数据由 .github/scripts/update-upstream-charts.py 根据下方表格与官方 MR 记录生成，详细链接见下表。"]
    foot_y = y + 22
    height = foot_y + len(foot_lines) * 22 + 16

    p = palette
    count = len(items)
    span = f"{months[0][:4]} 年 {int(months[0][5:])} 月至 {months[-1][:4]} 年 {int(months[-1][5:])} 月"
    first_cy = cards[0]["y"] + 28
    last_cy = cards[-1]["y"] + 28

    out = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="960" height="{height}" viewBox="0 0 960 {height}" role="img" aria-labelledby="title desc">',
        f'<title id="title">从本 tap 到 Harmonybrew 官方 core</title>',
        f'<desc id="desc">适配、构建和验证后合入官方 core。按月份展示 {esc(span)} 的 {count} 个已合入 Formula，具体包与合入记录见下方表格。</desc>',
        f'<g font-family="{FONT_STACK}">',
        f'<rect x="1" y="1" width="958" height="{height - 2}" rx="22" fill="{p["bg"]}" stroke="{p["border"]}"/>',
        '<text x="36" y="47" font-size="23" fill="%s" font-weight="700">工具合入官方仓库历程</text>' % p["title"],
        f'<text x="36" y="76" font-size="15" fill="{p["sub"]}" font-weight="400">先在 social4hyq/core 适配验证，再合入 Harmonybrew 官方 core（共 {count} 个）</text>',
        f'<rect x="36" y="104" width="350" height="96" rx="16" fill="{p["blue_box"]}"/>',
        f'<rect x="574" y="104" width="350" height="96" rx="16" fill="{p["green_box"]}"/>',
        f'<text x="58" y="141" font-size="21" fill="{p["blue_text"]}" font-weight="700">social4hyq/core</text>',
        f'<text x="58" y="174" font-size="17" fill="{p["sub"]}" font-weight="400">适配 · 构建 · 验证</text>',
        f'<text x="596" y="141" font-size="21" fill="{p["green_text"]}" font-weight="700">Harmonybrew 官方 core</text>',
        f'<text x="596" y="174" font-size="17" fill="{p["sub"]}" font-weight="400">官方分发 · brew install</text>',
        f'<path d="M410 152 H548 M538 142 L548 152 L538 162" fill="none" stroke="{p["green_text"]}" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>',
        f'<text x="36" y="241" font-size="18" fill="{p["title"]}" font-weight="700">合入历程</text>',
        f'<text x="924" y="241" text-anchor="end" font-size="16" fill="{p["sub"]}" font-weight="400">2026</text>',
        f'<path d="M63 {first_cy} V{last_cy}" stroke="{p["green_line"]}" stroke-width="3"/>',
    ]
    for card in cards:
        mm = card["ym"][5:]
        cy = card["y"] + 28
        y0, h = card["y"], card["h"]
        out.append(f'<rect x="104" y="{y0}" width="820" height="{h}" rx="12" fill="{p["card_bg"]}" stroke="{p["border"]}"/>')
        out.append(f'<text x="124" y="{y0 + 26}" font-size="14" fill="{p["sub"]}" font-weight="600">{esc(month_label(card["ym"]))}（{len(by_month[card["ym"]])} 个）</text>')
        py = y0 + 37
        for line in card["lines"]:
            px = 124
            for name, w in line:
                out.append(f'<rect x="{px}" y="{py}" width="{w}" height="28" rx="7" fill="{p["pill_bg"]}" stroke="{p["border"]}"/>')
                out.append(f'<text x="{px + 12}" y="{py + 19}" font-family="{MONO_STACK}" font-size="15" fill="{p["title"]}">{esc(name)}</text>')
                px += w + 10
            py += 36
    for card in cards:
        cy = card["y"] + 28
        out.append(f'<circle cx="63" cy="{cy}" r="19" fill="{p["green_box"]}" stroke="{p["green_line"]}"/>')
        out.append(f'<text x="63" y="{cy + 6}" text-anchor="middle" font-size="15" fill="{p["green_text"]}" font-weight="700">{esc(card["ym"][5:])}</text>')
    for i, line in enumerate(foot_lines):
        out.append(f'<text x="36" y="{foot_y + i * 22}" font-size="13" fill="{p["sub"]}">{esc(line)}</text>')
    out.append("</g></svg>\n")
    return "".join(out)


def pair_columns(items):
    half = (len(items) + 1) // 2
    return items[:half], items[half:]


def render_tap_stats_svg(palette, cur_items, mig_items):
    p = palette
    W = 1120
    col_xs = [32, 564]
    row_h = 34
    max_upd = max([it["updates"] for it in cur_items + mig_items if it["updates"] is not None] + [1])

    sections = [
        ("当前 tap 在维护的公式", f"{len(cur_items)} 个", cur_items),
        ("已迁入官方 core 并移出本 tap 的迁移包", f"{len(mig_items)} 个", mig_items),
    ]
    # precompute positions
    blocks = []
    y = 232
    for title, count_s, items in sections:
        col_a, col_b = pair_columns(items)
        rows_n = max(len(col_a), len(col_b))
        h = 54 + rows_n * row_h + 14
        blocks.append({"title": title, "count": count_s, "cols": [col_a, col_b], "y": y, "h": h})
        y += h + 24

    foot_lines = [
        "口径：按公式文件在主干上的改动关联合入 PR（含改名追溯），剔除 CI 直接 push 的 bottle 提交。",
        "首次 PR = 该公式首个经 PR 合入的变更（早期未经 PR 直接入库的包，取首次经 PR 修改的记录）；右侧为首次 PR 之后的更新 PR 次数。",
        "标「—」的 4 个早期包（lazygit、cryptography、hermes-agent、yazi）在 2026-06-21 本仓 GitHub 快照之前已直接贡献至官方 core，本仓主干无已合入 PR。",
        "本图由 .github/scripts/update-upstream-charts.py 根据 GitHub 合入 PR 自动生成。",
    ]
    foot_y = y + 2
    H = foot_y + len(foot_lines) * 22 + 18

    total_n = len(cur_items) + len(mig_items)
    out = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" role="img" aria-labelledby="title desc">',
        '<title id="title">自有 tap 各 Formula 的首次 PR 与更新次数</title>',
        f'<desc id="desc">social4hyq/homebrew-core 中共 {total_n} 个公式包（当前 tap {len(cur_items)} 个、已迁出迁移包 {len(mig_items)} 个）的首次合入 PR 日期与后续更新 PR 次数。</desc>',
        f'<g font-family="{FONT_STACK}">',
        f'<rect x="1" y="1" width="{W - 2}" height="{H - 2}" rx="22" fill="{p["bg"]}" stroke="{p["border"]}"/>',
        f'<text x="32" y="48" font-size="24" fill="{p["title"]}" font-weight="700">自有 tap 各 Formula 的首次 PR 与更新次数</text>',
        f'<text x="32" y="80" font-size="15" fill="{p["sub"]}">来源：GitHub social4hyq/homebrew-core 已合入 PR · 共 {total_n} 个包（当前 tap {len(cur_items)} 个 + 已迁出迁移包 {len(mig_items)} 个）</text>',
        f'<rect x="32" y="104" width="{W - 64}" height="96" rx="14" fill="{p["card_bg"]}" stroke="{p["border"]}"/>',
        f'<text x="50" y="132" font-size="14" font-weight="700" fill="{p["title"]}">每行从左到右：名称（等宽） → 首次 PR 日期 → #首次 PR 编号 → 更新次数横条与数字</text>',
        f'<text x="50" y="160" font-size="13.5" fill="{p["sub"]}">横条与最右数字表示「首次 PR 之后的更新 PR 次数」，所有行共用同一横条标尺。</text>',
        f'<text x="50" y="184" font-size="13" fill="{p["sub"]}">排序：各组内按首次 PR 合入日期从早到晚排列（左列为前半部分，右列为后半部分）。</text>',
    ]

    for b in blocks:
        y0 = b["y"]
        out.append(f'<text x="32" y="{y0 + 22}" font-size="17" fill="{p["title"]}" font-weight="700">{esc(b["title"])}</text>')
        out.append(f'<text x="{W - 32}" y="{y0 + 22}" text-anchor="end" font-size="14" fill="{p["sub"]}">{esc(b["count"])}</text>')
        box_y = y0 + 34
        box_h = b["h"] - 34
        out.append(f'<rect x="32" y="{box_y}" width="{W - 64}" height="{box_h}" rx="14" fill="{p["card_bg"]}" stroke="{p["border"]}"/>')
        for ci, col_items in enumerate(b["cols"]):
            cx = col_xs[ci]
            out.append(f'<text x="{cx + 12}" y="{box_y + 22}" font-size="11.5" fill="{p["sub"]}" font-weight="600">名称 / 首次 PR 日期 / PR / 更新次数</text>')
            ry = box_y + 34
            for it in col_items:
                name_x = cx + 12
                pr_txt = f'#{it["first_pr"]}' if it["first_pr"] is not None else "—"
                upd_txt = str(it["updates"]) if it["updates"] is not None else "—"
                out.append(f'<text x="{name_x}" y="{ry + 15}" font-family="{MONO_STACK}" font-size="12.5" fill="{p["title"]}">{esc(it["name"])}</text>')
                out.append(f'<text x="{cx + 202}" y="{ry + 15}" font-family="{MONO_STACK}" font-size="12" fill="{p["sub"]}">{esc(it["first_date"])}</text>')
                out.append(f'<text x="{cx + 296}" y="{ry + 15}" font-family="{MONO_STACK}" font-size="12" fill="{p["sub"]}">{esc(pr_txt)}</text>')
                bar_x = cx + 358
                bw = max(0, int(round((it["updates"] or 0) / max_upd * 92)))
                out.append(f'<rect x="{bar_x}" y="{ry + 3}" width="92" height="13" rx="3" fill="{p["track"]}"/>')
                if bw > 0:
                    out.append(f'<rect x="{bar_x}" y="{ry + 3}" width="{bw}" height="13" rx="3" fill="{p["bar"]}" opacity="0.85"/>')
                out.append(f'<text x="{cx + 458}" y="{ry + 15}" font-family="{MONO_STACK}" font-size="12" fill="{p["title"]}" font-weight="600">{esc(upd_txt)}</text>')
                ry += row_h

    for i, line in enumerate(foot_lines):
        out.append(f'<text x="32" y="{foot_y + i * 22}" font-size="13" fill="{p["sub"]}">{esc(line)}</text>')
    out.append("</g></svg>\n")
    return "".join(out)


def main():
    text = README_PATH.read_text(encoding="utf-8")
    mig_rows = parse_migration_rows(text)
    mr_numbers = [mr for _, mr in mig_rows]
    mr_dates = fetch_primary_mr_dates(mr_numbers)
    timeline_items = [(name, mr_dates[mr]) for name, mr in mig_rows]
    print(f"Roadmap: {len(timeline_items)} formulas, dates {min(d for _, d in timeline_items)}..{max(d for _, d in timeline_items)}")

    cur_items, mig_items = compute_tap_pr_stats({name for name, _ in mig_rows})
    print(f"Tap PR stats: current={len(cur_items)}, migrated_out={len(mig_items)}")

    IMAGES_DIR.mkdir(parents=True, exist_ok=True)
    for suffix, pal in (("light", LIGHT), ("dark", DARK)):
        (IMAGES_DIR / f"upstream-roadmap-{suffix}.svg").write_text(render_roadmap_svg(pal, timeline_items), encoding="utf-8")
        (IMAGES_DIR / f"upstream-tap-pr-stats-{suffix}.svg").write_text(render_tap_stats_svg(pal, cur_items, mig_items), encoding="utf-8")
    print("SVG charts written to", IMAGES_DIR)


if __name__ == "__main__":
    main()
