#!/usr/bin/env node
/**
 * board-generate.mjs — 派生 factory/board.json（只读视图，幂等可重跑）
 *
 * 数据源（只读）：TASKS.md + tasks/<ID>/（task-card.md / progress.md / HANDOFF.md / heartbeat.log / hl.status）
 * 产出：factory/board.json —— 绝不回写任何台账原文件（红线见 tasks/W-20261213-01/task-card.md）
 *
 * 用法：node tools/board-generate.mjs [hub根目录]   （缺省 = 脚本所在目录的上一级）
 * 阶段语义：needs_input=需求澄清 / queued=排队(backlog.md) / running=进行中 / pending_close=待收敛 / done|failed|cancelled=终态
 */
import { readFileSync, writeFileSync, readdirSync, statSync, mkdirSync, existsSync } from 'node:fs';
import { join, dirname, basename } from 'node:path';
import { fileURLToPath } from 'node:url';

const HUB = process.argv[2] ? String(process.argv[2]) : dirname(dirname(fileURLToPath(import.meta.url)));
const TASKS_MD = join(HUB, 'TASKS.md');
const TASKS_DIR = join(HUB, 'tasks');
const BACKLOG_MD = join(HUB, 'factory', 'backlog.md');
const OUT = join(HUB, 'factory', 'board.json');

const HEARTBEAT_STALE_MIN = 30; // running 心跳超 30 分钟 = 疑似卡住

const now = () => new Date().toISOString();
const epochOf = (iso) => { const t = Date.parse(iso); return Number.isNaN(t) ? null : t; };

/** "2026-12-11 16:58:03"（本地时区）→ ISO；解析失败返回 null（容错，不抛错） */
function toIso(line) {
  const m = line.match(/(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}(:\d{2})?)?/);
  if (!m) return null;
  const time = (m[2] || '00:00:00').length === 5 ? `${m[2]}:00` : (m[2] || '00:00:00');
  const t = Date.parse(`${m[1]}T${time}`);
  return Number.isNaN(t) ? null : new Date(t).toISOString();
}

/** 从文本中抓 "YYYY-MM-DD HH:MM(:SS)" 的最大值（本地时区），无时间戳则用文件 mtime */
function latestTimestampIn(text, fallbackMtimeMs) {
  let best = null;
  for (const m of text.matchAll(/(\d{4}-\d{2}-\d{2})[ T](\d{2}:\d{2}(?::\d{2})?)/g)) {
    const time = m[2].length === 5 ? `${m[2]}:00` : m[2];
    const t = Date.parse(`${m[1]}T${time}`);
    if (!Number.isNaN(t) && (best === null || t > best)) best = t;
  }
  if (best !== null) return new Date(best).toISOString();
  return new Date(fallbackMtimeMs).toISOString();
}

const read = (p) => { try { return readFileSync(p, 'utf8'); } catch { return ''; } };

/** factory/backlog.md：剥掉 HTML 注释块与 # 标题后，非空行 = 一条排队条目（容错缺失文件 → 空数组） */
function parseBacklog(hub = HUB) {
  return read(join(hub, 'factory', 'backlog.md'))
    .replace(/<!--[\s\S]*?-->/g, '') // 使用说明等 HTML 注释整块剥离（跨行）
    .split('\n')
    .map((l) => l.trim())
    .filter((l) => l && !l.startsWith('#'))
    .filter((l) => !/^[-*]\s+\[[xX]\]/.test(l)) // 勾掉 [x] = 已完成，从排队列消失（2026-12-16 实锤：勾掉仍显示）
    .map((l) => l.replace(/^[-*]\s+\[[ x]\]\s*/i, '').replace(/^[-*]\s*/, ''))
    .filter(Boolean);
}

/** HANDOFF.md 首行 VERDICT 约定：`VERDICT: PASS|CHANGES`；无首行 VERDICT → null（兼容旧文件，不报错） */
function parseVerdict(path) {
  const first = read(path).split('\n', 1)[0].trim();
  const m = first.match(/^VERDICT:\s*(PASS|CHANGES)\b/i);
  return m ? m[1].toUpperCase() : null;
}

/** progress.md 最新一行 → 进行中任务的细分阶段（lastStage 与 lastNote） */
function lastProgress(path, mtimeMs) {
  const text = read(path);
  if (!text.trim()) return { lastStage: null, lastNote: null, updatedAt: new Date(mtimeMs).toISOString() };
  const lines = text.trim().split('\n');
  const last = lines[lines.length - 1].trim();
  // 约定格式：时间｜阶段｜状态｜结果（分隔符全角｜或 |，容错任意）
  const parts = last.split(/[｜|]/).map((s) => s.trim()).filter(Boolean);
  return {
    lastStage: parts[1] || null,
    lastNote: parts[2] ? parts.slice(2).join('：') : null,
    updatedAt: latestTimestampIn(text, mtimeMs),
  };
}

