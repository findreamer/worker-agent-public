#!/bin/bash
# headless-lib.sh — 后台任务公共库（source 使用；规范见 rules/dispatch.md §后台任务的包装）
# 治理三大黑盒：启动无音、失败无音、超时无音。
#
# 用法（tasks/<ID>/runner.sh）：
#   #!/bin/bash
#   source "$HOME/worker-agent/tools/headless-lib.sh"
#   hl_init <ID> <slug> <机制> <预估分钟> "<人话标题（≤20字）>"
#   hl_run "<任务书 prompt>" [max_turns] [cwd]
#   hl_finish "<产物描述>"
#
# 可选环境变量：
#   HL_MODEL      模型（默认读 tools/.worker-model，再读 ~/.claude/settings.json 的 model，最后落 YOUR-WORKER-MODEL 占位——请配置 tools/.worker-model，见 README 快速上手）
#   HL_ADD_DIR    额外授权目录（--add-dir，多个用冒号分隔；默认加 hub）
#   HL_DRY_RUN=1  只打印不实际推送（测试用）

HUB="${HOME}/worker-agent"

# ── 内部工具 ─────────────────────────────────────────────

hl_ts() { date '+%F %T'; }

hl_tail_progress() {
  local f="$HUB/tasks/$HL_ID/progress.md"
  [ -f "$f" ] && tail -1 "$f" | cut -c1-120 || echo "（无进度文件）"
}

# 回报目标路由：notify-chat.txt 群路由 → 否则私聊 Owner（与 notify-card.sh 一致）
# 话题路由（2026-12-11）：notify-thread.txt 存话题 root message id（om_/omt_）→ 推送走
# messages-reply --reply-in-thread 落进话题流。话题 ≠ 独立 chat，私聊/群内话题靠 root 消息定位。
hl_resolve_target() {
  if [ -f "$HUB/tasks/$HL_ID/notify-chat.txt" ]; then
    HL_TARGET_CHAT=$(tr -d '[:space:]' < "$HUB/tasks/$HL_ID/notify-chat.txt")
  else
    HL_TARGET_CHAT=""
  fi
  # chat_id 格式防线（2026-12-11 W-20261211-03 实锤）：占位文本被当真实 chat_id → 推送必败。
  # 非 oc_ 格式 = chat_id 待补 → 推送整体挂起（不烧重试、不私聊兜底群任务），拿到后补推
  HL_TARGET_HOLD=0
  if [ -n "$HL_TARGET_CHAT" ] && ! [[ "$HL_TARGET_CHAT" =~ ^oc_[0-9a-f]{16,}$ ]]; then
    echo "[$(hl_ts)] 回报路由无效：notify-chat.txt 非真实 chat_id → 推送挂起待补" >> "$HUB/tasks/$HL_ID/heartbeat.log"
    HL_TARGET_CHAT=""
    HL_TARGET_HOLD=1
  fi
  # 话题 root 解析：om_ 直用；omt_ 反查话题 root 消息（threads-messages-list）
  HL_TARGET_THREAD=""
  if [ -f "$HUB/tasks/$HL_ID/notify-thread.txt" ]; then
    local raw_thread
    raw_thread=$(tr -d '[:space:]' < "$HUB/tasks/$HL_ID/notify-thread.txt")
    if [[ "$raw_thread" =~ ^om_[0-9a-z]+$ ]]; then
      HL_TARGET_THREAD="$raw_thread"
    elif [[ "$raw_thread" =~ ^omt_[0-9a-z]+$ ]]; then
      # 2026-12-29：解析下沉 tools/resolve-thread-root.sh（API user→bot→bridge 日志反查）
      # 原 +threads-messages-list 被 bot 身份 230027 拒（应用无历史读 scope）——永远解析失败
      HL_TARGET_THREAD=$("$HUB/tools/resolve-thread-root.sh" "$raw_thread" 2>/dev/null || true)
    fi
    [ -n "${HL_TARGET_THREAD:-}" ] || { echo "[$(hl_ts)] notify-thread.txt 非法或解析失败（$raw_thread）→ 忽略，走 chat 路由" >> "$HUB/tasks/$HL_ID/heartbeat.log"; HL_TARGET_THREAD=""; }
  fi
  # 双机适配（2026-12-21）：机器本地 .owner-open-id 优先（open_id 应用维度，两机 bot 不同）
  HL_OWNER=$(head -1 "$HUB/tools/.owner-open-id" 2>/dev/null | tr -d '[:space:]')
  [ -z "$HL_OWNER" ] && HL_OWNER=$(grep -o 'ou_[0-9a-f]*' "$HUB/memory/owner.md" | head -1)
}

