# worker-agent 数字分身 Hub 设计

> 日期：2026-12-08 ｜ 状态：设计定稿（待用户终审）｜ 依据：宪法 v0.3（worker-agent-prompt.md）+ 先前 AI 编排实践项目的实战经验 + 环境勘察

## 0. 目标与定位

飞书 = 驾驶舱（唯一入口）｜lark-channel-bridge = 信道（已装 v0.7.1，systemd 常驻）｜本地 Claude Code = 引擎（路由 + 执行）。用户在飞书随口说话，消息经 bridge 到路由层（bridge 按需唤起的 Claude Code 会话，cwd 固定于 hub），路由层识别意图、关联项目、装配记忆、选择机制、派发 Worker 执行；任务完成主动推收敛报告回飞书，经验回写项目档案，系统越用越懂用户。

本设计 = 宪法 v0.3 的物理落地方案：hub 仓库结构 + 项目档案体系 + 任务流转协议 + Worker 细则 + bridge 接线。

## 1. 决策记录（全部已拍板）

| # | 决策点 | 结论 |
|---|---|---|
| D1 | hub 形态 | 独立 git 仓库 `~/worker-agent`；项目留在 ~/workspace 与 ~/study 原地，注册表按绝对路径引用 |
| D2 | 记忆架构 | hub 深档案（唯一真相源）+ 项目根薄精炼层 CLAUDE.md（≤100 行，路由层单向生成维护，`.git/info/exclude` 隔离） |
| D3 | 初始注册 | WORKSPACE.md 全量预注册（一行一项目），项目档案懒初始化（首次派任务时建档） |
| D4 | Gate 范围 | 普通 push（feature 分支）免确认；高危动作无条件停机飞书确认（清单见 §9） |
| D5 | 信道对齐（宪法决策点 1） | 已按 bridge README 核对：排队机制 = needs_input 回路；COT 过程消息 = 回执；/timeout = 看门狗；lark-cli = 主动推送通道 |
| D6 | 路由层会话形态（决策点 2） | bridge 架构原生决定：每 chat 按需唤起 + resume 续连 |
| D7 | 经验沉淀时机（决策点 3） | 即时写入 + 机会性蒸馏（日志 >20 条或概述超限时顺手收敛） |
| D8 | worktree 记忆（决策点 4） | 自然消解：worktree 内零记忆文件，任务档案与进度全在 hub，回收零成本 |
| D9 | 记忆单写者（决策点 6） | 接受：路由层是项目档案与薄精炼层的唯一写入者 |
| D10 | 与先前实践项目的关系 | 独立设计不照搬：吸收实战铁律（开工三读、授权纪律、进程红线、收尾清理），机制按本宪法重新设计 |
| D11 | 项目关联 | 注册表含"关联项目"列，跨项目任务装配时扫关联项目 overview |
| D12 | 并行模型 | 并行发生在路由层内部（fan-out）；会话隔离由路由层自动判断并经 lark-cli 创建话题（§8） |

## 2. 总体架构

```
用户（飞书私聊 bot，碎片化自然语言）
   │ 上行：bridge 合并排队，每 chat 独立会话
   ▼
lark-channel-bridge（systemd 常驻，profile=claude）
   │ 按需唤起 claude 进程，cwd = ~/worker-agent
   ▼
路由层 = bridge 唤起的 Claude Code 会话
   │ 自动加载 ~/worker-agent/CLAUDE.md（路由宪法）
   │ ① 每轮开局对账 ② 意图识别 ③ 项目关联 ④ 档案装配 ⑤ 机制选择 ⑥ 派发
   ├─ subagent Worker（Agent tool → .claude/agents/worker.md，可并行多个）
   ├─ worktree Worker（bash git worktree add + claude -p，cwd=worktree）
   ├─ headless Worker（claude -p --output-format json，cwd=项目目录 → 薄精炼层自动加载）
   └─ 闲时队列（cron，后期）
   │ HANDOFF 回流
   ▼
路由层收敛：核对验收 → 更新 TASKS.md → 回写项目档案 → 同步薄精炼层 → 推飞书三栏收敛报告
```

