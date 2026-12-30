#!/usr/bin/env bash
# 台账自动归档：TASKS.md 保留全部非终态 + 终态仅当日（次日 22:00 timer 归档昨日终态行）；超窗口终态行按月归档到 tasks/archive/TASKS-YYYY-MM.md。
# 例外：状态列含未闭环「待决策 n」（n≥1）的终态行不归档，决策闭环（清零/移除）后下次执行归档。
# 有变更时（默认）git commit + push（仅 TASKS.md 与 tasks/archive/，不含日志）。
# 用法：tools/archive-tasks.sh [--no-git]
set -euo pipefail

HUB="${WORKER_AGENT_HOME:-$(cd "$(dirname "$0")/.." && pwd)}"
TASKS="$HUB/TASKS.md"
ARCHIVE_DIR="$HUB/tasks/archive"
LOG="$ARCHIVE_DIR/archive.log"
RETENTION_DAYS=0
DO_GIT=1
[[ "${1:-}" == "--no-git" ]] && DO_GIT=0

[[ -f "$TASKS" ]] || { echo "TASKS.md not found: $TASKS" >&2; exit 1; }
mkdir -p "$ARCHIVE_DIR"

# 防并发（定时任务与手动补跑可能撞车）
exec 9>"$ARCHIVE_DIR/.lock"
flock -n 9 || { echo "another archive run in progress, skip"; exit 0; }

ts() { date '+%Y-%m-%d %H:%M:%S'; }
cutoff=$(date -d "-${RETENTION_DAYS} days" +%Y-%m-%d)

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

python3 - "$TASKS" "$ARCHIVE_DIR" "$cutoff" "$tmp" <<'PY'
import os
import re
import sys

tasks_path, archive_dir, cutoff, out_path = sys.argv[1:5]
TERMINAL = {"done", "failed", "cancelled"}
ROW_RE = re.compile(r'^\|\s*(W-\d{8}-\d+)\s*\|')

kept = []
archived = {}  # "YYYY-MM" -> [row lines]
with open(tasks_path, encoding="utf-8") as f:
    for line in f:
        m = ROW_RE.match(line)
        if m:
            fields = [x.strip() for x in line.strip().strip('|').split('|')]
            date_s = fields[1] if len(fields) > 1 else ""
            status = fields[6] if len(fields) > 6 else ""
            # 待决策保护：终态行含「待决策 n」(n≥1) 且决策单未推送（tasks/<ID>/decision-pushed.flag 缺失）→ 不归档，防未闭环决策项消失
            has_pending = bool(re.search(r'待决策\s*[1-9]', line)) and not os.path.exists(
                os.path.join(os.path.dirname(tasks_path), "tasks", m.group(1), "decision-pushed.flag"))
            if re.fullmatch(r'\d{4}-\d{2}-\d{2}', date_s) and status.startswith(tuple(TERMINAL)) and date_s < cutoff \
                    and not has_pending:
                archived.setdefault(date_s[:7], []).append(line.rstrip("\n"))
                continue
        kept.append(line)

with open(out_path, "w", encoding="utf-8") as f:
    f.writelines(kept)

for month, rows in sorted(archived.items()):
    path = os.path.join(archive_dir, f"TASKS-{month}.md")
    new_file = not os.path.exists(path)
    with open(path, "a", encoding="utf-8") as f:
        if new_file:
            f.write(f"# 任务台账归档 — {month}\n\n")
            f.write("> 由 tools/archive-tasks.sh 自动归档；原表见 TASKS.md。\n\n")
            f.write("| ID | 日期 | 项目 | 目标 | 档位 | 机制 | 状态 | 产物 |\n")
            f.write("|---|---|---|---|---|---|---|---|\n")
        for row in rows:
            f.write(row + "\n")
    print(f"archived {len(rows)} row(s) -> {path}")

kept_rows = sum(1 for l in kept if ROW_RE.match(l))
print(f"kept {kept_rows} row(s), cutoff {cutoff}")
PY

changed=0
if ! cmp -s "$TASKS" "$tmp"; then
    mv "$tmp" "$TASKS"
    changed=1
fi

{
    echo "$(ts) | cutoff=$cutoff | changed=$changed"
} >> "$LOG"

if [[ $changed -eq 1 && $DO_GIT -eq 1 ]]; then
    cd "$HUB"
    git add -A -- TASKS.md tasks/archive
    if git diff --cached --quiet; then
        echo "$(ts) | git: nothing staged" >> "$LOG"
    else
        if git commit -m "chore: 台账自动归档 $(date '+%Y-%m-%d')" \
                      -m "Co-Authored-By: Claude Code <noreply@anthropic.com>" >> "$LOG" 2>&1; then
            if git push origin HEAD >> "$LOG" 2>&1; then
                echo "$(ts) | git: committed & pushed" >> "$LOG"
            else
                echo "$(ts) | WARN: git push FAILED" >> "$LOG"
            fi
        else
            echo "$(ts) | WARN: git commit FAILED" >> "$LOG"
            exit 1
        fi
    fi
fi