/** heartbeat.log + hl.status → 心跳信息与包装器终态 */
function heartbeatInfo(dir) {
  const hbText = read(join(dir, 'heartbeat.log'));
  const lines = hbText.split('\n').filter((l) => l.trim());
  const lastLine = lines.length ? lines[lines.length - 1] : null;
  const stText = read(join(dir, 'hl.status'));
  const st = {};
  for (const m of stText.matchAll(/^(\w+)=(.*)$/gm)) st[m[1]] = m[2].trim();
  return {
    lastBeat: lastLine ? (toIso(lastLine) || new Date(statSync(join(dir, 'heartbeat.log')).mtimeMs).toISOString()) : null,
    lastBeatLine: lastLine,
    hlStatus: st.status || null, // done|failed|running…（hl.status 存在即包装器已落终态/状态）
    hlReason: st.reason || null,
  };
}

/** 台账状态列容错提取：惯例应是纯状态词，但实际出现过 `done｜PASS｜摘要`、`done（备注）` 等装饰写法
 *  （2026-12-15 实锤：stageOf 不识别 → 全落 default 归 running，看板 done 列空、终态角标 0）。
 *  取行首（允许 markdown 修饰符前缀）第一个已知状态词；取不到返回原文（default 走 running，与旧口径一致）。 */
// 状态词单一事实源：tools/status-words.txt（2026-12-24 抽取，缺文件回退内置表）
const STATUS_WORDS = (() => {
  try {
    return readFileSync(join(HUB, 'tools', 'status-words.txt'), 'utf8')
      .split('\n').map((s) => s.trim()).filter((s) => s && !s.startsWith('#'));
  } catch {
    return ['done', 'failed', 'cancelled', 'closed', 'needs_input', 'blocked', 'running', 'planned', 'queued'];
  }
})();
const STATUS_RE = new RegExp('^[*_`~\\s]*(' + STATUS_WORDS.join('|') + ')\\b');

function ledgerStatus(cell) {
  const s = String(cell || '').trim().toLowerCase();
  const m = s.match(STATUS_RE);
  return m ? m[1] : s;
}

function buildCard(t, dir, hub = HUB) {
  const cardText = read(join(dir, 'task-card.md'));
  const handoffPath = join(dir, 'HANDOFF.md');
  const hasHandoff = existsSync(handoffPath);
  const hb = heartbeatInfo(dir);
  const prog = lastProgress(join(dir, 'progress.md'), statSync(dir).mtimeMs);

  const nowMs = Date.now();
  const beatMs = hb.lastBeat ? epochOf(hb.lastBeat) : null;
  const staleMin = beatMs ? Math.round((nowMs - beatMs) / 60000) : null;
  // 包装器已落终态（hl.status=done|failed 或 hl.done 在）而台账行仍 running = 路由层尚未收敛
  // （W-20261213-01 实锤：21:59 完成、台账挂 running 到次日 09:10，看板误报「疑似卡住 670分」）
  const wrapperTerminal = (hb.hlStatus === 'done' || hb.hlStatus === 'failed') || existsSync(join(dir, 'hl.done'));
  const stuck = Boolean(t.status === 'running' && !wrapperTerminal && (beatMs === null || staleMin > HEARTBEAT_STALE_MIN));

  const docs = ['task-card.md', 'progress.md', 'HANDOFF.md', 'SPEC.md', 'design-doc.md', 'research.md', 'review-report.md']
    .filter((f) => existsSync(join(dir, f)));

  return {
    id: t.id,
    date: t.date,
    project: t.project,
    title: t.title,
    size: t.size,
    mechanism: t.mechanism,
    status: t.status, // 台账原状态：running / needs_input / blocked / done / failed / cancelled
    stage: stageOf(t, wrapperTerminal),
    stuck,
    heartbeat: {
      lastBeat: hb.lastBeat,
      staleMinutes: staleMin,
      lastLine: hb.lastBeatLine,
    },
    wrapper: { status: hb.hlStatus, reason: hb.hlReason },
    progress: prog,
    handoff: hasHandoff ? { verdict: parseVerdict(handoffPath), path: `tasks/${t.id}/HANDOFF.md` } : null,
    docs: docs.map((f) => `tasks/${t.id}/${f}`),
    dir: `tasks/${t.id}`,
    archived: false,
  };
}

