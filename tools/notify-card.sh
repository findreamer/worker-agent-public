#!/bin/bash
# notify-card.sh — 后台任务终态卡片推送（规范见 rules/dispatch.md §卡片推送）
# 用法: echo "<摘要>" | tools/notify-card.sh <ID> <done|failed|blocked|needs_input|cancelled> <项目> <机制> [产物描述] [任务一句话]
#       第6参"任务一句话"必填（Owner 2026-12-09 要求）：写给 Owner 的人话标题（项目+对象+做什么，≤20字），禁止 HANDOFF/阶段N 等行话
# 行为: 卡片重试 2 次 → 失败降级 markdown 重试 3 次 → 仍失败落 tasks/<ID>/notify-failed.log
# 继承 bridge 注入环境（LARK_CHANNEL/LARKSUITE_CLI_CONFIG_DIR，bot 身份 ready）；禁止 unset——2026-12-08 实测 unset 会触发 "lark-channel context detected but not bound"，卡片+降级推送全失败

ID="$1"; STATUS="$2"; PROJECT="$3"; MECHANISM="$4"; ARTIFACT="$5"; TASK_DESC="$6"
HUB="$HOME/worker-agent"
# lark-cli 解析加固（2026-12-22 W-11/12/14 实锤：systemd user timer 环境 PATH 无 nvm，裸调 lark-cli 全败）
command -v lark-cli >/dev/null 2>&1 || {
  _nb="$(ls -t "$HOME"/.config/nvm/versions/node/*/bin/lark-cli 2>/dev/null | head -1)"
  [ -x "${_nb:-}" ] && export PATH="$(dirname "$_nb"):$PATH"
}
SUMMARY=$(cat)   # 摘要经 stdin 传入，避免 shell 转义问题

mkdir -p "$HUB/tasks/$ID"   # 失败留痕防护（2026-12-12 W-91/92 实锤：目录缺失时 >> notify-failed.log 静默失败、exit 0 假成功）
# Owner open_id 双机适配（2026-12-21）：open_id 是应用维度的，两台机器 bot 不同→id 不同。
# 机器本地优先 tools/.owner-open-id（gitignore，各机自建），缺省回退 owner.md（旧机视图）
OWNER=$(head -1 "$HUB/tools/.owner-open-id" 2>/dev/null | tr -d '[:space:]')
[ -z "$OWNER" ] && OWNER=$(grep -o 'ou_[0-9a-f]*' "$HUB/memory/owner.md" | head -1)
[ -z "$OWNER" ] && { echo "[notify-card] owner.md 无 open_id，推送中止" >&2; exit 1; }

# 回报目标路由（2026-12-09 Owner 协作纠正 [O]）：群/话题里派发的任务禁止私聊回报（上下文会断、群成员补充信息丢失）
# 规则：派发群任务时在 tasks/<ID>/notify-chat.txt 写入来源 chat_id → 卡片发到该群；无此文件才默认私聊 Owner
TARGET_CHAT=""
[ -f "$HUB/tasks/$ID/notify-chat.txt" ] && TARGET_CHAT=$(tr -d '[:space:]' < "$HUB/tasks/$ID/notify-chat.txt")

# ── 话题路由（2026-12-11 Owner 痛点修复，W-20261211-05 实锤）──
# 认知修正：私聊/群内话题（thread）**不是独立 chat**——话题归属 = root 消息（om_）。
# 此前话题任务卡在"话题 chat_id 待 Owner 提供"是在等一个不存在的东西；终态卡推 Owner p2p
# → 话题零回复、结果割裂在主窗口（Owner 本轮反馈）。
# 修复：tasks/<ID>/notify-thread.txt 存话题 root message id（om_ 直用；omt_ 自动解析成 om_ root）
# → 推送改走 messages-reply --reply-in-thread，卡片/降级全部落进话题流。
resolve_thread_root() {
  local t="$1" resolved="" errf=""
  if [[ "$t" =~ ^omt_[0-9a-z]+$ ]]; then
    # 2026-12-29 收口：解析逻辑下沉 tools/resolve-thread-root.sh（API user → API bot → bridge 日志反查）。
    # 2026-12-28 W-20261214-11 实锤：API 双身份失败时 bridge 日志反查兜底成功——旧实现缺此通道 → 卡降级走 chat。
    errf=$(mktemp)
    resolved=$("$HUB/tools/resolve-thread-root.sh" "$t" 2>"$errf" || true)
    [ -s "$errf" ] && cat "$errf" >> "$HUB/tasks/$ID/notify-failed.log"
    rm -f "$errf"
    [ -n "$resolved" ] && echo "$resolved"
    return 0
  fi
  [[ "$t" =~ ^om_[0-9a-z]+$ ]] && echo "$t" || echo ""
}
TARGET_THREAD=""
if [ -f "$HUB/tasks/$ID/notify-thread.txt" ]; then
  RAW_THREAD=$(tr -d '[:space:]' < "$HUB/tasks/$ID/notify-thread.txt")
  TARGET_THREAD=$(resolve_thread_root "$RAW_THREAD")
  if [ -n "$RAW_THREAD" ] && [ -z "$TARGET_THREAD" ]; then
    echo "[$(date '+%F %T')] notify-thread.txt 非法或解析失败（$RAW_THREAD）→ 忽略，走 chat 路由" >> "$HUB/tasks/$ID/notify-failed.log"
  fi
