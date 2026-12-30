#!/bin/bash
# switch-model.sh — 飞书口令切换 Neeko 主会话模型（2026-12-16，Owner 需求：技术探讨换旗舰）
# 用法: tools/switch-model.sh [日常|旗舰|glm-5.3|flash|kimi|qwen|<model-id>] [--fresh-thread <chatId:threadId>]
#   飞书侧入口：Owner 发「/model <名字>」→ 会话解析后调本脚本（无 bridge 原生命令机制）
#   短名: flash=glm-5.3-flash｜glm-5.3=glm-5.3｜kimi=kimi-k3｜qwen=qwen3.8-max（示例短名，按你的网关 model-id 修改）
#   日常=flash｜旗舰=glm-5.3；完整 model-id（含 / 的写法）直接透传
# 语义: 只切 ~/.claude/settings.json /model（主会话）+ 延迟重启 bridge（5s，等回复流走完）
#   - Worker 不跟随：tools/.worker-model 钉死 flash（headless-lib 优先读 pin），跑活成本不涨
#   - --fresh-thread: 清指定 chatId:threadId 的会话映射强制开新会话（resume 会继承旧模型时用）
#   - 重启自动备份 settings.json → ~/.claude/settings.json.bak-<ts>
set -euo pipefail

DAILY='glm-5.3-flash'
FLAG='glm-5.3'

TARGET="${1:-}"
FRESH_THREAD=""
if [ "${2:-}" = "--fresh-thread" ]; then FRESH_THREAD="${3:-}"; fi

case "$TARGET" in
  日常|flash)       M="$DAILY" ;;
  旗舰|glm-5.3)     M="$FLAG" ;;
  kimi*)            M='kimi-k3' ;;
  qwen*)            M='qwen3.8-max' ;;
  */*)              M="$TARGET" ;;
  *) echo "用法: tools/switch-model.sh [日常|旗舰|glm-5.3|flash|kimi|qwen|<model-id>] [--fresh-thread <chatId:threadId>]
注意: opus/sonnet/haiku 别名在 settings 里全被钉到 flash，不支持——用短名或完整 model-id"; exit 1 ;;
esac

TS=$(date +%Y%m%d%H%M%S)
cp "$HOME/.claude/settings.json" "$HOME/.claude/settings.json.bak-$TS"

python3 - "$M" <<'EOF'
import json, sys, os
p = os.path.expanduser("~/.claude/settings.json")
d = json.load(open(p))
d["model"] = sys.argv[1]
json.dump(d, open(p, "w"), ensure_ascii=False, indent=2)
print("settings.json /model →", sys.argv[1])
EOF

if [ -n "$FRESH_THREAD" ]; then
  python3 - "$FRESH_THREAD" <<'EOF'
import json, sys, os
p = os.path.expanduser("~/.lark-channel/profiles/claude/sessions.json")
d = json.load(open(p))
if sys.argv[1] in d:
    d.pop(sys.argv[1])
    json.dump(d, open(p, "w"), ensure_ascii=False, indent=1)
    print("已清会话映射（强制新会话）:", sys.argv[1])
else:
    print("无该会话映射，下一轮本来就是新会话")
EOF
fi

# Worker 模型永远钉 flash：讨论切旗舰，干活不涨价（.worker-model.local 各机机器本地 pin，gitignore）
echo "$DAILY" > "$(cd "$(dirname "$0")" && pwd)/.worker-model.local"

# 延迟重启 bridge（脱离进程组，防本 run 收尾带走重启任务）
# 双机适配（2026-12-21）：Linux 走 systemd user unit；Windows 无 systemctl，走 taskkill+Start-Process 重拉
if command -v systemctl >/dev/null 2>&1; then
  setsid nohup bash -c "sleep 5 && systemctl --user restart lark-channel-bridge.bot.claude.service" >/dev/null 2>&1 & disown
else
  setsid nohup powershell -NoProfile -Command "sleep 5; Get-CimInstance Win32_Process -Filter \"Name='node.exe'\" | Where-Object { \$_.CommandLine -match 'lark-channel-bridge' } | ForEach-Object { Stop-Process -Id \$_.ProcessId -Force }; Start-Sleep 2; Start-Process -FilePath 'lark-channel-bridge.cmd' -ArgumentList 'run','--profile','claude' -WindowStyle Hidden" >/dev/null 2>&1 & disown
fi
echo "已切换 → $M ｜ 5 秒后重启 bridge ｜ 下一轮消息生效（Worker 仍钉 flash）"
