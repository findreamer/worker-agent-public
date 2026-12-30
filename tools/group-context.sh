#!/bin/bash
# group-context.sh — 群上下文快照（Owner 工作模式标配：拉到群里 → 先读上下文再干活）
# 用法: tools/group-context.sh <chat_id> [thread_id] [消息条数=30]
# 输出: 群信息（名称/类型/成员概况）+ 话题或整群最近消息 markdown 摘要
#
# 身份策略: user（im:message.group_msg:get_as_user 已授权）。
# 通道（2026-12-15）: 消息历史统一走 raw API `lark-cli api GET /open-apis/im/v1/messages`——
#   + 快捷命令（+chat-messages-list / +threads-messages-list）被 CLI 静态 scope 预检卡死：
#   强制要求 im:message.reactions:read（应用未开通该权限、--no-reactions 不豁免预检、
#   提示中的 1.0.101 更新在 npm 源不存在——1.0.100 实测三条绕行路全断）。
#   raw 通道无客户端预检，服务端只认已有 scope（im:message / im:message:readonly）。
#   条数 >50 按接口单页上限取 50；发送者名字尽量从成员表映射，查不到回退 id 尾号。

CHAT_ID="$1"
THREAD_ID="$2"
COUNT="${3:-30}"
[ -z "$CHAT_ID" ] && { echo "用法: $0 <chat_id> [thread_id] [消息条数]" >&2; exit 2; }
PAGE=$(( COUNT > 50 ? 50 : COUNT ))

echo "## 群信息"
chat_json=$(lark-cli im chats get --chat-id "$CHAT_ID" --as user 2>&1)
if echo "$chat_json" | grep -q '"ok": true'; then
  echo "$chat_json" | python3 -c '
import json, sys
d = json.load(sys.stdin).get("data", {})
name = d.get("name") or "（未命名）"
mode = d.get("chat_mode") or "?"
ctype = d.get("chat_type") or "?"
uc = d.get("user_count", "?")
bc = d.get("bot_count", "?")
print("- 群名：" + name)
print("- 类型：" + str(mode) + " / " + str(ctype) + "｜成员：user_count=" + str(uc) + " bot_count=" + str(bc))
desc = d.get("description") or ""
if desc:
    print("- 描述：" + desc[:200])