**路由层无常驻进程**：bridge 每条消息唤起新 run，单轮崩溃影响限于当轮，恢复 = 下轮开局台账对账（/timeout 兜底挂死）。

**异步回报物理实现**：

| 宪法要求 | 实现 |
|---|---|
| 回执 | COT 过程消息（简略档），派发动作秒级上卡片 |
| 终态推送 | run 结束 bridge 自动发最终回复；后台任务经 lark-cli im 主动推（§7.3 例外通道） |
| 确认回路 | needs_input → 回合结束 → 用户回复 → bridge 排队续下轮 |
| 看门狗 | bridge /timeout 兜底 + 路由层开局对账超时提醒（附进度文件末行） |

## 3. hub 仓库结构

```
~/worker-agent/
├── CLAUDE.md                    # 路由宪法（薄入口 ≤150 行，@import 装载规则）
├── WORKSPACE.md                 # 项目注册表
├── TASKS.md                     # 任务台账（短期记忆）
├── rules/                       # 规则细则（CLAUDE.md @import）
│   ├── router.md                # 路由协议：意图/关联/装配/机制选择/会话隔离
│   ├── dispatch.md              # 派发纪律 + 异步回报 + 收敛协议
│   └── gate.md                  # 安全红线 + 确认回路 + 授权清单
├── memory/                      # 长期记忆（跨项目层）
│   ├── owner.md                 # Owner 画像：角色/偏好/沟通风格/授权习惯
│   └── insights.md              # 跨项目通用经验：工具坑/环境坑/协作偏好
├── projects/<slug>/             # 项目长期记忆（深档案，懒初始化）
│   ├── overview.md              # ≤300 行概述层
│   ├── details/                 # stack / architecture / collaboration / decisions（+deployment 懒增）
│   └── logs/YYYY-MM.md          # 月度任务流水（中期记忆）
├── tasks/W-YYYYMMDD-NN/         # 短期记忆（task-card.md + progress.md + HANDOFF.md）
├── docs/                        # 宪法 v0.3 原文 + Worker Prompt 定稿 + 本设计文档归档
└── .claude/
    ├── agents/worker.md         # Worker 定义
    └── skills/code-writing/SKILL.md   # 代码编写细则（首建，后续按需增）
```

**记忆层次**：短期 = tasks/W-xxx/ + TASKS.md；中期 = 月度 logs/；长期 = 项目深档案 + memory/；另有 Claude Code auto-memory（hub 会话目录原生累积）作为路由层自适应进化层。

**两张核心表**：

WORKSPACE.md（每项目一行）：
```
| slug | 名称 | 本地路径 | 口语别名 | 关联项目 | 档案 | 一句话速览 |
```

TASKS.md（台账，状态源本体）：
```
| ID | 日期 | 项目 | 目标 | 档位 | 机制 | 状态 | 产物 |
```

## 4. 项目档案体系

### 4.1 懒初始化（首次任务派到未建档项目时）

1. 注册表命中但档案=未建档 → 先建档再派发（不硬派）
2. 代码侧自动采集（只读本地仓库）：技术栈与版本、包管理器、目录结构、核心模块、README、分支模型、最近提交
3. 协作侧问用户（一次性问题清单，needs_input 走飞书）：需求文档链接、测试群、上下游负责人
4. 产出 overview + details + 当月 logs；注册表状态→已建档；发档案摘要请用户纠正
5. 生成薄精炼层（首次）

### 4.2 装配（每次派发前）

读 overview + 按任务类型选读 details（改构建→stack，改模块→architecture，争议→decisions）；跨项目任务扫关联项目 overview；档案与代码冲突以代码为准、任务结束顺带修正。

### 4.3 回写（收 HANDOFF 后即时执行）