hl_send_args() {
  if [ -n "$HL_TARGET_CHAT" ]; then
    printf '%s\n' --chat-id "$HL_TARGET_CHAT"
  else
    printf '%s\n' --user-id "$HL_OWNER"
  fi
}

# 轻量文本推送（心跳/告警用；终态推送仍走 notify-card.sh）
# 话题路由优先：有话题 root → messages-reply 落进话题；否则 messages-send 到 chat/Owner
hl_push_text() {
  local text="$1"
  # 话题内任务：心跳/告警直接回复进话题（2026-12-11 修复——此前推 Owner p2p，话题黑窗）
  if [ -n "${HL_TARGET_THREAD:-}" ]; then
    if [ "${HL_DRY_RUN:-0}" = "1" ]; then
      echo "[DRY-RUN thread reply] $text" >&2
      return 0
    fi
    local i
    for i in 1 2; do
      lark-cli im +messages-reply --message-id "$HL_TARGET_THREAD" --reply-in-thread --text "$text" --as bot >/dev/null 2>&1 \
        && { echo "[$(hl_ts)] 已推送话题（reply-in-thread）｜$text" >> "$HUB/tasks/$HL_ID/heartbeat.log"; return 0; }
      sleep 10
    done
    echo "[$(hl_ts)] 话题推送失败：$text" >> "$HUB/tasks/$HL_ID/heartbeat.log"
    return 1
  fi
  # 2026-12-11 Owner 拍板双通道：群 chat_id 待补 → 镜像推 Owner（标注「群路由待补」），不再静默挂起黑窗
  if [ "${HL_TARGET_HOLD:-0}" = "1" ]; then
    if [ -n "${HL_OWNER:-}" ]; then
      if [ "${HL_DRY_RUN:-0}" = "1" ]; then
        echo "[DRY-RUN mirror push] $text" >&2
        return 0
      fi
      local i
      for i in 1 2; do
        lark-cli im +messages-send --user-id "$HL_OWNER" --text "⏳[群路由待补·镜像] $text" --as bot >/dev/null 2>&1 && { echo "[$(hl_ts)] 已镜像推送 Owner（群路由待补）｜$text" >> "$HUB/tasks/$HL_ID/heartbeat.log"; return 0; }
        sleep 10
      done
      echo "[$(hl_ts)] 镜像推送失败：$text" >> "$HUB/tasks/$HL_ID/heartbeat.log"
      return 1
    fi
    echo "[$(hl_ts)] 心跳未推：群路由待补且 owner.md 无 open_id｜$text" >> "$HUB/tasks/$HL_ID/heartbeat.log"
    return 1
  fi
  if [ "${HL_DRY_RUN:-0}" = "1" ]; then
    echo "[DRY-RUN push] $text" >&2
    return 0
  fi
  local args
  mapfile -t args < <(hl_send_args)
  local i
  for i in 1 2; do
    lark-cli im +messages-send "${args[@]}" --text "$text" --as bot >/dev/null 2>&1 && return 0
    sleep 10
  done
  echo "[$(hl_ts)] 心跳推送失败：$text" >> "$HUB/tasks/$HL_ID/heartbeat.log"
  return 1
}

# 从 result.json 判定状态：输出 done|failed + 诊断信息行
# 判定纪律（2026-12-09 实锤）：unrecognized_model 是 stderr 警告非致命；只看 is_error/terminal_reason
hl_detect() {
  local result_file="$1"
  python3 - "$result_file" <<'PYEOF'
import json, sys
path = sys.argv[1]
status, reason, session, result_text = "failed", "无输出/无法解析", "", ""
try:
    lines = [l for l in open(path) if l.lstrip().startswith('{"duration')]
    r = json.loads(lines[-1]) if lines else {}
    if not r:
        # 兜底：整个文件可能就是一个 JSON 对象
        r = json.load(open(path))
    is_error = r.get('is_error')
    subtype = r.get('subtype')
    reason = (r.get('terminal_reason') or subtype or ('is_error' if is_error else 'ok'))
    session = r.get('session_id') or ''
    result_text = r.get('result') or ''
    if (not is_error) and subtype in (None, 'success'):
        status = 'done'
except Exception as e:
    reason = f'解析异常: {e}'
print(status)
print(reason)
print(session)
PYEOF
}

