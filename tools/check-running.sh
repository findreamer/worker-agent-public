#!/bin/bash
# check-running.sh — 开局对账工具：台账 running ↔ 真实进程 双向核对（2026-12-11 Owner 拍板收口）
# 根治"说了没做"：台账说在跑但进程不存在（口头派发/进程死亡）、进程在跑但台账没记，一律当场暴露
# 用法: tools/check-running.sh   （只读，不改任何状态；每轮开局对账第一步跑它）
#
# 匹配纪律（2026-12-11 实测教训）：pgrep -f 裸关键字会误伤——查询壳自身/启动器 wrapper 的
# 命令行里含关键字也会命中（假警报）。故锚定进程形态：真实 runner 进程 cmdline 形如
# "/bin/bash <路径>/tasks/<ID>/runner.sh"（脚本名收尾、无附加参数），锚定首尾排除 wrapper。

HUB="${HOME}/worker-agent"
TS=$(date '+%F %T')
echo "═══ 台账 ↔ 进程 双向核对 @ $TS ═══"

# 真实 runner 进程：cmdline 以 bash + tasks/<ID>/runner.sh 结尾（排除 -c wrapper/claude 子进程/查询壳）
is_runner_alive() {
  pgrep -f "^[^ ]*bash +[^ ]*tasks/$1/runner\.sh *$" >/dev/null 2>&1
}

# 正向：台账 running 的任务，进程是否真实存在
# 状态列前缀匹配（2026-12-16 修）：running 后可带全角｜详情（台账单元格禁半角 | 规则），
# 旧写法 ' | running | ' 精确匹配漏掉 " | running｜clone 完成… |" 这类行 → 误报"漏记"
# 2026-12-17 修：末段原 grep -oE 'W-…' 会把描述列提到的他任务 ID（如 W-17-01 行写"W-16-09 续跑"）
# 一并抓进 running 集合 → 对 W-16-09 误报"台账待收敛"。改 sed 只取行首首列 ID。
LEDGER_RUNNING=$(grep -E '^\| W-[0-9]{8}-[0-9]{2} ' "$HUB/TASKS.md" 2>/dev/null | grep -E '\| running[｜| ]' | sed -E 's/^\| (W-[0-9]{8}-[0-9]{2}) .*/\1/' | sort -u)
if [ -z "$LEDGER_RUNNING" ]; then
  echo "台账：无 running 任务"
else
  while read -r id; do
    [ -z "$id" ] && continue
    done_flag="$HUB/tasks/$id/hl.done"
    hb="$HUB/tasks/$id/heartbeat.log"
    hb_tail=$([ -f "$hb" ] && tail -1 "$hb" | cut -c1-90 || echo "（无 heartbeat.log）")
    if is_runner_alive "$id"; then
      pid=$(pgrep -f "^[^ ]*bash +[^ ]*tasks/$id/runner\.sh *$" | head -1)
      if [ -f "$done_flag" ]; then
        echo "[$id] ⚠️ 进程在但 hl.done 已写 → 已到终态待收敛（TASKS.md 仍 running，下轮收敛）｜pid=$pid"
      else
        echo "[$id] ✅ 运行中｜pid=$pid｜心跳末行: $hb_tail"
      fi
    elif [ -f "$done_flag" ]; then
      echo "[$id] ⚠️ 进程已退出、hl.done 在 → 任务已终态，台账待收敛（TASKS.md 仍 running）"
    else
      echo "[$id] ❌ 台账 running 但无进程、无终态标记 → 疑似未派发或进程丢失｜心跳末行: $hb_tail"
    fi
  done <<< "$LEDGER_RUNNING"
fi

# 反向：有真实 runner 进程在跑但台账不是 running（漏记）
PROC_IDS=$(pgrep -f "^[^ ]*bash +[^ ]*tasks/W-[0-9]{8}-[0-9]{2}/runner\.sh *$" 2>/dev/null | while read -r p; do
  ps -p "$p" -o args= 2>/dev/null | grep -oE 'W-[0-9]{8}-[0-9]{2}'
done | sort -u)
for id in $PROC_IDS; do
  echo "$LEDGER_RUNNING" | grep -q "^$id$" || echo "[$id] ⚠️ 有真实进程但台账不是 running → 台账漏记，立即补记"
done

echo "═══ 核对完毕 ═══"
