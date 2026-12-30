#!/bin/bash
# reconcile-daily.sh — 每日对账兜底（2026-12-11 自优化，W-20261210-07）
# 每天 21:30 systemd timer 触发；扫台账漏网之鱼，产 daily-brief，异常项推 Owner。
# 检查项：
#   1. running 任务疑似停更（任务目录 mtime > 4h 且无 runner 进程存活）
#   2. 后台任务疑似漏终态（heartbeat.log 在、hl.done 缺、runner/watchdog 进程全死）
#   3. 推送失败遗留（notify-failed.log 存在且无 reported at 标记）
#   4. 待决策积压统计（提醒路由层推决策单）
#   5. 台账↔看板对账（board-diff.sh：TASKS.md ↔ factory/board.json，migration-plan.md P0 观测）
# 推送失败自动降级为只落 brief——路由层每日反思（CLAUDE.md 开局动作 4）会读 brief 补推。
# 注意：systemd 环境无 bridge 注入变量，unit 里用 Environment= 注入（profile 变更时需同步更新 unit）。

HUB="${HOME}/worker-agent"
# lark-cli 解析加固（2026-12-22 W-11/12/14 实锤：timer PATH 无 nvm，Environment= 也没兜住 PATH）
command -v lark-cli >/dev/null 2>&1 || {
  _nb="$(ls -t "$HOME"/.config/nvm/versions/node/*/bin/lark-cli 2>/dev/null | head -1)"
  [ -x "${_nb:-}" ] && export PATH="$(dirname "$_nb"):$PATH"
}
TODAY=$(date +%F)
BRIEF="$HUB/tasks/daily-brief-$TODAY.md"
OWNER=$(head -1 "$HUB/tools/.owner-open-id" 2>/dev/null | tr -d '[:space:]')
[ -z "$OWNER" ] && OWNER=$(grep -o 'ou_[0-9a-f]*' "$HUB/memory/owner.md" | head -1)
issues=()

# ── 1+2：逐个 running 任务检查 ──
# 2026-12-29 修：旧精确匹配 '| running |' 漏 'running｜…' 形态（同 check-running/pending 同族 bug），统一前缀匹配
RUNNING_IDS=$(grep -E '^\| W-[0-9]{8}-[0-9]{2} ' "$HUB/TASKS.md" 2>/dev/null | grep -E '\| running[｜| ]' | sed -E 's/^\| (W-[0-9]{8}-[0-9]{2}) .*/\1/' | sort -u)
now=$(date +%s)
for id in $RUNNING_IDS; do
  d="$HUB/tasks/$id"
  [ -d "$d" ] || continue
  # 2. 后台任务漏终态：heartbeat 在 + hl.done 缺 + 进程全死
  if [ -f "$d/heartbeat.log" ] && [ ! -f "$d/hl.done" ]; then
    if ! pgrep -f "tasks/$id/runner.sh|tasks/$id/archivist.sh" >/dev/null 2>&1; then
      issues+=("🚨 $id 疑似漏终态：heartbeat.log 存在、hl.done 缺失、runner/watchdog 进程已死（旧版包装 W-20261210-02 同款；新版看门狗兜底后不应再出现）")
    fi
  fi
  # 1. 疑似停更：任务目录 4h 无动静（在跑的 headless 至少会有首跑结束事件写 heartbeat）
  mtime=$(stat -c %Y "$d" 2>/dev/null || echo "$now")
  age=$(( (now - mtime) / 3600 ))
  if [ "$age" -ge 4 ] && ! pgrep -f "tasks/$id/" >/dev/null 2>&1; then
    issues+=("⏳ $id 任务目录 ${age}h 无动静且无进程存活（running 疑似停更，需路由层对账）")
  fi
done

# ── 3：推送失败遗留 ──
while IFS= read -r f; do
  [ -f "$f" ] || continue
  grep -q "reported at" "$f" || issues+=("📤 推送失败遗留未补报：$f（补报后追加 reported at 行）")
done < <(find "$HUB/tasks" -maxdepth 2 -name notify-failed.log -newermt "$TODAY 00:00" 2>/dev/null)

# ── 4：待决策积压 ──
PENDING=$(grep -oE '待决策 [0-9]+' "$HUB/TASKS.md" | grep -oE '[0-9]+' | awk '{s+=$1} END {print s+0}')
PENDING_TASKS=$(grep -cE '待决策 [1-9]' "$HUB/TASKS.md" || true)

