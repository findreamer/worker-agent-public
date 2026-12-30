#!/bin/bash
# dispatch-worker.sh — 后台 Worker 派发脚手架（2026-12-11 自优化）
# 把 rules/dispatch.md 的机械规则内置成检查项，消除手写 runner.sh 的漏步风险：
#   ① 回报 chat 硬核验（chat_id 必填显式给出，禁止后补/猜测）
#   ② 标准包装自动生成（hl_init/hl_run/hl_finish + HL_ADD_DIR）
#   ③ setsid 脱离进程组启动 + ps 自查
#
# 用法（任务书从 stdin 传入，避免引号转义问题）：
#   cat tasks/<ID>/prompt.txt | tools/dispatch-worker.sh \
#     <ID> <slug> <机制描述> <预估分钟> "<人话标题≤20字>" <cwd> \
#     --chat <chat_id|p2p> [--thread <om_|omt_>] [--add-dir 路径1:路径2] [--max-turns N] [--archivist]
#
# 例（群任务）：
#   cat tasks/W-x/prompt.txt | tools/dispatch-worker.sh W-x demo-blog \
#     "headless（后台）" 30 "demo-blog 日志脱敏调研" ~/workspace/demo-blog \
#     --chat oc_xxx --add-dir ~/workspace/demo-blog
#
# 例（话题任务——2026-12-11 修复：私聊/群内话题 ≠ 独立 chat，归属=root 消息）：
#   --chat <话题所在chat_id> --thread <话题root om_（bridge_context.threadId 为 omt_ 亦可，自动解析）>
#   → 心跳+终态卡全部 messages-reply 落进话题流（notify-thread.txt 固化）
#
# 注意：任务卡（task-card.md）与台账行仍由路由层手写——本脚本只管"包装派发"机械环节。

set -euo pipefail

HUB="${HOME}/worker-agent"
ID=""; SLUG=""; MECH=""; EST=""; TITLE=""; CWD=""; CHAT=""
ADD_DIR=""; MAX_TURNS="80"; ARCHIVIST=0; THREAD=""

usage() { sed -n '3,25p' "$0"; exit 2; }

# ── 参数解析 ──
ID="$1"; shift || true
SLUG="$1"; shift
MECH="$1"; shift
EST="$1"; shift
TITLE="$1"; shift
CWD="$1"; shift
while [ $# -gt 0 ]; do
  case "$1" in
    --chat) CHAT="$2"; shift 2 ;;
    --thread) THREAD="$2"; shift 2 ;;
    --add-dir) ADD_DIR="$2"; shift 2 ;;
    --max-turns) MAX_TURNS="$2"; shift 2 ;;
    --archivist) ARCHIVIST=1; shift ;;
    *) echo "❌ 未知参数：$1"; usage ;;
  esac
done

# ── 硬校验（规则内置，2026-12-11）──
[ -n "$ID" ] && [[ "$ID" =~ ^W-[0-9]{8}-[0-9]{2}$ ]] || { echo "❌ ID 缺失或格式不对（应为 W-YYYYMMDD-NN）"; exit 1; }
[ -n "$SLUG" ] || { echo "❌ slug 缺失"; exit 1; }
[ -n "$TITLE" ] || { echo "❌ 人话标题缺失（第 6 参必填，Owner 看得懂的任务一句话）"; exit 1; }
[ -n "$CWD" ] && [ -d "$CWD" ] || { echo "❌ cwd 不存在：$CWD"; exit 1; }

# ⓪ 任务卡预检（2026-12-11 收口：根治"口头派发"）：无卡不派——验收标准没写清 = 没准备好
if [ ! -f "$HUB/tasks/$ID/task-card.md" ]; then
  echo "❌ 任务卡缺失：tasks/$ID/task-card.md —— 先写任务卡（目标/验收标准/文件范围/回报 chat）再派发"
  exit 1
fi

# ⓪½ 任务 ID 唯一性预检（2026-12-14/15 撞号三犯实锤：并行会话复用同号，共用任务目录互相覆盖
# task-card/prompt/heartbeat/result.json）：目录里存在上一次派发的痕迹 = 已占用。
# 确需同 ID 重派（同任务修复重发）：touch tasks/<ID>/id-reuse.ok 显式确认后放行，禁止静默覆盖。
if [ ! -f "$HUB/tasks/$ID/id-reuse.ok" ]; then
  _occupied=0
  for _f in runner.sh heartbeat.log hl.status hl.done result.json HANDOFF.md notify-chat.txt notify-thread.txt; do
    [ -e "$HUB/tasks/$ID/$_f" ] && { _occupied=1; break; }
  done
  if [ "$_occupied" = "1" ]; then
    echo "❌ 任务 ID $ID 已被占用（tasks/$ID/ 存在历史派发痕迹）——查台账最新行取新号（当日最大序号+1）"
    echo "   确需同 ID 重派：touch tasks/$ID/id-reuse.ok 后重试"
    exit 1
  fi
fi