fi
# 话题路由优先于 chat 路由（话题即归属会话）：有 thread 就直接回复进话题，不走 send/镜像
if [ -n "$TARGET_THREAD" ]; then
  SEND_ARGS=()   # messages-reply 不需要 chat 定位，message-id 自带归属
else

# chat_id 格式防线（2026-12-11 W-20261211-03 实锤）：notify-chat.txt 非 oc_ 格式 = chat_id 待补。
# 2026-12-11 Owner 拍板改**双通道**（消灭黑窗）：不再静默挂起——镜像推送 Owner（正文标注「群路由待补」）
# + notify-failed.log 留痕待补；群 chat_id 固化后由路由层补推群
MIRROR_NOTE=""
if [ -n "$TARGET_CHAT" ] && ! [[ "$TARGET_CHAT" =~ ^oc_[0-9a-f]{16,}$ ]]; then
  echo "[$(date '+%F %T')] 群路由待补（notify-chat.txt 非 oc_）→ 已镜像推送 Owner：$ID $STATUS（群 chat_id 固化后补推群）" >> "$HUB/tasks/$ID/notify-failed.log"
  MIRROR_NOTE="⏳ **群路由待补**——本卡为 Owner 镜像推送（真实群 chat_id 未定；固化后路由层补推群）"
  SEND_ARGS=(--user-id "$OWNER")
elif [ -n "$TARGET_CHAT" ]; then
  SEND_ARGS=(--chat-id "$TARGET_CHAT")
else
  SEND_ARGS=(--user-id "$OWNER")
fi
[ ${#SEND_ARGS[@]} -gt 0 ] || { echo "[notify-card] 无推送目标（owner.md 无 open_id）" >&2; exit 1; }
[ -n "$MIRROR_NOTE" ] && SUMMARY="$MIRROR_NOTE

$SUMMARY"
fi

case "$STATUS" in
  done)        ICON="✅"; COLOR="green";  WORD="完成" ;;
  failed)      ICON="❌"; COLOR="red";    WORD="失败" ;;
  blocked)     ICON="⛔"; COLOR="orange"; WORD="受阻" ;;
  needs_input) ICON="💬"; COLOR="blue";   WORD="待输入" ;;
  cancelled)   ICON="🚫"; COLOR="grey";   WORD="已取消" ;;
  *)           ICON="🔔"; COLOR="blue";   WORD="$STATUS" ;;
esac

SUMFILE=$(mktemp); printf '%s' "$SUMMARY" > "$SUMFILE"
CARD_FILE=$(mktemp /tmp/notify-card-${ID}-XXXX.json)
# 标题可读性（2026-12-09 Owner 反馈）：有任务一句话时标题直接说人话，ID 挪 subtitle——Owner 看到 "✅ W-20261209-02 后台任务完成" 无法识别是什么任务
NOW="$(date '+%F %R')"
if [ -n "$TASK_DESC" ]; then
  CARD_TITLE="$ICON $TASK_DESC（$WORD）"
  SUBTITLE="$ID · $PROJECT · $NOW"
else
  CARD_TITLE="$ICON $ID 后台任务$WORD"
  SUBTITLE="$PROJECT · $MECHANISM · $NOW"
fi
META="**台账** $ID → $STATUS ｜ **机制** $MECHANISM"
[ -n "$ARTIFACT" ] && META="**产物** $ARTIFACT ｜ $META"

python3 - "$ID" "$CARD_TITLE" "$SUBTITLE" "$COLOR" "$SUMFILE" "$META" "$CARD_FILE" <<'PYEOF'
import json, sys
id_, title, subtitle, color, sumfile, meta, outfile = sys.argv[1:8]
summary = open(sumfile).read().strip()[:600] or '（无摘要输出，详见台账）'
card = {
  "schema": "2.0",
  "config": {"width_mode": "compact"},
  "header": {
    "title": {"tag": "plain_text", "content": title},
    "subtitle": {"tag": "plain_text", "content": subtitle},
    "template": color
  },
  "body": {"elements": [
    {"tag": "markdown", "content": summary},
    {"tag": "hr"},
    {"tag": "markdown", "content": meta, "text_size": "notation"}
  ]}
}
open(outfile, 'w').write(json.dumps(card, ensure_ascii=False))
PYEOF