/** 台账状态 + 目录实况 → 看板阶段（参考方案五列语义，见任务卡）
 *  wrapperTerminal：包装器已落终态（hl.status/hl.done）而台账仍 running → 归「待收敛」列
 *  （W-20261214-01 修复：路由层收敛延迟期间显示待收敛而非「疑似卡住」误报） */
function stageOf(t, wrapperTerminal = false) {
  switch (t.status) {
    case 'needs_input':
    case 'blocked':
      return 'needs_input'; // 需求澄清列（blocked 视作等待外部输入的同列变体，列内用 status 区分颜色）
    case 'running':
      return wrapperTerminal ? 'pending_close' : 'running'; // 进行中列（卡片细分阶段读 progress.lastStage）
    case 'done':
      // done 未收敛 = 产物列「待决策 n」n>0（取首次出现的数字——台账惯例首个即状态标记；
      // 「待决策 0（…待决策 N 项不再追答）」这类闭注不触发）。HANDOFF 缺失不触发待收敛
      // （12-11 前老任务无此惯例），缺失信号保留在卡片的 handoff:null 上供查看。
      {
        const m = t.deliverable.match(/待决策\s*(\d+)/);
        if (m && Number(m[1]) > 0) return 'pending_close';
      }
      return 'done';
    case 'failed':
    case 'cancelled':
    case 'closed': // Owner 拍板关闭（如 W-20261217-14）——终态，勿落进行中列（2026-12-22 实锤修复）
      return t.status;
    case 'planned':
      return 'queued'; // 计划中未启动 → 排队列（不冒充「进行中」）
    default:
      return 'running';
  }
}

export function generate(hub = HUB) {
  const tasksMd = read(join(hub, 'TASKS.md'));
  const ledger = [];
  for (const raw of tasksMd.split('\n')) {
    const line = raw.trim();
    if (!line.startsWith('|') || line.includes('|---')) continue;
    const c = line.split('|').map((s) => s.trim());
    if (c.length < 9) continue;
    if (!/^W-\d{8}-\d{2}$/.test(c[1])) continue;
    ledger.push({
      id: c[1], date: c[2] || '', project: c[3] || '', title: c[4] || '',
      size: c[5] || '', mechanism: c[6] || '', status: ledgerStatus(c[7]), deliverable: c[8] || '',
    });
  }

  let dirIds = [];
  try { dirIds = readdirSync(join(hub, 'tasks')).filter((n) => /^W-\d{8}-\d{2}$/.test(n) && statSync(join(hub, 'tasks', n)).isDirectory()); } catch { /* tasks/ 缺失容错 */ }
  const dirSet = new Set(dirIds);

  const cards = ledger
    .filter((t) => dirSet.has(t.id))
    .map((t) => buildCard.call(null, t, join(hub, 'tasks', t.id), hub));
  // 台账有行但目录已归档删除的任务：保留一行骨架（阶段按状态推断），防台账与看板对不上
  for (const t of ledger) {
    if (!dirSet.has(t.id)) {
      cards.push({
        id: t.id, date: t.date, project: t.project, title: t.title, size: t.size, mechanism: t.mechanism,
        status: t.status, stage: stageOf(t), stuck: false, heartbeat: { lastBeat: null, staleMinutes: null, lastLine: null },
        wrapper: { status: null, reason: null }, progress: { lastStage: null, lastNote: null, updatedAt: null },
        handoff: null, docs: [], dir: null, archived: true,
      });
    }
  }

  const board = {
    generatedAt: now(),
    stages: ['needs_input', 'queued', 'running', 'pending_close', 'done', 'failed', 'cancelled'],
    stageLabels: {
      needs_input: '需求澄清', queued: '排队', running: '进行中',
      pending_close: '待收敛', done: '完成', failed: '失败', cancelled: '已取消',
    },
    heartbeatStaleMinutes: HEARTBEAT_STALE_MIN,
    backlog: parseBacklog(hub),
    // 预留扩展位（本轮不产出）：多评审工种轮次，如 [{ round: 1, reviews: { security: 'PASS', ux: null } }]
    // 评审文件落 tasks/<ID>/round-<n>/review-<工种>.md，首行 VERDICT: PASS|CHANGES；生成器届时在此填充。
    reviews: [],
    cards: cards.sort((a, b) => (a.id < b.id ? -1 : 1)),
  };
  return board;
}

if (process.argv[1] && basename(process.argv[1]) === 'board-generate.mjs') {
  const board = generate(HUB);
  mkdirSync(dirname(OUT), { recursive: true });
  writeFileSync(OUT, JSON.stringify(board, null, 2) + '\n');
  const stuck = board.cards.filter((c) => c.stuck).length;
  console.log(`[board] ${board.cards.length} 卡片 → ${OUT}（${stuck} 个疑似卡住）`);
}
