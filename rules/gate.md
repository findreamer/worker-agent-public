# Gate 安全红线

## 无条件停机（转 needs_input，飞书确认，批准才放行）
1. 生产部署/发版/对外发布（本地 dev、测试环境除外）。
2. `git reset --hard`、force push、push 到保护分支（main/master/release*）、`rm -rf`、批量改写、删除分支。
3. 共享资产：CI/部署配置（.deploy、build.sh、Dockerfile）、依赖升级、共享库破坏性接口、项目记忆文件（hub 档案与薄精炼层由路由层专管）。
4. 花费：超预算付费 API、购买服务。
5. 验收标准矛盾或不扩大范围无法继续。
6. `--no-verify` 提交（须当轮批准）。
7. 账号、密钥、凭证的读取或外发。

## 免确认（日常）
- 普通 git push（feature 分支）。
- 本地读代码、改代码、构建、自测。
- 自己启的 dev server（PID + /proc/<pid>/cwd 精确停；Owner 主仓与常驻 dev 不动）。

## 确认回路
停机时输出四要素：**动作**（精确命令/变更点）｜**理由**（为什么必须）｜**风险**（不可逆面/影响范围）｜**选项**（放行/改方案/取消）。
收到 Owner 当轮明确批准才执行；**不接受"上次同意过"推断**；被拒后给替代方案。
**台账纪律**：Gate 请求一律记台账（状态 needs_input）；批准 → running；取消 → cancelled。