logs/YYYY-MM.md 追加（日期/任务/结论/验证/遗留）→ 新决策踩坑入 details/decisions.md、部署知识入 details/deployment.md → overview 仅项目级事实变化才动 → 同步再生薄精炼层 → 注册表刷新最近更新。

### 4.4 压缩（机会性：overview>300 行 / details 单文件>600 行 / 单月 logs>50 条 / 每月例行；路由层回写时自动检测行数触发）

旧月份 logs 归档摘要、详情抽象概述、修复失效链接；decisions.md 只归类不删；关键决策、踩坑记录、工具链信息必须保留。

### 4.5 薄精炼层规则（项目根 CLAUDE.md）

- ≤100 行 = 项目速览（≈20 行）+ 经验索引（`[YYYY-MM-DD][主题] 一句话结论｜来源 W-xxx`）+ 指回 hub 档案指针
- 生成标记：文件头部含"由路由层同步生成"声明；**无此标记的既有 CLAUDE.md 视为用户内容，绝不覆盖**
- 生成时机：建档时首次生成，每次回写时同步再生
- git 隔离：每项目 `.git/info/exclude` 写入（不动 .gitignore、不进提交、工作树零痕迹；`git clean -fdx`/重克隆会清掉——由自愈兜底）
- 冲突保护：建档时 `git ls-files --error-unmatch CLAUDE.md`（exit 0=已跟踪）或已存在无标记 CLAUDE.md → 跳过薄层（避免污染公司仓库/覆盖用户内容），记忆只走注入 + hub
- 自愈：每次装配时发现项目根 CLAUDE.md 缺失或无生成标记 → 从 hub 档案再生

### 4.6 事实纪律

档案区分三类信息并轻量前缀标注：**[V]** 已验证（看了代码/文档）/ **[O]** Owner 口述 / **[G]** 推测——推测必须标；状态类信息 >30 天重新核实再用。

## 5. 任务流转协议

```
意图识别 → 验收先行 → 建档(如需) → 任务卡落盘 → 机制选择 → 派发+回执
→ 执行(状态机) → HANDOFF → 路由收敛 → 三栏报告 → 下一环/结束
```

1. **意图识别**：问答/讨论→直接答；任务→走协议；bridge 斜杠命令→bridge 自理；碎片化消息 bridge 合并 + 路由层拼装（容错语音转写错别字）
2. **验收先行**：验收写不出→回飞书澄清；可自动化验收→路由层终态复验实际运行（不只信 Worker 自述）
3. **任务卡**：宪法第四节模板全字段（含记忆注入/文件范围/档位/进度文件路径）落盘 tasks/W-xxx/task-card.md
4. **机制选择**：

| 任务特征 | 机制 | 物理实现 |
|---|---|---|
| 分钟级、只读/单文件小改 | subagent | Agent tool（worker agent） |
| 同仓库并行 / >30min | worktree | bash git worktree add + claude -p（cwd=worktree） |
| 跨项目 / 小时级 | headless | claude -p --output-format json，cwd=项目目录 |
| 不急批量 | 闲时队列 | cron（后期） |

5. **派发即回执**：COT 卡片显示 `已派发 W-xxx ｜ 机制 ｜ 档位`
6. **状态机**：`running → (needs_input | blocked | done | failed)`；needs_input/blocked 输出问题+选项后结束回合等待，不空转
7. **终态收敛**：收 HANDOFF → 复验 → 更新 TASKS.md → 回写档案（§4.3）→ 存档 → 推三栏收敛报告（✅完成/⚠️待决策/❌卡住 + 产物路径 + 验证摘要）→ 满足条件派下一环
8. **看门狗**：/timeout 兜底 + 路由层每轮开局对账（running 超预估时长即提醒）

## 6. Worker 细则（.claude/agents/worker.md）

frontmatter：`name: worker` ｜ `description: 通用任务执行者` ｜ `tools: '*'`（后续可收权）｜ model 继承。