hl_extract_result() {
  local result_file="$1"
  python3 - "$result_file" <<'PYEOF'
import json, sys
path = sys.argv[1]
try:
    lines = [l for l in open(path) if l.lstrip().startswith('{"duration')]
    r = json.loads(lines[-1]) if lines else {}
    t = r.get('result') or ''
    i = t.find('HANDOFF')
    print((t[i:] if i >= 0 else t[-600:])[:600])
except Exception:
    print('')
PYEOF
}

# 超时看门狗：预估到点提醒 1 次，2 倍预估再提醒 1 次，见到终态标记即退出
# 兜底职责（2026-12-10）：claude 已退出（hl.status 在）而 hl.done 未写 = 包装器死在
# hl_finish 前 → 宽限 90s 后代推终态卡，不再报误导性的"仍在运行"（W-20261210-02 实锤）
hl_watchdog() {
  local est_min="$1" warned1=0 warned2=0 elapsed
  local donefile="$HUB/tasks/$HL_ID/hl.done"
  local statusfile="$HUB/tasks/$HL_ID/hl.status"
  while true; do
    sleep 60
    [ -f "$donefile" ] && return 0
    if [ -f "$statusfile" ]; then
      sleep 90   # 宽限：hl_finish 首行即写 hl.done，正常路径毫秒级；仅包装器死亡才走到这
      [ -f "$donefile" ] && return 0
      local st reason
      st=$(grep '^status=' "$statusfile" | cut -d= -f2-)
      reason=$(grep '^reason=' "$statusfile" | cut -d= -f2-)
      echo "[$(hl_ts)] 看门狗兜底｜包装器未跑 hl_finish（hl.status 在而 hl.done 缺）→ 代推终态 status=$st" >> "$HUB/tasks/$HL_ID/heartbeat.log"
      if [ "${HL_DRY_RUN:-0}" = "1" ]; then
        echo "[DRY-RUN fallback] status=$st reason=$reason" >&2
      else
        printf '%s' "⚠️ 包装器提前退出，终态由看门狗代推（reason=${reason:-未知}）——路由层下轮对账复验产物后再收敛。｜进度末行：$(hl_tail_progress)" \
          | "$HUB/tools/notify-card.sh" "$HL_ID" "${st:-failed}" "$HL_SLUG" "$HL_MECH" "tasks/$HL_ID/" "$HL_TITLE"
      fi
      touch "$donefile"
      return 0
    fi
    elapsed=$(( $(date +%s) - HL_START_TS ))
    if [ "$warned1" -eq 0 ] && [ "$elapsed" -ge $((est_min * 60)) ]; then
      warned1=1
      hl_push_text "⏳ $HL_ID 已超预估 ${est_min} 分钟（仍在运行）｜${HL_TITLE}｜进度末行：$(hl_tail_progress)"
    fi
    if [ "$warned2" -eq 0 ] && [ "$elapsed" -ge $((est_min * 120)) ]; then
      warned2=1
      hl_push_text "🚨 $HL_ID 已运行 $((elapsed / 60)) 分钟（2 倍预估），疑似卡住｜${HL_TITLE}｜进度末行：$(hl_tail_progress)｜回复我一句即可排查"
      return 0
    fi
  done
}

# 备用模型候选（2026-12-29 backlog）：HL_MODEL_FALLBACK > 本地/仓库备选配置 > 本机另一档 pin > 内建默认
# 返回与当前模型不同的第一个候选；无可选则输出空
hl_pick_fallback_model() {
  local cur="$1" c
  for c in "${HL_MODEL_FALLBACK:-}" \
           "$(head -1 "$HUB/tools/.worker-model-fallback.local" 2>/dev/null | tr -d '[:space:]')" \
           "$(head -1 "$HUB/tools/.worker-model-fallback" 2>/dev/null | tr -d '[:space:]')" \
           "$(head -1 "$HUB/tools/.worker-model.local" 2>/dev/null | tr -d '[:space:]')" \
           "$(head -1 "$HUB/tools/.worker-model" 2>/dev/null | tr -d '[:space:]')"; do
    [ -n "$c" ] && [ "$c" != "$cur" ] && { echo "$c"; return 0; }
  done
  return 0
}

# ── 对外接口 ─────────────────────────────────────────────

