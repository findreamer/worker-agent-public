# 台账 → board.json 渐进迁移计划

> v1.0（2026-12-14，W-20261214-02）｜方向 Owner 已拍板 [O] 2026-12-13：台账最终全量迁移 board.json。
> **总原则：渐进、可回滚、单阶段单变量**——每阶段只动一个变量，任何一步出问题退回上一阶段，全程不丢任务状态。

## 一页摘要
- **现状**：TASKS.md = 唯一状态源（路由层手写 markdown 表格，8 列）；board.json = 派生只读视图（tools/board-generate.mjs 扫 TASKS.md + tasks/<ID>/ 实况，红线「绝不回写」）；server.mjs（127.0.0.1:7788）读请求超 10s 即重算回写 + 每 180s 定时重算。看板 12-13 上线（W-20261213-01）。
- **目标终态**：board.json 升唯一状态源（路由层结构化写入）；TASKS.md 由反向生成器降级为人肉可读的只读归档视图；5 个台账依赖脚本 + CLAUDE.md 开局动作全部改读 board.json；22:00 归档链平移到 board 快照。
- **路径**：四阶段——P0 观察（12-14~16）→ P1 双写（12-17~18）→ P2 切源（12-19~20）→ P3 工具链切换+退役（12-21~25）。
- **每阶段 Go/No-Go 全部可机检**（board-diff 日志零偏差/零告警、反向生成零 diff、切换后 24h 零误报）；唯一主观项 = Owner 认可，判定权在 Owner。
- **当前位置**：**P0 第 1 天**（12-14）。W-20261214-01 正在跑（看板 UI 重构 + 待收敛判定修正），其完成是 P0 观察质量的前置。
- **最大三件风险**（详见风险清单）：会话断链恢复依赖台账、archive-tasks 的 git 自动归档链平移、Owner 人肉翻 TASKS.md 的习惯。

## 排期总表
| 阶段 | 日期 | 单变量（本阶段唯一改动） | Go/No-Go 判据（机检形态） | 回滚方式 |
|---|---|---|---|---|
| P0 稳定观察 | 12-14 ~ 12-16 | 新增 tools/board-diff.sh（只加观测，不动任何写入链） | 连续 3 天 diff 日志「0 偏差」＋ Owner 认可（明示） | 删 diff 脚本即回原状 |
| P1 双写 | 12-17 ~ 12-18 | 台账写入后立即显式再生 board.json | 连续 2 天 diff 零告警（非零退出即推卡）〔N=2 待拍板 D1〕 | 收敛协议去掉「再生」一步 |
| P2 切源 | 12-19 ~ 12-20 | 路由层直写 board.json；TASKS.md 反向生成只读视图 | 反向生成连续 2 轮 regenerate 零 diff（逐行稳定） | 写路径切回 TASKS.md 手贴（回到 P1 态） |
| P3 工具链切换 | 12-21 ~ 12-24 | 每天切 1 个脚本/依赖改读 board.json | 每项切后 24h 对账零误报（diff 日志无新增 WARN） | 单脚本 git revert 即回退 |
| 退役 | 12-25 | TASKS.md 冻结历史归档＋归档链平移 board 快照 | Owner 终验收（一句话明示） | 解冻 TASKS.md 回 P3 态 |

排期说明：骨架参考 P3「约 12-20 起」，本计划取 12-21 起——给 P2 反向生成留 1 天稳定观察（P2 是工程量最大阶段，其两件新工具可在 P1 双写期并行开发，不占关键路径）。Owner 可压回。

## 四阶段详情

### Phase 0 稳定观察（12-14 ~ 12-16，3 天）
- **目标**：派生视图在真实使用中证明「扫描台账无误」，建立每日偏差记录，让 Go 判据有数据可查。
- **涉及文件**：新增 `tools/board-diff.sh`（唯一新增物）；`tools/reconcile-daily.sh` 加检查项 5 调用 diff 并把结果写入 daily-brief（改动属路由层后续执行，本计划只定方案）。
- **风险**：看板自身缺陷干扰观察（待收敛判定已在 W-20261214-01 修）→ 缺陷修复期间该日不计入「连续 3 天」，顺延而非作废。
- **回滚**：diff 脚本纯只读，删除即回到 12-13 状态，零残留。
- **Go/No-Go**：机检=12-14/15/16 三份 `factory/diff-YYYY-MM-DD.log` 均含 `偏差 0`（对比口径：台账行集合 ↔ cards 非归档集合；逐卡 status；产物列「待决策 n>0」↔ stage=pending_close）；主观项=Owner 认可（飞书/口头一句「看板可以」）。**两项都过才进 P1。**