# ① 回报 chat 硬核验：不显式给出 → 拒绝启动（宁可停下来问 Owner，不猜）
if [ -z "$CHAT" ]; then
  echo "❌ 回报 chat 未指定（--chat <chat_id|p2p>）"
  echo "   回报 chat 硬核验：群/话题任务必须给真实派发来源 chat_id（凭 chat-list 实查或 Owner 确认）；"
  echo "   p2p 任务显式传 --chat p2p。禁止拿『同项目』推断会话、禁止私聊兜底群任务。"
  exit 1
fi

# chat_id 格式核验（2026-12-11 W-20261211-03 实锤：「PENDING-…」占位文本被写入 notify-chat.txt
# 当真实 chat_id 推送 → 卡片+降级全失败还空烧 4 分钟重试链。非 oc_ 格式当场拒绝，宁可停下问 Owner 不猜）
if [ "$CHAT" != "p2p" ] && ! [[ "$CHAT" =~ ^oc_[0-9a-f]{16,}$ ]]; then
  echo "❌ --chat 不是合法 chat_id（应形如 oc_xxx；chat_id 未实查时先向 Owner 要真实值，禁止写占位文本）"
  exit 1
fi

mkdir -p "$HUB/tasks/$ID"
PROMPT="$HUB/tasks/$ID/prompt.txt"
cat > "$PROMPT"
[ -s "$PROMPT" ] || { echo "❌ 任务书为空（stdin 未传内容）"; exit 1; }

# chat 路由落盘（p2p 不写文件 → headless-lib 默认私聊 Owner）
if [ "$CHAT" != "p2p" ]; then
  printf '%s\n' "$CHAT" > "$HUB/tasks/$ID/notify-chat.txt"
  CHAT_NOTE="回报=群 $CHAT（notify-chat.txt 已写）"
else
  CHAT_NOTE="回报=p2p 私聊 Owner"
fi

# 话题路由落盘（2026-12-11 修复，W-20261211-05 实锤）：话题任务的心跳+终态卡须落进话题流。
# 话题 root = om_（messages-reply 直用）或 omt_（bridge_context.threadId 原始格式，消费端自动解析）。
# 格式防线：非 om_/omt_ 当场拒收——占位文本曾被当 chat_id 推送空烧重试链（W-20261211-03 实锤的同型防线）
if [ -n "$THREAD" ]; then
  if [[ "$THREAD" =~ ^omt?_[0-9a-z]+$ ]]; then
    # 派发时即解析话题 root 落盘：lark-cli --message-id 与部分消费端仅收 om_（omt_ 直传报 invalid message ID，2026-12-21 W-20261221-01/06 实锤）
    SEND_TARGET="$THREAD"
    if [[ "$THREAD" =~ ^omt_ ]]; then
      # 2026-12-29 收口：解析下沉 tools/resolve-thread-root.sh（API user → API bot → bridge 日志反查兜底）
      RESOLVED=$("$HUB/tools/resolve-thread-root.sh" "$THREAD" 2>/dev/null || true)
      if [ -n "$RESOLVED" ]; then SEND_TARGET="$RESOLVED"; fi
    fi
    printf '%s\n' "$SEND_TARGET" > "$HUB/tasks/$ID/notify-thread.txt"
    CHAT_NOTE="回报=话题 $THREAD（root=$SEND_TARGET 已落 notify-thread.txt，推送落话题流）"
  else
    echo "❌ --thread 非法（应形如 om_xxx 或 omt_xxx 的话题 root 消息 id，从 bridge_context.threadId 取）"
    exit 1
  fi
fi

# ── ①.5 标准回报段自动追加（W-20261214-03；修 W-02 时序倒置实锤）──
# 三件套＋执行纪律追加到任务书尾部：审阅文档先送达（时序红线）/ HANDOFF 首行 VERDICT / HANDOFF 五段 / 执行纪律（needs_input 停表、长命令后台轮询）。
# 另：任务书头部（hl_run 任务书首行）——若含"重 build 前端仓"特征，派发方须按 rules/dispatch.md 派发前校验 #5 放大预估与 max-turns。
# 根治"规范只在 rules/ 里、任务书没传达给 Worker"——每次派发 Worker 都必然收到，不依赖路由层手工记得。
OWNER_ID=$(head -1 "$HUB/tools/.owner-open-id" 2>/dev/null | tr -d '[:space:]')
[ -n "$OWNER_ID" ] || OWNER_ID=$(grep -o 'ou_[0-9a-f]*' "$HUB/memory/owner.md" 2>/dev/null | head -1)
# 2026-12-29：文件投递走幂等包装 tools/send-file.sh（自读 notify-thread/notify-chat 路由 + --idempotency-key + 台账）
FILE_SEND_CMD="bash $HUB/tools/send-file.sh $ID <文档相对路径>"

cat >> "$PROMPT" <<EOS

---

## 标准回报规范（派发包装自动追加——四条硬性要求，缺一即产出缺陷）