# hl_init <ID> <slug> <机制> <预估分钟> "<人话标题>"
hl_init() {
  HL_ID="$1"; HL_SLUG="$2"; HL_MECH="$3"; HL_EST_MIN="${4:-10}"; HL_TITLE="$5"
  HL_START_TS=$(date +%s)
  [ -z "$HL_ID" ] || [ -z "$HL_TITLE" ] && { echo "[headless-lib] hl_init 参数不全（ID/标题必填）" >&2; return 1; }

  mkdir -p "$HUB/tasks/$HL_ID"
  rm -f "$HUB/tasks/$HL_ID/hl.done" "$HUB/tasks/$HL_ID/hl.status"
  echo "[$(hl_ts)] 启动｜机制=$HL_MECH｜预估=${HL_EST_MIN}min" >> "$HUB/tasks/$HL_ID/heartbeat.log"

  hl_resolve_target
  [ -z "$HL_OWNER" ] && echo "[headless-lib] 警告：owner.md 无 open_id，心跳将无法推送" >&2

  hl_push_text "▶️ $HL_ID 已启动｜${HL_TITLE}｜预估 ${HL_EST_MIN} 分钟内｜完成或失败都会主动推送，超时会提醒"

  # 看门狗脱离当前 shell 存活到终态
  ( hl_watchdog "$HL_EST_MIN" ) >/dev/null 2>&1 &
}

# hl_run "<任务书>" [max_turns=80] [cwd=当前目录]
hl_run() {
  local prompt="$1" max_turns="${2:-80}" workdir="${3:-$PWD}"
  local result="$HUB/tasks/$HL_ID/result.json"
  local retry="$HUB/tasks/$HL_ID/result-retry.json"

  [ -z "$HL_ID" ] && { echo "[headless-lib] 请先调用 hl_init" >&2; return 1; }
  local model="${HL_MODEL:-}"
  # Worker 模型 pin 优先（2026-12-16）：主会话切旗舰（settings.json /model）时，Worker 仍钉 flash 不跟随涨价
  # 双机适配（2026-12-21）：.worker-model.local 机器本地优先（gitignore）——两机 MaaS 模型命名可能不同
  if [ -z "$model" ] && [ -f "$HUB/tools/.worker-model.local" ]; then
    model=$(head -1 "$HUB/tools/.worker-model.local" 2>/dev/null)
  fi
  if [ -z "$model" ] && [ -f "$HUB/tools/.worker-model" ]; then
    model=$(head -1 "$HUB/tools/.worker-model" 2>/dev/null)
  fi
  if [ -z "$model" ] && [ -f "$HOME/.claude/settings.json" ]; then
    model=$(python3 -c "import json;print(json.load(open('$HOME/.claude/settings.json')).get('model') or '')" 2>/dev/null)
  fi
  # 公开版：不再内置硬编码默认模型——请配置 tools/.worker-model（一行 model-id，见 README 快速上手）
  [ -z "$model" ] && model='YOUR-WORKER-MODEL'

  local add_dir="${HL_ADD_DIR:-$HUB}"
  local add_args=()
  local d
  IFS=':' read -ra dirs <<< "$add_dir"
  for d in "${dirs[@]}"; do [ -n "$d" ] && add_args+=(--add-dir "$d"); done

  echo "[$(hl_ts)] 首跑｜模型=$model｜max_turns=$max_turns｜cwd=$workdir" >> "$HUB/tasks/$HL_ID/heartbeat.log"
  ( cd "$workdir" && claude -p "$prompt" \
      --model "$model" \
      --permission-mode bypassPermissions \
      "${add_args[@]}" \
      --output-format json \
      --max-turns "$max_turns" > "$result" 2>&1 )

  local detect st reason session
  detect=$(hl_detect "$result")
  st=$(echo "$detect" | sed -n 1p); reason=$(echo "$detect" | sed -n 2p); session=$(echo "$detect" | sed -n 3p)
  echo "[$(hl_ts)] 首跑结束｜status=$st｜reason=$reason｜session=${session:-无}" >> "$HUB/tasks/$HL_ID/heartbeat.log"

  # 自动续跑一次：仅上游中断（api_error/429）或 max_turns 耗尽；不做无限重试
  # 值域实测（2026-12-22 实锤）：claude -p 终态 reason 吐 "max_turns"——旧比较值 error_max_turns 永不命中，自动续跑从未生效（W-09/W-01 两次 failed 无续跑行佐证）
  # 2026-12-29（backlog）：api_error 首败自动换备用模型重试（12-28 W-20261228-01/02 首派模型两次 api_error 秒败，同模型续跑白费）
  if [ "$st" != "done" ] && { [ "$reason" = "api_error" ] || [ "$reason" = "max_turns" ] || [ "$reason" = "error_max_turns" ] || [ "$reason" = "api_error_rate_limit" ]; }; then
    local retry_turns=$((max_turns * 2))
    case "$reason" in max_turns|error_max_turns) ;; *) retry_turns=$max_turns ;; esac
    local retry_model="$model" retry_session="$session"
    if [ "$reason" = "api_error" ] || [ "$reason" = "api_error_rate_limit" ]; then
      local alt
      alt=$(hl_pick_fallback_model "$model")
      if [ -n "$alt" ] && [ "$alt" != "$model" ]; then
        retry_model="$alt"; retry_session=""
        echo "[$(hl_ts)] api_error 换备用模型重试｜$model → $alt" >> "$HUB/tasks/$HL_ID/heartbeat.log"
      fi
    fi
    hl_push_text "⚠️ $HL_ID 首跑中断（$reason），自动续跑 1 次（无需你操作）"
    echo "[$(hl_ts)] 自动续跑｜reason=$reason｜model=$retry_model｜session=${retry_session:-无}" >> "$HUB/tasks/$HL_ID/heartbeat.log"
    sleep 30
    if [ -n "$retry_session" ]; then
      ( cd "$workdir" && claude -p "继续完成未完成的任务（上次因 $reason 中断；如实报告结果，完成后输出 HANDOFF）" \
          --resume "$retry_session" \
          --model "$retry_model" \
          --permission-mode bypassPermissions \
          "${add_args[@]}" \
          --output-format json \
          --max-turns "$retry_turns" > "$retry" 2>&1 )
    else
      ( cd "$workdir" && claude -p "$prompt" \
          --model "$retry_model" \
          --permission-mode bypassPermissions \
          "${add_args[@]}" \
          --output-format json \
          --max-turns "$retry_turns" > "$retry" 2>&1 )
    fi
    detect=$(hl_detect "$retry")
    st=$(echo "$detect" | sed -n 1p); reason=$(echo "$detect" | sed -n 2p)
    echo "[$(hl_ts)] 续跑结束｜status=$st｜reason=$reason" >> "$HUB/tasks/$HL_ID/heartbeat.log"
    [ -f "$retry" ] && result="$retry"
  fi

  HL_STATUS="$st"
  HL_REASON="$reason"
  HL_RESULT_FILE="$result"
  [ "$st" = "done" ] || HL_STATUS="failed"

  # claude 已退出即落盘 hl.status（W-20261210-02 实锤修复）：正常路径 runner 随即调
  # hl_finish 写 hl.done；若 runner 在此之前提前死亡，看门狗据 hl.status 兜底代推终态
  {
    echo "status=$HL_STATUS"
    echo "reason=${reason:-ok}"
    echo "result=$result"
  } > "$HUB/tasks/$HL_ID/hl.status"
}