### Phase 1 双写（12-17 ~ 12-18，2 天〔N 待拍板〕）
- **目标**：验证「写台账 → 再生看板」链路稳定，养成路由层每次写台账后立即再生的新习惯；diff 从记录升级为告警。
- **涉及文件**：`CLAUDE.md` §收敛协议（加「写 TASKS.md 后立即 `node tools/board-generate.mjs`」一步）；`tools/board-diff.sh` 升级（非零退出 + notify-card 推 Owner）；`tools/board-write.mjs` + `tools/tasks-render.mjs`（P2 工具，本阶段**并行开发+测试目录验证，不上运行链**）。
- **风险**：路由层忘记再生 → board.json 落后 → diff 告警暴露（这正是本阶段目的：把「忘」变成可见告警而非静默漂移）；server.mjs 180s 自动重算与手动再生并发写同一文件 → 短窗口内容竞态（缓解：board-generate 写入用 tmp+rename 原子写，现实现未做，列入 P1 实现项）。
- **回滚**：收敛协议去掉「立即再生」一步即回 P0 态；期间无任何数据格式变更。
- **Go/No-Go**：连续 2 天 diff 零告警（`diff-*.log` 无 WARN 行、无告警卡推送记录）→ 进 P2；期间 P2 两工具需在测试目录跑通冒烟（add-card/set-status/regenerate 全链）。

### Phase 2 切源（12-19 ~ 12-20）
- **目标**：board.json 成为唯一状态源：路由层经 `tools/board-write.mjs` 结构化写入（add-card / set-status / set-deliverable，含终态时间戳）；`tools/tasks-render.mjs` 反向生成 TASKS.md，降级为只读人肉视图（表格形态不变，8 列照旧）。
- **涉及文件**：`tools/board-write.mjs`（上线上）；`tools/tasks-render.mjs`（上线上）；**`factory/server.mjs` 前置改造（关键）**：现 refresh() 无条件从 TASKS.md 派生回写 board.json——切源后会把路由层手写内容覆盖回派生态，必须改为「GET /board.json 只读文件透传，不重算」（富化字段 stale/heartbeat 等改为响应时从 tasks/<ID>/ 实况合成，不落盘回写）；`CLAUDE.md`「状态源是 TASKS.md」表述改 board.json；`rules/dispatch.md` 收敛协议表述同步。
- **风险**：① markdown 产物列的自由文本（长描述/粗体/待决策标记）结构化后放哪 → board-write 的卡片 schema 需保留 deliverable 原文整列（diff 与反向生成都按它渲染），schema 定稿属 D2 待拍板；② server 改造是本阶段最大单点——改错看板直接断供（缓解：改造当天 curl 冒烟 4 路由 + systemd 重启验证，改坏即 git revert server.mjs 回 P1 态）；③ JSON 损坏（半写/手改出错）→ board-write 原子写 + 损坏时降级读 TASKS.md 只读视图兜底（P2 后 TASKS.md 仍在每轮反向生成，天然是热备）。
- **回滚**：路由层写路径切回 TASKS.md 手贴 + board.json 重新纯派生（即 P1 态）；TASKS.md 反向生成停跑。
- **Go/No-Go**：反向生成连续 2 轮 regenerate 零 diff（12-19 当日 + 12-20 各一轮，`git diff --exit-code TASKS.md` 语义）；check-running 输出与 P1 同日基线完全一致（切源不改对账结果）。

### Phase 3 工具链切换＋退役（12-21 ~ 12-25）
- **目标**：5 个台账依赖 + CLAUDE.md 开局动作逐个改读 board.json，每天一个、切后观察 24h；最后 TASKS.md 冻结、归档链平移。
- **涉及文件与切换顺序（逐日单变量）**：
  | 日 | 切换对象 | 改造点 |
  |---|---|---|
  | 12-21 | `tools/check-running.sh` + CLAUDE.md 开局动作 1 | running IDs 改 `jq '.cards[]|select(.status=="running")'`（摆脱 grep 列序脆弱性）；开局先 regenerate 保新鲜；「状态源」表述改 board.json |
  | 12-22 | `tools/reconcile-pending.sh` | done 卡片待决策扫描改 jq 读 deliverable 字段；running 心跳巡逻改读 cards[].heartbeat |
  | 12-23 | `tools/reconcile-daily.sh` | running/待决策积压统计改 jq；daily-brief 口径不变 |
  | 12-24 | `tools/archive-tasks.sh` + `tools/dispatch-worker.sh` | 归档改：终态>7 天卡片切 `factory/board-archive/YYYY-MM.json` 月快照，git add 路径平移（TASKS.md→board 快照），commit+push 链形态不变；dispatch 尾部台账行模板改为提示执行 board-write add（是否直接内置落卡=D4 待拍板） |
  | 12-25 | 退役冻结 | TASKS.md 头部加「已冻结·只读历史归档（截至 2026-12-XX）」标记停止反向生成；改由 board.json + 月度快照承担历史检索 |
