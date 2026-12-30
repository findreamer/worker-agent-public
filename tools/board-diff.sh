#!/usr/bin/env bash
# board-diff.sh — TASKS.md 台账 ↔ factory/board.json 只读对账（migration-plan.md P0，W-20261214-03）
# 纯只读红线：绝不回写 board.json / TASKS.md；日志只追加 factory/diff-YYYY-MM-DD.log
#
# 对比口径（migration-plan.md P0 Go/No-Go）：
#   ① 台账行集合 ↔ cards 集合按 ID 对齐——台账 ID 重复行 / 台账有行看板无卡 / 看板有卡台账无行 均记偏差
#     （archived=true 的归档骨架卡是 board-generate.mjs 的设计行为——目录已归档但台账行仍在保留期内，
#       不算缺卡；其 status/stage 照常参与 ②③ 对比）
#   ② 逐卡 status 一致（台账列小写后比对，同 board-generate 口径）
#   ③ 台账产物列「待决策 n>0」（首个数字，同 board-generate stageOf 口径）↔ stage=pending_close 双向一致
#     （running 卡的 pending_close 依赖包装器实况、时序敏感，不作为对账判据）
#
# 用法：tools/board-diff.sh [hub根目录]   （缺省 = 脚本所在目录的上一级）
# 退出码：偏差 0 → exit 0；偏差 >0 → exit 1；每块末行结论 `偏差 N` 可被脚本 grep
set -uo pipefail

HUB="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
LOG_DIR="$HUB/factory"
LOG="$LOG_DIR/diff-$(date +%F).log"
mkdir -p "$LOG_DIR"

out=$(python3 - "$HUB/TASKS.md" "$HUB/factory/board.json" "$HUB/tools/status-words.txt" <<'PY'
import json, re, sys

def ledger_status(cell):
    # 口径移植 board-generate.mjs ledgerStatus：状态列行首提取纯状态词（2026-12-15 实锤：
    # 装饰写法 done｜PASS｜摘要 裸比对必偏差；容错行首 markdown 修饰符，取不到返回原文）
    # 词表单一事实源＝tools/status-words.txt（2026-12-24 抽取，同族四犯根治；argv[3] 缺失回退内置表，
    # 新增状态词只改词表文件，禁止再在各脚本内手抄词表）
    words_path = sys.argv[3] if len(sys.argv) > 3 else None
    try:
        words = [w.strip() for w in open(words_path, encoding='utf-8')
                 if w.strip() and not w.strip().startswith('#')]
    except Exception:
        words = ['done', 'failed', 'cancelled', 'closed', 'needs_input', 'blocked', 'running', 'planned', 'queued']
    status_re = re.compile(r"^[*_`~\s]*(" + "|".join(re.escape(w) for w in words) + r")\b")
    s = str(cell or '').strip().lower()
    m = status_re.match(s)
    return m.group(1) if m else s


tasks_path, board_path = sys.argv[1], sys.argv[2]
devs = []

# ── 解析台账（口径移植 board-generate.mjs：| 开头、跳过分隔行、≥9 列、ID 正则）──
ledger = {}   # id -> [(status, deliverable), ...]
row_count = 0
try:
    for raw in open(tasks_path, encoding='utf-8'):
        line = raw.strip()
        if not line.startswith('|') or '|---' in line:
            continue
        c = [x.strip() for x in line.split('|')]
        if len(c) < 9 or not re.fullmatch(r'W-\d{8}-\d{2}', c[1]):
            continue
        row_count += 1
        ledger.setdefault(c[1], []).append((ledger_status(c[7]), c[8]))
except OSError as e:
    devs.append(f'[台账读取失败] {e}')

# ── 读 board.json ──
cards = []
try:
    board = json.load(open(board_path, encoding='utf-8'))
    cards = board.get('cards') or []
except Exception as e:
    devs.append(f'[board.json 读取失败] {e}')

all_cards = {}
for c in cards:
    all_cards.setdefault(c.get('id'), []).append(c)

# ① ID 集合对齐
for tid in sorted(ledger):
    if len(ledger[tid]) > 1:
        devs.append(f'[台账 ID 重复] {tid} 出现 {len(ledger[tid])} 行（ID 对齐失效，须路由层去重改号）')
for tid in sorted(set(ledger) - set(all_cards)):
    devs.append(f'[台账行在看板缺失] {tid}（台账有行、board.json 无卡——看板未再生或丢卡）')
for cid in sorted(set(all_cards) - set(ledger)):
    tag = '（归档骨架）' if all(c.get('archived') for c in all_cards[cid]) else ''
    devs.append(f'[看板卡在台账缺行] {cid}{tag}（board.json 有卡、TASKS.md 无行——看板滞后或台账误删）')

# ② 逐卡 status
for cid in sorted(set(ledger) & set(all_cards)):
    led_status = ledger[cid][0][0]  # 重复行取首行状态（重复本身已记偏差）
    for c in all_cards[cid]:
        if c.get('status') != led_status:
            tag = '（归档骨架）' if c.get('archived') else ''
            devs.append(f'[status 不一致] {cid}{tag}: 台账={led_status} 看板={c.get("status")}')

# ③ 待决策 n>0 ↔ pending_close（双向；仅 done 卡——running 的待收敛时序敏感不作判据）
for cid in sorted(set(ledger) & set(all_cards)):
    led_status, deliverable = ledger[cid][0]
    if led_status != 'done':
        continue
    m = re.search(r'待决策\s*(\d+)', deliverable or '')
    n = int(m.group(1)) if m else 0
    expect = 'pending_close' if n > 0 else 'done'
    for c in all_cards[cid]:
        if c.get('stage') != expect:
            tag = '（归档骨架）' if c.get('archived') else ''
            devs.append(f'[待决策↔待收敛不一致] {cid}{tag}: 台账 done（待决策 {n}）应 stage={expect}，看板 stage={c.get("stage")}')

n_arch = sum(1 for c in cards if c.get('archived'))
print(f'台账行 {row_count}（ID 去重 {len(ledger)}）｜看板卡 {len(cards)}（非归档 {len(cards) - n_arch}｜归档骨架 {n_arch}）')
for d in devs:
    print(f'- ⚠️ {d}')
print(f'偏差 {len(devs)}')
PY
) || out=$'- ⚠️ [board-diff 内部错误] python 解析异常（见上方 stderr）
偏差 1'

{
  echo "==== board-diff $(date '+%F %T') | hub=$HUB"
  printf '%s\n' "$out"
} >> "$LOG"

printf '%s\n' "$out"
dev=$(printf '%s\n' "$out" | sed -n 's/^偏差 \([0-9]\{1,\}\)$/\1/p' | tail -1)
dev="${dev:-1}"
[ "$dev" -gt 0 ] && exit 1
exit 0
