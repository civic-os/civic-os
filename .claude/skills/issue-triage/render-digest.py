# Copyright (C) 2023-2026 Civic OS, L3C
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Render the issue-triage digest page from the run's state file.

    python3 -I render-digest.py state.json > digest.html

The state file is described in SKILL.md (section 7). Every value from it is
escaped: issue and PR titles are untrusted text. Links are built from `repo`
and item numbers, never taken from the state file.
"""
import datetime
import html
import json
import sys

state = json.load(open(sys.argv[1]))
esc = lambda v: html.escape(str(v if v is not None else ""), quote=True)
repo = state.get("repo", "civic-os/civic-os")
run_day = datetime.date.fromisoformat(state["last_run"][:10])

KINDS = {
    "decision": "Decision",
    "review": "Review PR",
    "stale": "Stale PR",
    "release": "Release",
    "close": "Close",
}


def link(item):
    n = item.get("number")
    if not n:
        return ""
    kind = "pull" if item.get("is_pr") else "issues"
    label = ("PR " if item.get("is_pr") else "#") + str(int(n))
    return '<a href="https://github.com/%s/%s/%d">%s</a>' % (esc(repo), kind, int(n), label)


def age(since):
    try:
        days = (run_day - datetime.date.fromisoformat(str(since)[:10])).days
    except ValueError:
        return ""
    return "today" if days <= 0 else ("1 day" if days == 1 else "%d days" % days)


waiting = sorted(state.get("waiting", []), key=lambda w: str(w.get("since", "")))
oldest = age(waiting[0].get("since")) if waiting else ""
rows = "".join(
    '<tr><td class="n">%s</td><td>%s</td><td>%s</td><td><b>%s</b><br><span class="d">%s</span></td></tr>'
    % (esc(age(w.get("since"))), esc(KINDS.get(w.get("kind"), w.get("kind"))), link(w), esc(w.get("title")), esc(w.get("detail")))
    for w in waiting
)
log = "".join(
    "<li><b>%s</b> <span class=\"d\">main %s</span><ul>%s</ul></li>"
    % (esc(e.get("date")), esc(e.get("sha")), "".join("<li>%s</li>" % esc(c) for c in e.get("changes", [])) or "<li>No change</li>")
    for e in list(reversed(state.get("log", [])))[:30]
)

print("""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Civic OS triage digest</title>
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Manrope:wght@400;600;700&display=swap">
<style>
/* VOICE work: a standing to-do page, read in a minute
   IDEA an audit sheet: open items first, oldest at the top
   PICTURE the waiting count on a yellow slab, then the waiting table
   COLOUR white, ink #101418, yellow #ffd84a slab only, slate for secondary text
   TYPE Manrope throughout
   LAYOUT figure row, waiting table, change log, last full report folded */
:root{color-scheme:light dark;--bg:light-dark(#fff,#101418);--ink:light-dark(#101418,#e8ecf0);--mute:light-dark(#56606b,#9aa5b1);--rule:light-dark(#dde2e7,#2a323b);--slab:#ffd84a}
:root[data-theme=light]{color-scheme:light}:root[data-theme=dark]{color-scheme:dark}
*{box-sizing:border-box;min-width:0}
body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.55 Manrope,system-ui,sans-serif;overflow-x:clip}
.band{padding:clamp(24px,4vw,48px) max(5vw,16px);max-width:1240px;margin:0 auto}
h1{font-size:clamp(32px,5vw,44px);line-height:1.05;letter-spacing:-.02em;margin:0 0 6px}
h2{font-size:20px;margin:32px 0 10px}
.meta{color:var(--mute);margin:0}
.figs{display:flex;flex-wrap:wrap;gap:16px;margin-top:20px}
.fig{padding:14px 18px;border:1px solid var(--rule)}
.fig.key{background:var(--slab);color:#101418;border-color:var(--slab)}
.fig b{display:block;font-size:clamp(28px,5vw,40px);line-height:1.1}
.scroll{overflow-x:auto}
table{border-collapse:collapse;width:100%%}
th,td{text-align:start;vertical-align:top;padding:10px 8px;border-bottom:1px solid var(--rule)}
th{font-weight:600;color:var(--mute);font-size:14px}
td.n{white-space:nowrap;font-variant-numeric:tabular-nums}
.d{color:var(--mute);font-size:14px}
a{color:inherit;text-underline-offset:3px}
ul{padding-inline-start:20px}
pre{overflow-x:auto;white-space:pre-wrap;font-size:14px;border:1px solid var(--rule);padding:12px}
@media(max-width:600px){thead{display:none}tr{display:grid;padding-block:8px;border-bottom:1px solid var(--rule)}td{border:0;padding:2px 0}}
</style></head><body><main class="band">
<h1>Waiting on you: %d</h1>
<p class="meta">Last run %s &middot; main %s &middot; latest tag %s &middot; next patch %s</p>
<div class="figs"><div class="fig key"><b>%d</b>items waiting</div><div class="fig"><b>%s</b>oldest</div></div>
<h2>Waiting on you, oldest first</h2>
<div class="scroll"><table><thead><tr><th>Age</th><th>Kind</th><th>Item</th><th>What</th></tr></thead><tbody>%s</tbody></table></div>
<p class="d">Answer a decision or redirect a deferred issue by commenting on the issue; the next run picks it up.</p>
<h2>Changes, newest first</h2>
<ul>%s</ul>
<details><summary>Last full report</summary><pre>%s</pre></details>
</main></body></html>""" % (
    len(waiting), esc(state["last_run"]), esc(state.get("main_sha")), esc(state.get("latest_tag")), esc(state.get("next_patch")),
    len(waiting), esc(oldest or "none"),
    rows or '<tr><td colspan="4">Nothing is waiting on you.</td></tr>',
    log or "<li>No runs recorded yet.</li>",
    esc(state.get("report_md", "")),
))
