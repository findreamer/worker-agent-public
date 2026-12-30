# 架构速览（虚构示例）

- 静态站生成：Astro，内容集合 content/ 按年分目录。
- 部署：GitHub Pages，main 分支 push 触发 Actions 构建。
- 坑：Node 版本锁 .nvmrc 20；图片走 public/ 绝对路径。
