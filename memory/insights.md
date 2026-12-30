# 跨项目通用经验（insights）

> 格式：`- [YYYY-MM-DD][主题] 一句话结论｜来源`。路由层唯一写入者。
> 公开版说明：仅保留与具体业务无关的通用机制条目，作为沉淀格式示例。

- [2026-12-08][headless 结果判定] claude -p 输出中的 `[claude-code:unrecognized_model]` 是 stderr 警告、非致命——判定成败以 result.json 的 is_error/subtype 为准，勿据警告行误判进程死亡。｜来源 运行实测
- [2026-12-09][黑盒治理][机制] 后台任务三大黑盒（启动无音/失败无音/超时无音）根治：统一 tools/headless-lib.sh——hl_init 启动心跳+超时看门狗（1x 预估提醒、2x 报疑似卡住+进度末行）、hl_run 钉模型并自动续跑 1 次（api_error/429 或 max_turns 耗尽，有 session_id 走 --resume）、hl_finish 终态无论成败必推 + hl.done 关看门狗；诊断看 tasks/<ID>/heartbeat.log。裸 subagent 禁跑预估 >2min 任务（会话收尾会回收）。｜来源 自我优化实践
- [2026-12-10][复盘][机制] 后台任务链路断开三根因：①包装器可能死在 claude 退出后、hl_finish 前 → 修复：hl_run 落 hl.status，看门狗 90s 宽限后代推终态；②对账只在收到新消息的轮次做——Owner 不说话路由层就不醒 → 定时自唤醒对账补上；③任务后半程（MR/部署/通知第三方）无逐节点回报规则 → 已写 rules/dispatch.md §状态机与回报。发错消息根因：回报 chat 未锁定就派发 + 拿"同项目"猜会话 + 私聊兜底 → 已写硬核验规则（chat_id 未知不推送）。｜来源 运行复盘
- [2026-12-11][话题路由][机制] IM 话题（thread）不是独立 chat——没有独立会话 id，话题归属=root 消息；只发 chat_id 不带 thread 时终态卡落主窗口不进话题＝结果割裂。修复：notify-thread.txt 固化话题 root，主动推送优先 reply-in-thread；root 获取链：bridge_context.threadId > bridge 日志 scope > 反查 > 问 Owner。｜来源 运行实测
- [2026-12-11][决策可达][机制] 审核/方案结果必须送达 Owner 可决策的形态：①终态卡摘要内嵌结论+待决策编号清单（HANDOFF 决策段必须落盘，缺段=产出缺陷）②审阅文档收尾前上传回报会话（本地路径对 Owner 无意义）③hourly 巡逻 reconcile-pending.sh+timer 兜底——根治"决策推送依赖路由层被唤醒"的黑窗。边界 bug 教训：积压天数判定用 -ge 3 不是 -gt 3（恰好 3 天的卡漏拦）。｜来源 运行复盘
- [工作流][2026-12-14] headless 两个启动期失败模式：①新 cwd 首次使用=工作区未信任，CLI 启动即退零产出——首次 headless 前先信任化或用 hub cwd+add-dir；②编码+自测类任务 80 轮不够，此类派发 max_turns 用 120。｜来源 运行实测
- [2026-12-15][lark-cli 通道选择][实测] `+` 快捷命令带静态 scope 预检，被卡时走 raw 逃生舱 `lark-cli api GET/POST /open-apis/<path> --params '<JSON>' --data '<JSON>'`——服务端只认 token 实际 scope。部分 CLI 命令 stdout 前缀进度行，解析 JSON 从首个 { 截起。｜来源 运行实测
- [2026-12-15][台账状态列污染][看板实锤] 状态列被写成装饰写法 `done｜PASS｜摘要` 时解析器只认纯状态词 → 全落 default：看板完成列空。修复=生成器对行首状态词容错解析 + 台账头约定「行首必须纯状态词」+ 常驻服务改生成器后必须重启才生效。多会话并行写台账，派生视图解析必须容错。｜来源 运行复盘