# hl_finish "<产物描述>" ["补充摘要（可选，优先于 result 提取）"]
hl_finish() {
  local artifact="$1" extra="${2:-}"
  [ -z "$HL_ID" ] && { echo "[headless-lib] 请先调用 hl_init" >&2; return 1; }

  touch "$HUB/tasks/$HL_ID/hl.done"   # 关掉看门狗
  local summary
  if [ -n "$extra" ]; then
    summary="$extra"
  elif [ -n "$HL_RESULT_FILE" ] && [ -f "$HL_RESULT_FILE" ]; then
    summary=$(hl_extract_result "$HL_RESULT_FILE")
  fi
  [ -z "$summary" ] && summary="（无摘要输出，详见 tasks/$HL_ID/result.json 与 heartbeat.log）"

  local status="${HL_STATUS:-failed}"
  if [ "$status" = "failed" ]; then
    summary="失败原因：${HL_REASON:-未知}（已按规则自动续跑 1 次仍失败）

$summary"
  fi

  echo "[$(hl_ts)] 终态｜status=$status｜reason=${HL_REASON:-ok}｜终态推送开始" >> "$HUB/tasks/$HL_ID/heartbeat.log"
  echo "[$(hl_ts)]｜包装器｜$status｜进程结束（reason=${HL_REASON:-ok}），终态推送由包装器负责" >> "$HUB/tasks/$HL_ID/progress.md" 2>/dev/null

  if [ "${HL_DRY_RUN:-0}" = "1" ]; then
    echo "[DRY-RUN finish] status=$status summary=$(echo "$summary" | head -c 200)" >&2
    return 0
  fi
  printf '%s' "$summary" | "$HUB/tools/notify-card.sh" "$HL_ID" "$status" "$HL_SLUG" "$HL_MECH" "$artifact" "$HL_TITLE"
}