#!/bin/bash
# reconcile-pending.sh — 待决策/异常高频巡逻（2026-12-11 自优化，Owner 痛点：审核结果不发给他无法决策）
# systemd timer 每小时触发。根治两个黑窗：
#   1. 任务 done 后决策单推送依赖路由层被唤醒（Owner 不说话就不醒）→ 巡逻直接补推
#   2. 漏终态/推送遗留只在每日 21:30 检查 → 高频化压缩到 1h 内
# 推送目标复用 notify-card.sh 路由（notify-thread.txt 话题优先 > notify-chat.txt 群 > Owner p2p）。
# 防重复：决策单推过后 touch decision-pushed.flag；异常项每次异常都推（量小）。

HUB="${HOME}/worker-agent"
# lark-cli 解析加固（2026-12-22 W-11/12/14 实锤：user timer 环境 PATH 无 nvm → 补推全败）
command -v lark-cli >/dev/null 2>&1 || {
  _nb="$(ls -t "$HOME"/.config/nvm/versions/node/*/bin/lark-cli 2>/dev/null | head -1)"
  [ -x "${_nb:-}" ] && export PATH="$(dirname "$_nb"):$PATH"
}
OWNER=$(head -1 "$HUB/tools/.owner-open-id" 2>/dev/null | tr -d '[:space:]')
[ -z "$OWNER" ] && OWNER=$(grep -o 'ou_[0-9a-f]*' "$HUB/memory/owner.md" | head -1)
[ -z "$OWNER" ] && { echo "[reconcile-pending] owner.md 无 open_id，退出" >&2; exit 1; }
TODAY=$(date +%F)

log() { echo "[$(date '+%F %T')] $*" >> "$HUB/tasks/reconcile-pending.log"; }

# ── 1. 待决策补推：台账 done 行含「待决策 N」且未推过决策单 ──
# 提取 HANDOFF 的决策段（## 待 Owner 决策/待决策 开头的段落）拼决策单；
# HANDOFF 缺决策段时兜底推台账行（带产物路径指引）。
# 超期纪律（rules/dispatch.md §待决策问题闭环）：>3 天未答 → 保守暂挂不推（记日志，等路由层处置）。
# 状态列前缀匹配（2026-12-21 修，同 check-running 12-16 修法）：台账惯例 done｜PASS｜摘要 形态，
# 旧精确匹配 '| done |' 全漏 → W-20261218-01 待决策卡 3 天无人补推（12-21 实锤）
grep -E '\| done[｜| ]' "$HUB/TASKS.md" | grep -E '待决策 [1-9]' | awk -F'|' '{print $2}' | tr -d ' ' | sort -u | while read -r id; do
  d="$HUB/tasks/$id"
  [ -d "$d" ] || continue
  [ -f "$d/decision-pushed.flag" ] && { log "$id 决策单已推过，跳过"; continue; }
  [ -f "$d/decision-closed.flag" ] && { log "$id 待决策已被 Owner 拍板关闭，跳过"; continue; }
  row_date=$(grep "| $id |" "$HUB/TASKS.md" | head -1 | awk -F'|' '{print $3}' | tr -d ' ')
  age=$(( ($(date +%s) - $(date -d "${row_date:-$(date +%F)}" +%s)) / 86400 ))
  if [ "$age" -ge 3 ]; then
    log "$id 待决策超 ${age} 天未答 → 保守暂挂不推（等路由层按纪律处置）"
    continue
  fi

  # 从台账行提取项目 slug 与目标一句话（第 3/4 列）
  row=$(grep "| $id |" "$HUB/TASKS.md" | head -1)
  slug=$(echo "$row" | awk -F'|' '{print $4}' | tr -d ' ')
  goal=$(echo "$row" | awk -F'|' '{print $5}' | tr -d ' ' | cut -c1-18)

  # 提取 HANDOFF 决策段（到下一个 ## 或文件尾）
  section=""
  if [ -f "$d/HANDOFF.md" ]; then
    section=$(awk '/^#+ .*(待.*决策|决策|遗留)/{f=1;next} f && /^#+ /{f=0} f' "$d/HANDOFF.md" | grep -v '^[[:space:]]*$' | head -30)
  fi
  if [ -n "$section" ]; then
    summary="**以下待决策项需你拍板（编号答复即可，例：1 选A）**：

$section