- **风险**：脚本切换引入对账误报 → 每项切后 24h 内 diff 日志无新增 WARN 才切下一个；jq 依赖（本机已装，切前 `command -v jq` 预检）；systemd timer 环境（3 个 timer 均无 bridge 变量）切后首晚人工核对 timer 日志一遍。
- **回滚**：单脚本 git revert（每项切换独立 commit）；退役冻结可解冻（反向生成器重跑即恢复视图）。
- **Go/No-Go**：各切换项 24h 零误报；12-25 退役前 Owner 终验收（看板连续一周使用 + 一句明示认可）；`tools/notify-card.sh` **零台账耦合**（只读 tasks/<ID>/notify-{chat,thread}.txt），本阶段无需改动，天然平移。

## 风险清单（三必答＋附加）
- **R1 会话断链恢复依赖台账（必答）**：CLAUDE.md 明文「状态源是 TASKS.md…会话断了，靠台账恢复」，开局动作 1-4 全从 TASKS.md 出发。迁移后恢复能力必须等价：P3 切换前先跑「开局对账等价性验证」——同一时刻新旧两套开局动作（读 TASKS.md vs 读 board.json）输出逐行 diff 为空才算过。结构性收益：jq 按字段取值比 markdown 表格 grep（列序敏感、列内空格容错靠正则）更稳。兜底：board.json 损坏时降级读 TASKS.md 只读视图（P2 起每轮反向生成 = 热备）。
- **R2 archive-tasks 的 git 自动归档链平移（必答）**：现链=python 解析表格→月度归档 md→`git add TASKS.md tasks/archive`→commit+push（timer 22:00，Persistent）。平移=同一条链换数据源与路径：board.json 终态卡片→`factory/board-archive/YYYY-MM.json`→git add 快照→commit+push，**链路形态、触发时点、RETENTION=7 天语义全不变**。注意：board.json 本体含 generatedAt 时间戳，每次重算都变——**归档 commit 只 add 快照文件、不 add board.json**（board.json 是否进 .gitignore = D3 待拍板）。
- **R3 Owner 人肉翻 TASKS.md 的可读性习惯（必答）**：P2 反向生成器保 TASKS.md 表格形态逐列照旧、每轮更新——Owner 翻台账习惯零破坏；看板 UI（dashboard.html）同步提供浏览入口。若 Owner 后期认可看板可完全替代，反向生成可降频为「按需」＝D5 待拍板，退役阶段再定。
- **R4 并发写覆盖**：server.mjs 180s 定时重算 vs 路由层手写 board.json——P2 的 server 前置改造是硬门槛（不做则手写内容必被覆盖）；board-write/board-generate 全部原子写（tmp+rename）。
- **R5 双轨期间的认知分裂**：P1-P3 期间「谁是状态源」在规则、脚本、CLAUDE.md 三处表述不同步 → 每阶段切换 commit 必须捆绑对应规则文本修改（列在涉及文件清单），不允许代码先行规则滞后。

## 待拍板清单（非既定事实，路由层/Owner 定）
- **D1** P1 双写期 N=2 天（12-17~18）是否足够｜推荐 2 天：双写变量单一，2 天足以暴露习惯性漏再生。
- **D2** board.json 手写层 schema：是否拆「状态层（手写）+富化层（server 响应时合成）」两文件，还是单文件＋字段级写保护｜推荐单文件先跑（board.json 内手写字段与派生字段命名分区），拆文件留给真有冲突再加。
- **D3** board.json 进不进 git（generatedAt 时间戳造成每次 diff 噪音）｜推荐进 .gitignore 只管快照（快照含稳定历史，board.json 活文件不入库）。
- **D4** dispatch-worker.sh 是否直接内置 board-write 落卡（替代现在「贴台账行模板靠人贴」）｜推荐内置：根治「说了没贴」，但属派发链行为变更，需 Owner 批准。
- **D5** TASKS.md 冻结形态：原位加冻结标记只读，还是改名 TASKS-archive.md｜推荐原位冻结（链接/引用零断链）。

## 附：当前依赖盘点（迁移面）
读 TASKS.md 的脚本 5 个：check-running.sh / reconcile-pending.sh / reconcile-daily.sh / archive-tasks.sh / dispatch-worker.sh（仅尾部模板输出）；CLAUDE.md 开局动作 1-4；rules/dispatch.md §台账归档等规则文本。notify-card.sh 零耦合。3 个 systemd timer：pending（hourly）/reconcile（21:30）/archive（22:00）——触发链不变，只换脚本内部数据源。