SENT_CARD=0
ERR_LOG=$(mktemp)
# 发送封装（2026-12-11 话题路由）：有话题 root → messages-reply（卡片落进话题流），否则 messages-send
send_card_cmd() {
  if [ -n "$TARGET_THREAD" ]; then
    lark-cli im +messages-reply --message-id "$TARGET_THREAD" --reply-in-thread --msg-type interactive --content "@$CARD_FILE" --as bot
  else
    lark-cli im +messages-send "${SEND_ARGS[@]}" --msg-type interactive --content "@$CARD_FILE" --as bot
  fi
}
send_md_cmd() {
  if [ -n "$TARGET_THREAD" ]; then
    lark-cli im +messages-reply --message-id "$TARGET_THREAD" --reply-in-thread --markdown "[$ID] 后台终态（$STATUS）：$SUMMARY" --as bot
  else
    lark-cli im +messages-send "${SEND_ARGS[@]}" --markdown "[$ID] 后台终态（$STATUS）：$SUMMARY" --as bot
  fi
}
for i in 1 2; do
  send_card_cmd >/dev/null 2>>"$ERR_LOG" && SENT_CARD=1 && break
  sleep 30
done

# 推送结果必落 heartbeat（2026-12-12 W-08 17:08 静默教训：此前只有"推送开始"没有"推送结果"，成败两断无法追）
if [ "$SENT_CARD" -eq 1 ]; then
  echo "[$(date '+%F %T')] notify at ($STATUS) 终态卡已送达（$([ -n "$TARGET_THREAD" ] && echo thread || echo chat)）" >> "$HUB/tasks/$ID/heartbeat.log" 2>/dev/null || true
fi

if [ "$SENT_CARD" -eq 0 ]; then
  SENT=0
  for i in 1 2 3; do
    send_md_cmd >/dev/null 2>>"$ERR_LOG" && SENT=1 && break
    sleep 60
  done
  [ "$SENT" -eq 1 ] && echo "[$(date '+%F %T')] notify at ($STATUS) 终态卡降级 markdown 已送达（$([ -n "$TARGET_THREAD" ] && echo thread || echo chat)）" >> "$HUB/tasks/$ID/heartbeat.log" 2>/dev/null || true
  # 失败原因留痕（此前 stderr 全丢弃，notify-failed.log 无从诊断——2026-12-11 排障实痛点）
  [ "$SENT" -eq 0 ] && echo "[$(date '+%F %T')] 推送失败（卡片+降级均失败）：$ID $STATUS：$SUMMARY ｜ lark-cli 报错：$(tail -c 200 "$ERR_LOG" | tr '\n' ' ')" >> "$HUB/tasks/$ID/notify-failed.log"
  [ "$SENT" -eq 0 ] && echo "[$(date '+%F %T')] notify failed ($STATUS) 卡片+降级均推送失败（详见 notify-failed.log）" >> "$HUB/tasks/$ID/heartbeat.log" 2>/dev/null || true
fi
rm -f "$SUMFILE" "$CARD_FILE" "$ERR_LOG"
# 成功送达即自清（2026-12-29 backlog：12-28 W-20261214-11 实锤——解析失败过程行残留且无 reported at → 巡逻空报 5 小时）
# 仅当本次已走话题路由送达（thread）且 notify-failed.log 全是「过时的解析失败过程行」时自动补报；
# 走 chat 降级（thread 仍失败）或群路由待补等真实遗留 → 不自清，留给巡逻。
if { [ "$SENT_CARD" -eq 1 ] || [ "${SENT:-0}" -eq 1 ]; } && [ -n "$TARGET_THREAD" ]; then
  NF="$HUB/tasks/$ID/notify-failed.log"
  if [ -f "$NF" ] && ! grep -q "reported at" "$NF"; then
    if ! grep -vE 'thread root 解析|notify-thread\.txt 非法' "$NF" | grep -q .; then
      echo "[$(date '+%F %T')] reported at：本次已通过话题路由成功送达（thread），此前解析失败行属重试过程留痕、非实损（notify-card 自动补报）" >> "$NF"
    fi
  fi
fi
# 退出码诚实化（2026-12-22 实锤：失败分支只落痕不退出非零，rm 成功即 exit 0 → 巡逻误标 decision-pushed.flag，决策卡永久黑窗）
if [ "$SENT_CARD" -eq 1 ] || [ "${SENT:-0}" -eq 1 ]; then
  exit 0
else
  exit 1
fi
