#!/usr/bin/env node
/**
 * server.mjs — worker-agent 看板常驻服务（纯 Node 内置模块，无 npm 依赖）
 *
 * 路由：
 *   GET /                      → factory/dashboard.html
 *   GET /board.json            → 派生数据（距上次生成超 10s 即时重算并回写 factory/board.json）
 *   GET /docs/<任务ID>/<文件>   → tasks/<ID>/ 下的 markdown（白名单 .md，拒绝路径穿越）
 *   GET /backlog.md            → factory/backlog.md 原文
 *
 * 安全：只监听 127.0.0.1（无鉴权，故不对外）；/docs 仅允许 W-\d{8}-\d{2}/<name>.md。
 * 刷新：启动即算 + 每 180s 定时重算（写 factory/board.json，dashboard 轮询 5s）。
 * 端口：7788 起顺延找空闲，实际端口写 factory/port.txt。
 * 停止：systemctl --user stop worker-agent-board.service
 */
import { createServer } from 'node:http';
import { readFileSync, writeFileSync, existsSync, statSync } from 'node:fs';
import { join, dirname, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { generate } from '../tools/board-generate.mjs';

const HUB = process.env.BOARD_HUB ? process.env.BOARD_HUB : dirname(dirname(fileURLToPath(import.meta.url)));
const HERE = dirname(fileURLToPath(import.meta.url)); // 静态资源（dashboard.html）跟脚本走
const FACTORY = join(HUB, 'factory'); // 数据（board.json/backlog）跟 HUB 走
const TASKS = join(HUB, 'tasks');
const DASHBOARD = join(HERE, 'dashboard.html');
const PORT_BASE = Number(process.env.BOARD_PORT || 7788);

let board = null;
let lastGen = 0;

function refresh(force = false) {
  if (!force && board && Date.now() - lastGen < 10_000) return;
  board = generate(HUB);
  lastGen = Date.now();
  try { writeFileSync(join(FACTORY, 'board.json'), JSON.stringify(board, null, 2) + '\n'); } catch { /* 只读盘失败不致命 */ }
}

function send(res, code, body, type) {
  res.writeHead(code, { 'Content-Type': type, 'Cache-Control': 'no-store' });
  res.end(body);
}

const server = createServer((req, res) => {
  try {
    const path = decodeURIComponent(new URL(req.url, 'http://127.0.0.1').pathname);
    if (path === '/' || path === '/dashboard.html' || path === '/index.html') {
      return send(res, 200, readFileSync(DASHBOARD), 'text/html; charset=utf-8');
    }
    if (path === '/board.json') {
      refresh();
      return send(res, 200, JSON.stringify(board), 'application/json; charset=utf-8');
    }
    if (path === '/backlog.md') {
      const p = join(FACTORY, 'backlog.md');
      return send(res, existsSync(p) ? 200 : 404, existsSync(p) ? readFileSync(p) : 'not found', 'text/markdown; charset=utf-8');
    }
    const doc = path.match(/^\/docs\/(W-\d{8}-\d{2})\/([\w.-]+\.md)$/);
    if (doc) {
      const full = normalize(join(TASKS, doc[1], doc[2]));
      if (!full.startsWith(normalize(join(TASKS, doc[1])) + '/') || !existsSync(full) || !statSync(full).isFile()) {
        return send(res, 404, 'not found', 'text/plain; charset=utf-8');
      }
      return send(res, 200, readFileSync(full), 'text/markdown; charset=utf-8');
    }
    send(res, 404, 'not found', 'text/plain; charset=utf-8');
  } catch (e) {
    send(res, 500, 'error: ' + e.message, 'text/plain; charset=utf-8');
  }
});

function listenOn(port) {
  server.once('error', (e) => {
    if (e && e.code === 'EADDRINUSE' && port < PORT_BASE + 20) {
      listenOn(port + 1);
    } else {
      console.error('[board-server] 监听失败:', e && e.message);
      process.exit(1);
    }
  });
  server.listen(port, '127.0.0.1', () => {
    server.removeAllListeners('error');
    try { writeFileSync(join(FACTORY, 'port.txt'), String(port) + '\n'); } catch { /* 忽略 */ }
    console.log(`[board-server] http://127.0.0.1:${port}/  (pid ${process.pid}, hub ${HUB})`);
  });
}

refresh(true);
setInterval(() => refresh(true), 180_000); // 定时兜底重算 + 回写 board.json
listenOn(PORT_BASE);