# ── 5：台账↔看板对账（board-diff.sh，只读；偏差明细在 factory/diff-$TODAY.log 最新块）──
BOARD_DIFF_LINE="（tools/board-diff.sh 缺失，跳过）"
if [ -x "$HUB/tools/board-diff.sh" ]; then
  bd_out=$("$HUB/tools/board-diff.sh" "$HUB" 2>&1) && bd_rc=0 || bd_rc=$?
  bd_dev=$(printf '%s\n' "$bd_out" | sed -n 's/^偏差 \([0-9]\{1,\}\)$/\1/p' | tail -1)
  bd_dev="${bd_dev:-?}"
  BOARD_DIFF_LINE="偏差 ${bd_dev}（exit ${bd_rc}，factory/diff-$TODAY.log）"
  [ "$bd_rc" -ne 0 ] && issues+=("🧮 台账↔看板偏差 ${bd_dev}：TASKS.md 与 factory/board.json 不一致（明细 factory/diff-$TODAY.log 最新块；末行「偏差 0」才是干净态）")
fi

# ── 6：日反思空日检测（2026-12-29 backlog：12-28 活动日无反思落盘——跨天唤醒规则覆盖不到当天会话）──
# 昨日本机 bridge 有会话日志（=有活动）而 memory/reflections/昨日.md 不存在 → 记异常（次晨日反思时补写）
YEST=$(date -d yesterday +%F); YEST_C=$(date -d yesterday +%Y%m%d)
REFLECTION_LINE="跳过（昨日无会话活动）"
if ls "$HOME"/.lark-channel/profiles/*/logs/bridge-$YEST_C.jsonl >/dev/null 2>&1; then
  SHORT_YEST=${YEST#????-}
  if [ -f "$HUB/memory/reflections/$YEST.md" ] \
     || grep -q "^## $YEST" "$HUB/memory/reflections/${YEST%-*}.md" 2>/dev/null \
     || grep -qE "$YEST|$SHORT_YEST" "$HUB/memory/reflections/$TODAY.md" 2>/dev/null; then
    REFLECTION_LINE="ok（$YEST 反思已落盘）"
  else
    REFLECTION_LINE="缺（$YEST 有会话活动但无 memory/reflections/$YEST.md）"
    issues+=("🪞 日反思空日：$YEST 有会话活动但无 memory/reflections/$YEST.md——次晨跨天唤醒补写＋推精简版")
  fi
fi

# ── 产 brief ──
{
  echo "# 每日对账 brief — $TODAY"
  echo ""
  echo "由 tools/reconcile-daily.sh 自动产出（21:30 timer）；路由层日反思开局必读。"
  echo ""
  echo "## 检查结果"
  echo "- running 任务数：$(echo "$RUNNING_IDS" | grep -c . || true)（$(echo "$RUNNING_IDS" | tr '\n' ' ')）"
  echo "- 待决策积压：${PENDING} 项（${PENDING_TASKS} 个任务）→ 需推带推荐选项的决策单"
  echo "- 台账↔看板对账（board-diff）：${BOARD_DIFF_LINE}"
  echo "- 日反思：${REFLECTION_LINE}"
  if [ ${#issues[@]} -eq 0 ]; then
    echo "- 异常项：无"
  else
    echo "- 异常项：${#issues[@]}"
    printf '%s\n' "${issues[@]}"
  fi
} > "$BRIEF"

# ── 异常推送（lark 环境可用才推；失败降级只落 brief）──
if [ ${#issues[@]} -gt 0 ] && [ -n "$LARK_CHANNEL" ] && [ -n "$OWNER" ]; then
  text="📋 每日对账 $TODAY：${#issues[@]} 项异常
$(printf '%s\n' "${issues[@]}" | head -5)
待决策积压 ${PENDING} 项（${PENDING_TASKS} 任务）｜详见 $BRIEF"
  if ! lark-cli im +messages-send --user-id "$OWNER" --text "$text" --as bot >/dev/null 2>&1; then
    sleep 20
    lark-cli im +messages-send --user-id "$OWNER" --text "$text" --as bot >/dev/null 2>&1 \
      || echo "[reconcile] 推送失败（已降级只落 brief，路由层日反思兜底）" >> "$BRIEF"
  fi
fi

echo "[reconcile] $TODAY brief 已产：$BRIEF（异常 ${#issues[@]} 项）"