**① 审阅文档先送达、终态卡后推（时序红线）**：产物含审阅文档/方案/报告/SPEC/设计文档类文件时，调 hl_finish 之前必须先把文件送达回报会话（把 <文档相对路径> 换成实际文件；相对当前 cwd 或绝对路径均可）——统一走幂等包装（自动读本任务话题/群路由 + 服务端 --idempotency-key + sent-files.log 台账，重复执行安全）：
  $FILE_SEND_CMD
送达成功后才允许 hl_finish 推终态卡——Owner 感知终点是文档在手，不是状态卡。送达失败不得静默跳过，必须写进 HANDOFF 遗留问题。**同一文档只发送一次（幂等红线，2026-12-14 Owner 实锤：重复发送两份结果文件）**——要重试就重跑上面同一条命令（wrapper 台账命中会自动跳过，不会重复发）。

**② HANDOFF.md 首行 = 机读判定**：第一行原样输出 \`VERDICT: PASS\` 或 \`VERDICT: CHANGES\`（首行无 VERDICT = 产出缺陷）。

**③ HANDOFF.md 五段结构**（缺段 = 产出缺陷）：
  1. 人话标题——本任务一句话，不看上下文能懂
  2. 结果——结论先行：做了什么、成没成
  3. 产物路径——逐个列全
  4. 验证摘要——跑了什么命令/fixture、结果如何
  5. 遗留问题——待决策项写「⚠️ 待决策」+ 我的推荐 + 一句话理由；没有就写「无」

**④ 执行纪律（2026-12-24 三条防卡死实锤，W-20261222-01/11 类任务）**：
  1. 等待 Owner 输入/凭证/拍板的阶段——**立即转 needs_input 收敛本轮并停表**（进度文件记「等待 Owner」，状态卡写清在等什么），禁止空烧 turn 原地等；
  2. build/安装/全量测试类长命令一律**后台跑＋\`sleep 60\` 轮询**推进度文件，禁止高频探测空烧 turn；
  3. 长命令失败先读日志定位再重试，盲目整跑重试＝空烧。
EOS

[ -n "$ADD_DIR" ] && ADD_ARGS="export HL_ADD_DIR=\"$ADD_DIR\"" || ADD_ARGS=""

# ── ② 生成标准 runner ──
RUNNER="$HUB/tasks/$ID/runner.sh"
cat > "$RUNNER" <<EOS
#!/bin/bash
# 由 tools/dispatch-worker.sh 生成（$(date '+%F %T')）；规则内置：chat 硬核验 / setsid / 标准包装
# 继承 bridge 注入环境（LARK_CHANNEL/LARKSUITE_CLI_CONFIG_DIR）；禁止 unset
source "\$HOME/worker-agent/tools/headless-lib.sh"

$ADD_ARGS

hl_init "$ID" "$SLUG" "$MECH" "$EST" "$TITLE"
hl_run "\$(cat "\$HOME/worker-agent/tasks/$ID/prompt.txt")" "$MAX_TURNS" "$CWD"
hl_finish "$TITLE"
EOS
chmod +x "$RUNNER"

# ── ③ setsid 脱离进程组启动 + 双核验（进程 + 心跳；回执全部来自真实输出）──
setsid nohup "$RUNNER" >/dev/null 2>&1 & disown
sleep 1

echo "✅ 已派发 $ID ｜ 项目 $SLUG ｜ 机制 $MECH ｜ 档位预估 ${EST}min ｜ $CHAT_NOTE"
echo "   prompt=$PROMPT  runner=$RUNNER"
echo "   进程核验："
if pgrep -af "$RUNNER" | sed 's/^/     /'; then
  sleep 3
  HB="$HUB/tasks/$ID/heartbeat.log"
  if [ -f "$HB" ] && grep -q '启动｜' "$HB"; then
    echo "   心跳核验：✅ $(tail -1 "$HB")"
  else
    echo "   ⚠️ 心跳未落盘（hl_init 可能未执行）——立即人工排查 runner.sh"
  fi
  # ④ 双身份探针（12-17 承诺，2026-12-22 补装）：记录推送双身份可用性进心跳；值域实测=ready；探测失败不阻塞派发
  (
    PROBE=$(lark-cli auth status 2>/dev/null | python3 -c 'import json,sys;raw=sys.stdin.read();d=json.loads(raw[raw.find("{"):]);i=d.get("identities",{});print("bot=%s user=%s"%(i.get("bot",{}).get("status","?"),i.get("user",{}).get("status","?")))' 2>/dev/null || echo "probe-failed")
    echo "[$(date '+%F %T')] identity-probe: $PROBE" >> "$HB"
  ) || true
else
  echo "❌ 进程未存活，请检查 runner.sh 手动执行排查"
  exit 1
fi
echo "   台账行模板（贴入 TASKS.md）："
echo "   | $ID | $(date +%F) | $SLUG | （目标一句话） | （档位） | $MECH | running | tasks/$ID/ |"
