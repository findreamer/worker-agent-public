#!/bin/bash
# send-file.sh — 文件投递幂等包装（2026-12-29 立，backlog 清理：12-24 我＋12-25 W-01/W-02 三犯「回执未解析即重发」）
# 用法: tools/send-file.sh <任务ID> <文件路径> [--thread <om_|omt_>] [--chat <oc_>] [--user <ou_>]
#   未显式指定目标时路由同 notify-card：tasks/<ID>/notify-thread.txt > notify-chat.txt > Owner p2p
# 幂等：①本地台账 tasks/<ID>/sent-files.log（target+sha256 命中即跳过）②lark-cli --idempotency-key（同键服务端去重）
# 成功 exit 0 并打印回执；失败 exit 1（错误原样打出，不静默）
set -uo pipefail
HUB="${HOME}/worker-agent"
command -v lark-cli >/dev/null 2>&1 || {
  _nb="$(ls -t "$HOME"/.config/nvm/versions/node/*/bin/lark-cli 2>/dev/null | head -1)"
  [ -x "${_nb:-}" ] && export PATH="$(dirname "$_nb"):$PATH"
}

ID="${1:-}"; FILE="${2:-}"
if [ $# -ge 2 ]; then shift 2; else shift $#; fi
THREAD=""; CHAT=""; USERTGT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --thread) THREAD="$2"; shift 2 ;;
    --chat)   CHAT="$2"; shift 2 ;;
    --user)   USERTGT="$2"; shift 2 ;;
    *) echo "❌ 未知参数：$1" >&2; exit 2 ;;
  esac
done

[ -n "$ID" ] && [ -n "$FILE" ] || { echo "用法: tools/send-file.sh <任务ID> <文件路径> [--thread om_|omt_] [--chat oc_]" >&2; exit 2; }
[ -f "$FILE" ] || { echo "❌ 文件不存在：$FILE" >&2; exit 1; }
fdir=$(cd "$(dirname "$FILE")" && pwd) || exit 1
fbase=$(basename "$FILE")
sha=$(sha256sum "$fdir/$fbase" | awk '{print $1}')

# 目标解析（与 notify-card.sh 同优先级：thread > chat > Owner p2p）
if [ -z "$THREAD" ] && [ -z "$CHAT" ] && [ -z "$USERTGT" ]; then
  if [ -f "$HUB/tasks/$ID/notify-thread.txt" ]; then
    RAW=$(tr -d '[:space:]' < "$HUB/tasks/$ID/notify-thread.txt")
    if [[ "$RAW" =~ ^om_ ]]; then
      THREAD="$RAW"
    elif [[ "$RAW" =~ ^omt_ ]]; then
      THREAD=$("$HUB/tools/resolve-thread-root.sh" "$RAW" 2>/dev/null || true)
    fi
  fi
  if [ -z "$THREAD" ] && [ -f "$HUB/tasks/$ID/notify-chat.txt" ]; then
    c=$(tr -d '[:space:]' < "$HUB/tasks/$ID/notify-chat.txt")
    [[ "$c" =~ ^oc_[0-9a-f]{16,}$ ]] && CHAT="$c"
  fi
  if [ -z "$THREAD" ] && [ -z "$CHAT" ]; then
    USERTGT=$(head -1 "$HUB/tools/.owner-open-id" 2>/dev/null | tr -d '[:space:]')
    [ -z "$USERTGT" ] && USERTGT=$(grep -o 'ou_[0-9a-f]*' "$HUB/memory/owner.md" 2>/dev/null | head -1)
  fi
fi
if [[ "$THREAD" =~ ^omt_ ]]; then
  THREAD=$("$HUB/tools/resolve-thread-root.sh" "$THREAD" 2>/dev/null || true)
fi

if [ -n "$THREAD" ]; then TKEY="thread:$THREAD"
elif [ -n "$CHAT" ]; then TKEY="chat:$CHAT"
elif [ -n "$USERTGT" ]; then TKEY="p2p:$USERTGT"
else echo "❌ 无可用投递目标（notify-thread.txt / notify-chat.txt / Owner open_id 均无）" >&2; exit 1; fi

IDEM="fk$(printf '%s|%s' "$TKEY" "$sha" | sha256sum | cut -c1-40)"   # 42 chars ≤50（lark uuid 上限）

LEDGER="$HUB/tasks/$ID/sent-files.log"
mkdir -p "$HUB/tasks/$ID"
if [ -f "$LEDGER" ] && grep -qF " $IDEM " "$LEDGER"; then
  echo "⏭ 幂等跳过：同一文件已发送过（台账命中 $IDEM）：$(grep -F " $IDEM " "$LEDGER" | tail -1)"
  exit 0
fi

cd "$fdir" || exit 1
if [ -n "$THREAD" ]; then
  out=$(lark-cli im +messages-reply --message-id "$THREAD" --reply-in-thread --file "$fbase" --as bot --idempotency-key "$IDEM" 2>&1)
  rc=$?
elif [ -n "$CHAT" ]; then
  out=$(lark-cli im +messages-send --chat-id "$CHAT" --file "$fbase" --as bot --idempotency-key "$IDEM" 2>&1)
  rc=$?
else
  out=$(lark-cli im +messages-send --user-id "$USERTGT" --file "$fbase" --as bot --idempotency-key "$IDEM" 2>&1)
  rc=$?
fi
if [ $rc -ne 0 ]; then
  echo "❌ 发送失败（exit $rc）：$out" >&2
  exit 1
fi
echo "[$(date '+%F %T')] | $IDEM | ${sha:0:12} | $fbase | $TKEY | ok" >> "$LEDGER"
echo "$out"
exit 0
