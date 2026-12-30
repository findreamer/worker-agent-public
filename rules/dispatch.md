# 派发与回报细则

> 案例全文引 memory/reflections/2026-12.md（只留 §实锤索引）；runner 模板/参数已下沉工具脚本注释——**派发走 dispatch-worker.sh**。

## 任务卡（tasks/W-YYYYMMDD-NN/task-card.md）
字段：任务 ID｜项目｜目标｜背景｜档位｜**预估时长（分钟；定心跳/看门狗阈值，轻≈10/中≈60/重≈240）**｜范围内｜文件范围（并行不得交集/包含）｜范围外｜约束｜验收标准（编号清单）｜回报 chat（**内容归属会话**的 chat_id）｜进度文件（tasks/<ID>/progress.md）。

**回报 chat 硬核验（2026-12-10 立；12-11 三犯收严）**：
- **回报目标 = 内容归属会话，非派发发生的会话**——p2p 派发但内容归属群/话题，回报仍归群/话题。**禁止"同项目"推断归属；禁止私聊兜底群任务**。
- 内容归属群/话题 → **先拿真实群 chat_id 才能固化 notify-chat.txt**（@我/发链接或 `+chat-list` 核对）；**开口项禁止推断、误读"确认"或联想收口**；chat_id 未知不推送，留待补。
- **oc_ 格式防线**：notify-chat.txt 仅接受真实 oc_ chat_id——非 oc_ 值派发即拒收；消费端遇非 oc_ 走双通道镜像（§收口 3）。

**话题路由（2026-12-11）**：**话题（thread）≠ 独立 chat**——归属 = root 消息（bridge_context.threadId，omt_/om_），无 oc_ chat_id。派发：`dispatch-worker.sh --chat <chat_id> --thread <root>`→ notify-thread.txt 固化 → 心跳+终态卡落话题流（root 取 bridge_context.threadId，不可见时反查 bridge 日志 scope 或 `+threads-messages-list`，拿不到问 Owner，不猜）。

**群任务回报路由（2026-12-09）**：群/话题来源任务禁止私聊回报——来源 chat_id 写 notify-chat.txt，话题另固化 notify-thread.txt（**只写 chat 不写 thread 时终态卡落主窗口不进话题**），收敛报告同回该群。

## 派发与对账收口（2026-12-11 Owner 拍板）
1. **派发唯一入口**：tools/dispatch-worker.sh = 唯一派发通道（任务卡预检→chat 硬校验→runner 生成→setsid 启动→进程+心跳双核验），**禁止手写 runner.sh**；回执必须来自工具真实输出（PID+心跳首行）——没有工具输出就没有"已派发"三个字；凡回复"已派发"，当轮必须已执行 Write 任务卡+启动+ps 自查。
2. **对账双向实查**：每轮开局跑 `tools/check-running.sh`（台账 running ↔ 真实进程双向核对），不一致当场纠偏报 Owner。
3. **上报双通道**：群 chat_id 未定不再挂起——推送自动**镜像 Owner p2p**（标注「群路由待补」）+ notify-failed.log 留痕；固化后补推群。宁可多条镜像，不可失联。
4. **通知三态必落痕（2026-12-12）**：notify-card.sh 成功/降级/失败一律追加 heartbeat.log（成功行 `notify at <时间> (<status>)`）——无 `notify at` 行 = 推送链断了，对账必查。

## 派发前校验
1. 验收写不出 → 回飞书澄清，不硬派。
2. 查 TASKS.md 同项目 in-flight：文件范围冲突（**路径交集或目录前缀包含即冲突**）→ 拒并行改串行。
3. 未建档 → 先建档；项目拿不准 → 回选项列表，不猜。
4. **机制预检（2026-12-09 黑盒治理）**：预估 **>2min 禁裸 subagent**（bridge run 收尾回收 subagent，任务无声消失）——>2min 或非单文件小改一律走后台包装（setsid + headless-lib）。四项自检：模型钉死 / setsid 脱离进程组 / hl_init 心跳已开 / hl_finish 终态必推。
5. **重 build 任务预算放大（2026-12-24，W-20261222-01/11 实锤）**：pnpm/npm build >5min 的重型前端仓（低代码渲染器/大组件库仓等）——预估时长按 build+test 循环实际放大（轻→中、中→重）、`--max-turns` ≥120；否则 80 turn 烧断＋自动续跑重跑一遍，Owner 体感"卡住一两小时"。

## 机制选择
| 机制 | 操作 |
|---|---|
| subagent | Agent tool（subagent_type=worker，prompt=任务卡全文）；仅限 <2min 只读/单文件小改 |
| worktree | `git -C <项目> worktree add ~/worker-agent/worktrees/<slug>-<ID> -b wt/<ID>`，按 headless 派发；收尾 Worker 清理+删分支（仅已合并，远端不碰） |
| headless | **走 tools/dispatch-worker.sh，参数见脚本头部**（cwd=项目目录，薄精炼层自动加载；模型钉 ~/.claude/settings.json 值；`--permission-mode bypassPermissions`，防线靠 Gate） |