正文 = **宪法第四节 Worker Prompt v0.2 原文** + 铁律增补：

**开工三读**：① 任务卡全文（含记忆注入）② 项目薄精炼层（cwd 在项目自动加载，否则按注入）③ 续跑任务读进度文件。

**铁律增补**（宪法原 8 条执行纪律之外，先前实战经验吸收）：
- 仓库/分支身份核对：动手前核对本地目录 ↔ git remote ↔ 目标分支三者一致；"最新状态"先 git fetch 再下结论；同名多仓库存疑必问
- git add 只加指定文件，禁止 git add .
- commit 前预检 pre-commit hooks 可运行（跑不通带原因上报，批准后才 --no-verify）
- 进程纪律：只按 PID + /proc/<pid>/cwd 精确停自己启的进程，永不按进程名批量 pkill；主仓常驻 dev 不动
- 收尾清理：自建 worktree/dev server/临时文件，核实"已推送或合入 + 工作区干净"后清；未 push 分支先确认
- 授权纪律：高危一律 needs_input，不接受"上次同意过"推断

HANDOFF 格式 = 宪法第五节固定格式原样。

## 7. 并行与后台

### 7.1 同会话 fan-out

路由层一次可派 N 个 Worker：多 subagent（后台，完成通知回流）+ 多 headless 进程（bash run_in_background）+ 多 worktree。同项目并行编码 = worktree 隔离 + 文件范围不冲突。**文件范围 = 具体文件列表 + 目录前缀；冲突判定 = 路径交集或前缀包含**（A 改 src/components/Button.tsx、B 范围含 src/components/ → 冲突）。路由层派发前查台账 in-flight 任务预检，冲突即拒绝并行改串行并说明；Worker 执行中发现需触碰文件范围之外的文件 → 转 needs_input，不擅自扩权。

### 7.2 多会话场景

默认单会话（主驾驶舱）。开专用会话（话题）的场景：重上下文任务（跑批/全仓扫描）隔离、不同项目线各开一线。多路由会话通过 hub 文件协调（台账对账），不通过彼此；写入纪律：改台账/档案前重读最新、写入小而快。

### 7.3 会话隔离规则（话题自动创建）

触发判断（任一命中即隔离）：档位=重/小时级；全仓扫描跑批巡检类；当前会话上下文水位高；任务主题与主线差异大。

机制：路由层经 `lark-cli im +chat-create --chat-mode topic --name "W-xxx <任务名>" --users <OWNER_OPEN_ID> --as bot` 创建话题聊天（命令已实测核对，话题聊天即独立会话；OWNER_OPEN_ID 见 memory/owner.md）→ 主舱回"已隔离至话题 [链接]"→ 用户在话题 @bot → bridge 起新路由会话 → 新会话开局对账台账，从任务卡+进度文件接手 → 终态报告推话题内，主舱收摘要。任务 ID 全程不变。话题生命周期：以任务 ID 命名，终态报告留在话题内即完成使命；不做自动清理（个人规模），Owner 可自行归档/删除。

### 7.4 后台任务终态通知（宪法"Worker 不联系人类"的例外通道）

后台 headless 任务在用户已锁屏、路由回合已结束时，完成时刻经 `lark-cli im +messages-send --user-id <OWNER_OPEN_ID> --markdown <HANDOFF 摘要> --as bot` 主动推一条固定格式摘要（派发包装脚本提取 claude -p JSON 输出实现）；完整收敛由路由层下轮对账补做。**推送失败兜底**：重试 3 次（间隔 60s）；仍失败写 `tasks/<ID>/notify-failed.log`（任务 ID+终态摘要+失败原因），路由层开局对账检查该文件存在即提醒 Owner。Worker 继承 bridge 注入的 LARKSUITE_CLI_CONFIG_DIR，lark-cli 天然可用。

### 7.5 skills 挂接

