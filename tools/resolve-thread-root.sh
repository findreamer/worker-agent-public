#!/bin/bash
# resolve-thread-root.sh — 话题 root 解析（omt_ → om_），2026-12-29 立（backlog：omt_ 固化失效根治）
# 用法: tools/resolve-thread-root.sh <om_xxx|omt_xxx>  → stdout 输出 om_ 消息 id；失败 stderr 原因 + exit 1
# 通道（按序）：①API user ②API bot ③bridge 日志反查（threadId→msgId/replyTo；2026-12-28 W-20261214-11 实锤兜底成功）
command -v lark-cli >/dev/null 2>&1 || {
  _nb="$(ls -t "$HOME"/.config/nvm/versions/node/*/bin/lark-cli 2>/dev/null | head -1)"
  [ -x "${_nb:-}" ] && export PATH="$(dirname "$_nb"):$PATH"
}
T="${1:-}"
if [[ "$T" =~ ^om_[0-9a-z]+$ ]]; then echo "$T"; exit 0; fi
if ! [[ "$T" =~ ^omt_[0-9a-z]+$ ]]; then
  echo "resolve-thread-root: 入参非法（应为 om_/omt_）：$T" >&2; exit 1
fi

last_err=""
for identity in user bot; do
  out=$(lark-cli api GET "/open-apis/im/v1/messages" \
    --params "{\"container_id_type\":\"thread\",\"container_id\":\"$T\",\"page_size\":10,\"sort_type\":\"ByCreateTimeAsc\"}" \
    --as "$identity" 2>&1 || true)
  resolved=$(printf '%s' "$out" | python3 -c "
import json,sys
raw=sys.stdin.read()
try: d=json.loads(raw[raw.find('{'):])
except Exception: print(''); sys.exit()
if not d.get('ok'): print(''); sys.exit()
items=(d.get('data') or {}).get('items') or []
print(items[0].get('message_id','') if items else '')" 2>/dev/null)
  if [ -n "$resolved" ] && [[ "$resolved" =~ ^om_[0-9a-z]+$ ]]; then echo "$resolved"; exit 0; fi
  e=$(printf '%s' "$out" | python3 -c "
import json,sys
raw=sys.stdin.read()
try: d=json.loads(raw[raw.find('{'):])
except Exception: sys.exit()
er=d.get('error') or {}
print((er.get('message') or '')[:80])" 2>/dev/null)
  last_err="$last_err $identity=${e:-unknown}"
done

# ③ bridge 日志反查（~/.lark-channel/profiles/*/logs/bridge-*.jsonl）：threadId 命中行取 replyTo/msgId
for f in $(ls -t "$HOME"/.lark-channel/profiles/*/logs/bridge-*.jsonl 2>/dev/null | head -5); do
  om=$(grep -F "\"$T\"" "$f" 2>/dev/null | python3 -c "
import sys, json
for line in sys.stdin:
    try: d=json.loads(line)
    except Exception: continue
    for k in ('replyTo','msgId','_msgId'):
        v=d.get(k) or ''
        if isinstance(v,str) and v.startswith('om_'):
            print(v); raise SystemExit
" 2>/dev/null)
  if [ -n "$om" ] && [[ "$om" =~ ^om_[0-9a-z]+$ ]]; then echo "$om"; exit 0; fi
done

echo "thread root 解析双身份失败（$T）：$last_err ｜ bridge 日志反查未命中" >&2
exit 1