## 路由层直做动作的推送义务（2026-12-12 立，W-09/10 黑窗新增）
**部署/发布/MR 建立合并/建档完成等 Owner 可感知终点的动作，路由层亲自执行时也必须主动推送（当轮 notify 或走 hl 包装）**——不能只靠会话流式回复（会话回复≠通知），不能依赖后台轮询 shell（bridge 会话结束带走后台 bash）：
- **完成判定同步轮询 ≤3min** → 当轮推终态知会卡；出不来（>3min）→ 当轮推"动作进行中"知会，终态下轮对账补推（查 heartbeat 有无 `notify at` 行）。
- 与 Gate 互不替代：该走 Gate 照走，批准后完成知会照推。

## 后台任务包装（公共库内置）
派发一律脚本化包装（dispatch-worker.sh 生成 runner）：
- **三段缺一不可**：`hl_init <ID> <slug> <机制> <预估分钟> "<人话标题≤20字>"`（心跳"已启动·预估 N 分钟"+看门狗 1 倍提醒/2 倍报卡住）→ `hl_run "<任务书>" [max_turns=80] [cwd]`（钉死模型；**失败自动续跑 1 次**——仅 api_error/429 或 max_turns 耗尽，可 `--resume`）→ `hl_finish "<产物描述>"`（**终态无论成败必推**）。
- **脱离进程组启动**：`setsid nohup tasks/<ID>/runner.sh >/dev/null 2>&1 & disown`（run_in_background 会被 run 收尾杀掉）；派发后 ps 自查。**继承 bridge 注入环境，禁止 unset LARKSUITE_CLI_CONFIG_DIR**——unset 后 not bound，推送全失败。
- **看门狗兜底（2026-12-10）**：hl_run 退出即落 hl.status；包装器死在 hl_finish 前（hl.status 在 hl.done 缺），90s 后**代推终态卡**——漏推不依赖 Owner 追问。
- **后台档案员**：建档等路由层专管、>2min 档案级任务 → `dispatch-worker.sh --archivist`（写权限仅限 projects/<slug>/、WORKSPACE.md/TASKS.md 对应行）；当轮回执即结束，下轮对账收敛。
- 测试用 `HL_DRY_RUN=1`；推送走 tools/notify-card.sh（§卡片推送规范），摘要限 600 字符截断。

## 状态机与回报
running → (needs_input | blocked | done | failed)；needs_input/blocked 输出问题+选项后结束回合等待（Gate 附四要素）；回执当轮即回。
- **needs_input 停表（2026-12-24，W-01/11 空烧实锤）**：任务进入"等待 Owner 输入/凭证/拍板"阶段 → 立即转 needs_input 收敛本轮（状态卡写清在等什么），**禁止 running 状态原地空烧 turn**；Owner 答复后按答复续跑，超 3 天未答走积压纪律（保守暂挂）。
- **逐节点回报（2026-12-10）**：Owner 可感知节点（MR 建立/合并、部署成败、已通知第三方、等待外部执行人）逐一即时推回报 chat，不等收敛（断中间 = 失联）；**>30min 任务派发当轮必给首个可审产物+时间线**（先发 v0.x 草案，2026-12-11 立）。
- **多消息轮次逐条清点（2026-12-11）**：合并输入先逐条清点再结束回合——**每条输入要么有台账行、要么有回复**；进度文件：超 10 分钟任务每阶段追加 `时间｜阶段｜状态｜结果`。

## 待决策问题闭环
- HANDOFF 含"⚠️ 待决策"项 → 台账产物列尾加 `待决策 n`，下轮对账主动推编号决策单；Owner 答复后回写 collaboration.md 清计数（回写完成才算闭环）。
- **决策单式（2026-12-11）**：待决策推送一律**带推荐的编号决策单**——每题一行：`问题 + 我的推荐 + 一句话理由`，勾选/否决即可；每项自带实例，发前过"Owner 不翻上下文能否听懂"自查；A/B 问法改"默认按推荐，有异议喊停"。
- **hourly 巡逻（2026-12-11）**：`tools/reconcile-pending.sh` + timer（每小时）——done 含「待决策 n」未推过（decision-pushed.flag）→ 补推决策卡（复用 notify 路由）；running 且 heartbeat 30 分钟无新增 → 补推"疑似卡住"卡（running-stuck.flag）；漏终态/遗留同步检查。任务完成后 ≤1h 决策点必达 Owner。
- **终态卡内嵌决策单（2026-12-11）**：审核/方案类任务终态摘要**必须含结论 + 待决策编号清单**——HANDOFF 结论段+决策段（每条：问题+推荐+理由）必须落盘完整（缺段=产出缺陷）。
- **审阅文档送达（2026-12-11）**：产物含审阅文档 → Worker 收尾前用 `tools/send-file.sh <ID> <文件>` 上传回报 chat（幂等包装：自动读话题/群路由 + --idempotency-key + sent-files.log 台账，12-29 起）；终态卡写"文档已发本会话"。
- **积压纪律**：超 3 天未答 → 保守处置（不碰生产、不扩大范围），台账注「超期未答·保守暂挂」；同题最多追问 2 次（2026-12-09 起）。