（完整上下文见 tasks/$id/HANDOFF.md；hourly 巡逻自动补推）"
  else
    summary="本任务有待决策项未答复（台账标记）。完整决策点见 tasks/$id/HANDOFF.md——此条为 hourly 巡逻补推，决策段未随 HANDOFF 落盘属产出缺陷，路由层下轮补齐。"
  fi

  echo "$summary" | "$HUB/tools/notify-card.sh" "$id" needs_input "$slug" "reconcile-pending（巡逻）" "tasks/$id/" "${goal:-任务决策}" >/dev/null 2>&1
  rc=$?
  if [ "$rc" -eq 0 ]; then
    touch "$d/decision-pushed.flag"
    log "$id 决策单已补推（needs_input 卡）"
  else
    log "$id 决策单推送失败（notify-card exit=$rc）"
  fi
done

# ── 2. 漏终态/推送遗留轻量检查（与 daily 同则，高频化；异常才推 Owner）──
issues=()
# 2026-12-29 修：旧正则 '\| running[｜|]' 不匹配普通写法 '| running |'（空格）→ 整个 running 检查块从未命中
#（12-25 W-20261225-04 hl.done 17:53 已落、台账 running 挂到 12-26，巡逻无 ⏳ 行实锤）；提取法对齐 check-running.sh
RUNNING_IDS=$(grep -E '^\| W-[0-9]{8}-[0-9]{2} ' "$HUB/TASKS.md" 2>/dev/null | grep -E '\| running[｜| ]' | sed -E 's/^\| (W-[0-9]{8}-[0-9]{2}) .*/\1/' | sort -u)
now=$(date +%s)
for id in $RUNNING_IDS; do
  d="$HUB/tasks/$id"
  [ -d "$d" ] || continue
  ALIVE=0; pgrep -f "tasks/$id/runner.sh|tasks/$id/archivist.sh" >/dev/null 2>&1 && ALIVE=1
  if [ -f "$d/heartbeat.log" ] && [ ! -f "$d/hl.done" ] && [ "$ALIVE" -eq 0 ]; then
    issues+=("🚨 $id 疑似漏终态：heartbeat 在、hl.done 缺、进程已死（看门狗兜底应为 hl.status 在而 hl.done 缺——此为旧版包装同款）")
  elif [ "$ALIVE" -eq 0 ] && { [ -f "$d/hl.done" ] || [ -f "$d/hl.status" ]; }; then
    # 终态已落但台账未收敛（2026-12-13 W-20261211-11 实锤：终态卡推了 50h，收敛等 Owner 消息才做）
    if [ ! -f "$d/converge-nudged.flag" ]; then
      issues+=("⏳ $id 终态已落（hl.status/done 在）但台账仍 running、进程已死——路由层下轮必须收敛（复验+台账+三栏报告）")
      touch "$d/converge-nudged.flag"
    fi
  elif [ "$ALIVE" -eq 1 ] && [ -f "$d/heartbeat.log" ] && [ ! -f "$d/hl.done" ] && [ -z "$(find "$d/heartbeat.log" -mmin -30)" ] && [ ! -f "$d/running-stuck.flag" ]; then
    # 疑似卡住（W-20261211-11 验收④未落地项补齐；flag 防每小时重复打扰）
    issues+=("⛔ $id 疑似卡住：进程在、心跳 30 分钟无新增（看门狗超时提醒应已触发；核实后继续或终止）")
    touch "$d/running-stuck.flag"
  fi
done
while IFS= read -r f; do
  [ -f "$f" ] || continue
  grep -q "reported at" "$f" || issues+=("📤 推送失败遗留未补报：$f")
done < <(find "$HUB/tasks" -maxdepth 2 -name notify-failed.log -newermt "$TODAY 00:00" 2>/dev/null)

if [ ${#issues[@]} -gt 0 ]; then
  for line in "${issues[@]}"; do log "$line"; done
  msg="hourly 巡逻发现 ${#issues[@]} 项异常（详见 tasks/reconcile-pending.log）：
$(printf '\n- %s' "${issues[@]}")"
  lark-cli im +messages-send --user-id "$OWNER" --text "$msg" --as bot >/dev/null 2>&1 \
    && log "异常 ${#issues[@]} 项已推 Owner" || log "异常推送失败"
else
  log "巡逻干净：无待决策积压、无异常"
fi