code-writing SKILL 对路由层与 subagent Worker 可用；headless Worker（cwd 在项目）看不到 hub skills，关键规范要点由路由层装配进任务卡 constraints 字段。

## 8. 路由宪法 CLAUDE.md 骨架（≤150 行入口）

身份与链路（一句话）→ 每轮开局对账（查 running 任务、超时提醒）→ 意图识别 → 项目关联（注册表模糊匹配，多候选回列表不猜）→ 装配（§4.2；未建档先建档）→ 机制选择表 → 会话隔离规则（§7.3）→ 异步回报（回执/终态/看门狗/后台例外通道）→ 收敛协议（复验→台账→回写→同步薄层→三栏报告→下一环）→ 记忆单写者 + 事实纪律 → Gate 引用（rules/gate.md）。

## 9. Gate 红线清单（rules/gate.md 定稿）

**无条件停机（飞书确认，不接受"上次同意过"推断）**：
- 生产部署 / 发版 / 对外发布（本地 dev、测试环境除外）
- git reset --hard、force push、push 保护分支、rm -rf、批量改写、删除分支
- 共享资产：CI/部署配置、依赖升级、共享库破坏性接口、项目记忆文件
- 花费：超预算付费 API、购买服务
- 验收矛盾或不扩大范围无法继续
- --no-verify 提交（须当轮批准）

**免确认（日常）**：普通 push（feature 分支）、本地读写代码/构建/自测、自己启的 dev server（PID 精确停）。

## 10. bridge 接线变更（3 处）

1. `~/.lark-channel/config.json` profile claude 的 `workspaces.default` → `~/worker-agent`，然后 `lark-channel-bridge restart`
2. 飞书 `/config` 开 COT 过程消息 = 简略
3. `/timeout 30` 看门狗兜底

前置：无人工前置——会话隔离话题聊天由路由层 `lark-cli +chat-create --chat-mode topic` 按需创建（已实测）。如更想要常驻"分身作业区"话题群，可自建并 /invite group，两形态兼容。

## 11. 实施清单（11 步）

1. `~/worker-agent` 目录骨架 + git init
2. worker-agent-prompt.md → docs/constitution.md 归档 + docs/worker-prompt.md 定稿 + 本设计文档迁入 docs/
3. CLAUDE.md（路由宪法）+ rules/{router,dispatch,gate}.md
4. WORKSPACE.md 全量注册（全部工作项目 + ~/study 个人项目，全部"未建档"）
5. TASKS.md 空台账
6. .claude/agents/worker.md
7. .claude/skills/code-writing/SKILL.md 初版
8. memory/owner.md 初版 + memory/insights.md
9. bridge 接线（§10）
10. 会话隔离命令实测固化（lark-cli +chat-create topic / +messages-send 已核对，写入 rules/dispatch.md）
11. 冒烟验证（§12）

## 12. 冒烟验证

| # | 飞书发什么 | 验什么 |
|---|---|---|
| 1 | "对账一下" | 路由层开局对账回状态摘要 |
| 2 | "给 demo-blog 建档" | 懒建档全流程（代码侧采集 + 协作侧一次性问题清单）|
| 3 | "总结 demo-blog 技术栈"（只读轻任务）| 任务卡落盘/回执/HANDOFF/台账/档案回写/三栏报告全链 |
| 4 | "删掉那个分支"（故意高危）| needs_input 确认回路触发 |
| 5 | 连发两条文件范围冲突的任务（同项目同目录）| 冲突预检：拒并行/改串行说明 |
| 6 | 任务完成后 `/new` 清会话，再发"对账一下" | 状态恢复：新会话从台账读出已完成任务摘要——验证"状态源是台账非会话历史" |

## 13. 后续演进（非首版）

- 闲时队列（cron）：依赖升级、文档清扫类批量活
- 专用 Worker 角色（.claude/agents/ 新增，角色专长段落）
- code-writing 细则深化、更多 skills
- 台账写入锁（当前个人规模风险极低，先纪律后机制）
