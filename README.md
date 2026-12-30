# worker-agent · 个人 AI 数字分身

以 IM（飞书）为交互入口的个人 AI 数字分身：**路由层 Agent（Neeko）**常驻调度中枢，把需求拆解、编码、自测、文档、部署跟进派发给多种机制的 **Worker**，人只在关键检查点授权。

> 这是"框架与机制"公开版：全部任务数据已替换为虚构示例，不含任何真实公司项目信息。身份与机器本地文件（open_id、模型 pin、凭据）均不入库。

## 它解决什么问题

直接用 AI 对话编码的四个痛点，各自的机制解法：

1. **上下文不持久**——会话一断背景全丢。→ 状态源是 `TASKS.md` + `projects/` 档案，会话断了靠台账恢复。
2. **单会话串行**——一个会话干不完多任务。→ subagent / git worktree / headless 三机制并行，文件范围冲突预检（路径交集或目录前缀包含即冲突）。
3. **不可靠**——后台任务黑盒消失、静默失败。→ `tools/headless-lib.sh` 心跳 + 看门狗 + 终态必推；每轮开局 `tools/check-running.sh` 对账双向实查。
4. **无安全边界**——AI 直连生产。→ `rules/gate.md` 高危动作无条件停机四要素（动作/理由/风险/选项），当轮明确批准才放行，不接受"上次同意过"推断。

## 架构

```
飞书 → bridge → 路由层（Claude Code 会话，cwd=本仓）
                  ├─ subagent    分钟级只读/单文件小改
                  ├─ worktree    同仓并行 / 长任务隔离
                  ├─ headless    跨项目 / 小时级，后台包装
                  └─ 后台档案员  建档等档案级任务
        ← HANDOFF 收敛 → 三栏终态卡回飞书
```

机制选择、派发协议、回报纪律见 `rules/dispatch.md`；路由宪法见 `CLAUDE.md`。

## 目录结构

| 路径 | 职责 |
|---|---|
| `CLAUDE.md` | 路由宪法：开局对账、意图识别、派发、收敛协议 |
| `rules/` | 细则：router（路由/群工作模式）、dispatch（派发与回报）、gate（安全红线） |
| `tools/` | 机制脚本：dispatch-worker.sh（派发唯一入口）、headless-lib.sh（心跳/看门狗/终态必推）、notify-card.sh（交互卡片）、group-context.sh、check-running.sh、reconcile-* 等 |
| `factory/` | 实时看板（server.mjs，127.0.0.1:7788）+ backlog 闲时队列 |
| `memory/` | partner.md（Agent 人格）、owner.md（Owner 画像模板）、insights.md（跨项目通用经验） |
| `tasks/` | 任务台账明细；template/ 为任务卡模板 |
| `projects/` | 项目档案；example-project/ 为虚构示例 |
| `docs/` | 设计文档（hub 设计、宪法、Worker 提示词） |

## 快速上手（搭你自己的分身）

1. **IM 侧**：飞书开放平台创建应用，开通消息收发；本机装 lark-cli 并配置长连接 bridge（消息 → 本地会话）。
2. **克隆本仓**到 `~/worker-agent`，填三个身份文件：
   - `memory/owner.md`：把 `<YOUR_OPEN_ID>` 等占位符换成你的真实信息；
   - `tools/.worker-model`：一行写你的 Worker 模型 pin（机器本地，不入库）；
   - `WORKSPACE.md`：登记你的项目（slug/路径/别名）。
3. **常驻服务**：`factory/server.mjs`（看板）与 `tools/archive-tasks.sh`（台账每晚归档）用 systemd user 服务常驻。
4. **开跑**：起一个 Claude Code 会话，cwd=`~/worker-agent`——把 TASKS.md 当状态源，@它派第一个任务，派发走 `tools/dispatch-worker.sh`。
5. **安全**：先读 `rules/gate.md`。凭据一律放 `tasks/*/credentials.local`（已 gitignore），绝不入库。

## 机制演进实录

`rules/dispatch.md §实锤索引` 与 `memory/insights.md` 记录了真实运行中踩过的坑与对应机制修复：裸 subagent 被会话收尾回收（黑盒消失）→ 后台三段包装；终态漏推 → 心跳三态落痕 + 看门狗代推；回报错会话 → 回报 chat 硬核验。**翻车 → 修复 → 成文**是这套系统持续变可靠的方式。

## License

MIT（见 LICENSE）