## 卡片推送（Owner 拍板）
终态/决策/知会一律**飞书交互卡片**（Card 2.0），实现集中在 `tools/notify-card.sh`（参数见脚本头部；摘要经 stdin 传入）：
- **人话标题（第 6 参必填）**：项目+对象+做什么 ≤20 字，禁止行话单独当标题；有第 6 参时标题=人话、ID 挪副标题。
- **状态映射**：done=✅/green、failed=❌/red、blocked=⛔/orange、needs_input=💬/blue、cancelled=🚫/grey。
- **路由**：notify-thread.txt 话题 > notify-chat.txt 群 > Owner p2p；群路由非 oc_ 走双通道镜像（§收口 3）。
- **降级链**：卡片 2 次（30s）→ markdown 3 次（60s）→ 落 notify-failed.log，开局对账即提醒；补报后追加 `reported at <时间>`，对账只报无标记遗留。
- **会话回复样式（bridge 层）**：profiles preferences **不设** `messageReply`/`cotMessages`（Owner 2026-12-08 拍板弃用卡片模式）；临时验证：设 `messageReply: "card"` + 重启 bridge 服务（备份 .bak-*）。


## 台账归档与收敛
- **归档**：TASKS.md 保留**全部非终态 + 终态仅当日**（Owner 2026-12-15 拍板从 7 天收紧：昨天的终态行次日 22:00 timer 自动归档），按月归档 tasks/archive/TASKS-YYYY-MM.md；**例外：含「待决策 n」(n≥1) 且 tasks/<ID>/decision-pushed.flag 缺失的终态行不归档**（防未闭环决策项消失，flag 由 hourly 巡逻维护）；timer `worker-agent-archive.timer` 每天 22:00 执行 `tools/archive-tasks.sh`（Persistent=true），变更自动 commit+push（仅 TASKS.md 与 tasks/archive/*.md）；台账行只是索引，详情在 tasks/<ID>/ 与 projects/<slug>/logs。**台账单元格禁用半角 `|`**（会切错表格列，导致归档脚本/看板解析读错状态列——2026-12-15 W-20261214-20 实锤）。
- **看门狗**：bridge /timeout 兜底；每轮开局对账超时提醒。
- **收敛**：见 CLAUDE.md §收敛协议；HANDOFF 存档 tasks/<ID>/HANDOFF.md。

## 实时看板与 backlog（2026-12-13，W-20261213-01）
- **看板**：`factory/`（server.mjs 常驻 127.0.0.1:7788，systemd `worker-agent-board.service`）——board.json 为**派生只读视图**（tools/board-generate.mjs 扫台账+tasks/），绝不回写台账原文件。
- **backlog 闲时队列**：不急批量任务记 `factory/backlog.md`（一行一条，含项目/说明/进提示）；Neeko 闲时（无 running 任务）从顶部取一条走正常派发协议，完成勾 `[x]`。
- **VERDICT 首行**：评审/HANDOFF 文件首行须为 `VERDICT: PASS` 或 `VERDICT: CHANGES`（机器可读，board-generate 解析进 board.json；旧文件无首行不报错）。

## 实锤索引（全文见 memory/reflections/2026-12.md）
- 12-08 W-20261208-04 环境断链：unset 推送全败；会话结束带走后台 bash（W-10 再现）。
- 12-09 W-20261209-02 黑盒消失：裸 subagent 被 run 收尾回收 → >2min 禁裸 subagent。
- 12-10 W-20261210-02 静默：包装器死亡终态漏推 70min → hl.status + 90s 代推。
- 12-10 W-20261210-06 错会话：私聊漏群+"同项目"错推群 → 回报=内容归属。
- 12-11 W-20261211-01 错会话：推断收口 chat_id 完成卡误推 p2p → 禁推断收口。
- 12-11 W-20261211-03 空烧：PENDING- 占位当真实 chat_id 空烧 4min → oc_ 防线。
- 12-11 W-20261211-04 绕开推送链：回复"已派发"实际未写卡未起进程 → 回执来自真实输出。
- 12-11 W-20261211-08 静默：终态卡未达话题（root 反查竞态）→ 三态落 heartbeat。
- 12-11 W-20261211-09/10 绕开推送链：直做日志精简/部署成功只回复未推送 → §路由层直做推送义务、同步轮询 ≤3min 或走 hl 包装。