' 2>/dev/null || echo "$chat_json" | head -20
else
  echo "- ⚠️ 群信息拉取失败：$(echo "$chat_json" | grep -o '"message": "[^"]*"' | head -1)"
fi

echo
echo "## 最近消息"

if [ -n "$THREAD_ID" ]; then
  ctype="thread"; cid="$THREAD_ID"; sort="ByCreateTimeAsc"
else
  ctype="chat"; cid="$CHAT_ID"; sort="ByCreateTimeDesc"
fi

msg_out=$(lark-cli api GET "/open-apis/im/v1/messages" \
  --params "{\"container_id_type\":\"$ctype\",\"container_id\":\"$cid\",\"page_size\":$PAGE,\"sort_type\":\"$sort\"}" \
  --as user 2>&1)

if echo "$msg_out" | grep -q '"ok": false'; then
  err_msg=$(echo "$msg_out" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("error",{}).get("message","未知错误"))' 2>/dev/null)
  echo "- ⚠️ 消息历史拉取失败：${err_msg:-未知错误}"
  echo "- 降级：先依据群名与当前 @ 消息作答；需要历史时请 Owner/群成员补一句语境，不硬猜"
  exit 0
fi

# id→名映射（成员表首页；成员调用失败不阻塞，名字回退 id 尾号）
members_json=$(lark-cli im +chat-members-list --chat-id "$CHAT_ID" --as user --format json 2>/dev/null)

if [ -n "$THREAD_ID" ]; then
  echo "$msg_out" | MEMBERS_JSON="$members_json" python3 -c '
import json, sys, os, datetime

def j(s):
    s = s[s.find("{"):]  # CLI 可能先打进度行，从首个 { 开始解析
    try: return json.loads(s)
    except Exception: return {}

items = (j(sys.stdin.read()).get("data") or {}).get("items") or []

id2name = {}
mem = j(os.environ.get("MEMBERS_JSON", "")).get("data") or {}
for bucket in ("users", "bots"):
    for m in mem.get(bucket) or []:
        mid = m.get("open_id") or m.get("member_id") or m.get("id") or m.get("user_id")
        nm = m.get("name") or m.get("member_name")
        if mid and nm: id2name[mid] = nm

def sender_name(item):
    sid = (item.get("sender") or {}).get("id") or "?"
    return id2name.get(sid) or ("…" + sid[-6:])

def content_of(item):
    mt = item.get("msg_type") or "?"
    body = item.get("body") or {}
    c = j(body.get("content") or "{}")
    mentions = {m.get("key"): m.get("name") for m in item.get("mentions") or [] if m.get("key")}
    if mt == "text":
        s = c.get("text", "")
        for k, nm in mentions.items(): s = s.replace(k, "@" + str(nm))
        return s
    if mt == "post":
        parts = [c.get("title") or ""]
        for line in c.get("content") or []:
            for node in line or []:
                tag = node.get("tag")
                if tag in ("text", "a"): parts.append(node.get("text") or node.get("content") or "")
                elif tag == "at": parts.append("@" + str(node.get("user_name") or ""))
        return " ".join(p for p in parts if p)
    if mt == "file": return "[文件] " + str(c.get("file_name") or "")
    return {"image": "[图片]", "audio": "[语音]", "video": "[视频]", "media": "[视频]",
            "sticker": "[表情包]", "interactive": "[卡片]", "share_chat": "[群名片]",
            "share_user": "[个人名片]", "merge_forward": "[合并转发]", "system": "[系统消息]"}.get(mt, "[" + mt + "]")

for it in items:
    ts = int(it.get("create_time") or 0) / 1000
    t = datetime.datetime.fromtimestamp(ts).strftime("%m-%d %H:%M") if ts else "?"
    line = content_of(it).replace("\n", " ")
    print(f"- [{t}] {sender_name(it)}：{line[:300]}")
if not items:
    print("（话题内暂无消息）")
'
else
  echo "$msg_out" | MEMBERS_JSON="$members_json" python3 -c '
import json, sys, os, datetime

def j(s):
    s = s[s.find("{"):]  # CLI 可能先打进度行，从首个 { 开始解析
    try: return json.loads(s)
    except Exception: return {}

raw = j(sys.stdin.read())
items = (raw.get("data") or {}).get("items") or []

id2name = {}
mem = j(os.environ.get("MEMBERS_JSON", "")).get("data") or {}
for bucket in ("users", "bots"):
    for m in mem.get(bucket) or []:
        mid = m.get("open_id") or m.get("member_id") or m.get("id") or m.get("user_id")
        nm = m.get("name") or m.get("member_name")
        if mid and nm: id2name[mid] = nm

def sender_name(item):
    sid = (item.get("sender") or {}).get("id") or "?"
    return id2name.get(sid) or ("…" + sid[-6:])

def content_of(item):
    mt = item.get("msg_type") or "?"
    body = item.get("body") or {}
    c = j(body.get("content") or "{}")
    mentions = {m.get("key"): m.get("name") for m in item.get("mentions") or [] if m.get("key")}
    if mt == "text":
        s = c.get("text", "")
        for k, nm in mentions.items(): s = s.replace(k, "@" + str(nm))
        return s
    if mt == "post":
        parts = [c.get("title") or ""]
        for line in c.get("content") or []:
            for node in line or []:
                tag = node.get("tag")
                if tag in ("text", "a"): parts.append(node.get("text") or node.get("content") or "")
                elif tag == "at": parts.append("@" + str(node.get("user_name") or ""))
        return " ".join(p for p in parts if p)
    if mt == "file": return "[文件] " + str(c.get("file_name") or "")
    return {"image": "[图片]", "audio": "[语音]", "video": "[视频]", "media": "[视频]",
            "sticker": "[表情包]", "interactive": "[卡片]", "share_chat": "[群名片]",
            "share_user": "[个人名片]", "merge_forward": "[合并转发]", "system": "[系统消息]"}.get(mt, "[" + mt + "]")

for it in reversed(items):  # API 返回新→旧；展示按旧→新，最新消息在最下方
    ts = int(it.get("create_time") or 0) / 1000
    t = datetime.datetime.fromtimestamp(ts).strftime("%m-%d %H:%M") if ts else "?"
    line = content_of(it).replace("\n", " ")
    print(f"- [{t}] {sender_name(it)}：{line[:300]}")
if not items:
    print("（最近暂无消息）")
'
fi
