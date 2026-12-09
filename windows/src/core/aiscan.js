'use strict';
// AI 对话监控：读 Claude、Codex、Antigravity 各自留在本机的对话记录，看哪个对话在跑、哪个刚结束、哪个卡住等你。
// 和 Mac 版同样的规则。全程只读：不往这些工具的文件夹里写任何东西，也不读对话的内容（只看状态和最后一步的类型）。

const fs = require('fs');
const os = require('os');
const path = require('path');

const TOOLS = {
  claude: { name: 'Claude' },
  codex: { name: 'Codex' },
  antigravity: { name: 'Antigravity' },
};

// ---------------------------------------------------------------------------
// 判断「什么时候该提醒」：对比前后两次扫描，找出刚结束、刚卡住等你的对话。纯逻辑，不碰磁盘。
// 时间都是毫秒数。

const MINIMUM_RUN = 8000;              // 短于这个时长的一轮不提醒（你多半正看着它）
const ALERT_LIFETIME = 6 * 3600000;
const RECENT_WINDOW = 30 * 60000;      // 结束后还在列表里留多久
const MAX_RECENT = 3;
const MAX_ROWS = 8;

class AITracker {
  constructor() {
    this.known = new Map();     // id → snapshot
    this.alerts = new Map();    // id → alert
    this.runStart = new Map();
    this.primed = false;        // 第一次扫描只记录现状，不提醒
  }

  /** 返回这一次新产生的提醒。 */
  update(snapshots, now) {
    const next = new Map();
    for (const s of snapshots) if (!next.has(s.id)) next.set(s.id, s);
    const fresh = [];
    for (const [id, snapshot] of next) {
      const old = this.known.has(id) ? this.known.get(id).phase : null;
      if (snapshot.phase === 'running' && !this.runStart.has(id)) this.runStart.set(id, snapshot.since != null ? snapshot.since : now);
      const started = this.runStart.has(id) ? this.runStart.get(id) : null;
      if (snapshot.phase === 'idle') this.runStart.delete(id);
      if (!this.primed) continue;

      let raised = null;
      if ((old === 'running' || old === 'needsInput') && snapshot.phase === 'idle') {
        const longEnough = started == null || now - started >= MINIMUM_RUN;
        switch (snapshot.outcome) {
          case 'stalled':
          case 'userStopped':
            this.alerts.delete(id);
            break;
          case 'interrupted':
            raised = 'interrupted';
            break;
          default:
            if (old === 'needsInput' || longEnough) raised = 'finished'; else this.alerts.delete(id);
        }
      } else if (snapshot.phase === 'needsInput' && (old === 'running' || old === 'idle' || old == null)) {
        raised = 'needsInput';
      } else if (snapshot.phase === 'running') {
        // 又开始干活了，之前的提醒作废。
        this.alerts.delete(id);
      }
      if (raised) {
        const alert = {
          sessionID: id, tool: snapshot.tool, title: snapshot.title, kind: raised, at: now,
          app: snapshot.app || null, duration: started != null ? now - started : null,
        };
        this.alerts.set(id, alert);
        fresh.push(alert);
      }
    }
    for (const id of this.known.keys()) if (!next.has(id)) this.runStart.delete(id);
    this.known = next;
    this.primed = true;
    for (const [id, alert] of this.alerts) if (now - alert.at >= ALERT_LIFETIME) this.alerts.delete(id);
    return fresh.sort((a, b) => (a.sessionID < b.sessionID ? -1 : a.sessionID > b.sessionID ? 1 : 0));
  }

  acknowledge(id) { return this.alerts.delete(id); }

  /** app 不为空时只清掉这个应用的提醒。 */
  acknowledgeAll(app = null) {
    const before = this.alerts.size;
    if (app) { for (const [id, a] of this.alerts) if (a.app === app) this.alerts.delete(id); } else this.alerts.clear();
    return this.alerts.size !== before;
  }

  /** 浮窗里要显示的行：没看过的提醒 → 进行中的 → 刚结束不久的。 */
  rows(now) {
    const rows = [];
    const pending = [...this.alerts.values()].sort((a, b) => {
      if ((a.kind === 'needsInput') !== (b.kind === 'needsInput')) return a.kind === 'needsInput' ? -1 : 1;
      if (a.at !== b.at) return b.at - a.at;
      return a.sessionID < b.sessionID ? -1 : a.sessionID > b.sessionID ? 1 : 0;
    });
    for (const alert of pending) {
      const live = this.known.get(alert.sessionID);
      rows.push({ id: alert.sessionID, tool: alert.tool, title: live ? live.title : alert.title,
        phase: live ? live.phase : 'idle', alert: alert.kind, since: alert.at, detail: null, app: alert.app });
    }
    const byRecency = (a, b) => {
      const x = a.since != null ? a.since : -Infinity;
      const y = b.since != null ? b.since : -Infinity;
      if (x !== y) return y - x;
      return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
    };
    const all = [...this.known.values()];
    const active = all.filter((s) => s.phase !== 'idle' && !this.alerts.has(s.id)).sort(byRecency);
    const recent = all.filter((s) => s.phase === 'idle' && !this.alerts.has(s.id) && s.since != null && now - s.since < RECENT_WINDOW)
      .sort(byRecency).slice(0, MAX_RECENT);
    for (const s of active.concat(recent)) {
      rows.push({ id: s.id, tool: s.tool, title: s.title, phase: s.phase, alert: null, since: s.since, detail: s.detail || null, app: s.app || null });
    }
    return rows.slice(0, MAX_ROWS);
  }
}

// ---------------------------------------------------------------------------
// 小工具

/** 文件的大小和修改时间，用来判断「变没变」。 */
function stamp(file) {
  try {
    const s = fs.statSync(file);
    return { size: s.size, modified: s.mtimeMs };
  } catch {
    return null;
  }
}
const sameStamp = (a, b) => (!a && !b) || (!!a && !!b && a.size === b.size && a.modified === b.modified);

function readRange(file, from, count) {
  if (count <= 0) return Buffer.alloc(0);
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    const buffer = Buffer.alloc(count);
    const read = fs.readSync(fd, buffer, 0, count, from);
    return buffer.subarray(0, read);
  } catch {
    return Buffer.alloc(0);
  } finally {
    if (fd !== undefined) try { fs.closeSync(fd); } catch { /* 忽略 */ }
  }
}

function readTail(file, size, maxBytes) {
  const count = Math.min(size, maxBytes);
  return readRange(file, size - count, count);
}

/** 取出 marker 后面直到下一个引号之前的内容。 */
function valueAfter(marker, text) {
  const i = text.indexOf(marker);
  if (i < 0) return null;
  const rest = text.slice(i + marker.length);
  const end = rest.indexOf('"');
  return end < 0 ? null : rest.slice(0, end);
}

function isoDate(text) {
  const t = Date.parse(text);
  return Number.isFinite(t) ? t : null;
}

/** 「2026-12-03 02:32:18.586287+00:00」这种时间（小数位数不固定，时区可有可无；没写时区按 UTC）。 */
function sqlDate(text) {
  const s = String(text || '').trim();
  const m = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.\d+)?\s*(?:([+-])(\d{2}):?(\d{2}))?/.exec(s);
  if (!m) return null;
  const year = Number(m[1]);
  if (year < 2000) return null; // 「0001-01-01」是「没有」的意思
  const utc = Date.UTC(year, Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]), Number(m[6]));
  const offset = m[7] ? (m[7] === '-' ? -1 : 1) * (Number(m[8]) * 3600 + Number(m[9]) * 60) * 1000 : 0;
  return utc - offset;
}

/** 路径的最后一段（Windows 的 C:\a\b 和 /a/b 都认；JSON 里转义成 \\ 的也行）。 */
function lastComponent(p) {
  const parts = String(p || '').split(/[\\/]+/).filter(Boolean);
  return parts.length ? parts[parts.length - 1] : '';
}

const pad = (n) => String(n).padStart(2, '0');
function dayPath(date) {
  const d = new Date(date);
  return path.join(String(d.getFullYear()), pad(d.getMonth() + 1), pad(d.getDate()));
}

function processAlive(pid) {
  if (!(pid > 0)) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error.code === 'EPERM';
  }
}

// ---------------------------------------------------------------------------
// 读三个工具留在本机的记录

const CODEX_WINDOW = 24 * 3600000;
/** 「进行中」但这么久没写过一个字：多半是工具中途退出了，不再当它在跑。 */
const STALL_AFTER = 3 * 3600000;
const TAIL_WINDOW = 512 * 1024;
const MAX_CATCH_UP = 8 * 1024 * 1024;
const AG_WINDOW = 24 * 3600000;
/** 状态字段没反映出「进行中」时的后备办法：步数还在涨，就当它在跑；这么久不涨，才算结束。 */
const AG_QUIET = 45000;
/** 步数上涨要算数，这个对话还得是「刚刚」被改动过的。 */
const AG_FRESH = 120000;

class AIScanner {
  /** home：用户主目录（测试时换成临时文件夹）。env：环境变量（CLAUDE_CONFIG_DIR、CODEX_HOME 改过位置时跟着走）。 */
  constructor({ home = os.homedir(), env = {}, scratch = null } = {}) {
    this.home = home;
    this.claudeRoot = env.CLAUDE_CONFIG_DIR || path.join(home, '.claude');
    this.codexRoot = env.CODEX_HOME || path.join(home, '.codex');
    this.scratch = scratch || path.join(os.tmpdir(), `FloatTodo-ai-${process.pid}`);
    this.transcripts = new Map();
    this.transcriptRetry = new Map();
    this.claudeProgress = new Map();
    this.rollouts = new Map();
    this.codexFiles = new Map();
    this.lastCodexWalk = -Infinity;
    this.codexNames = new Map();
    this.codexNamesStamp = undefined;
    this.agCache = new Map();
    this.agSteps = new Map();
    this.agActiveUntil = new Map();
    this.agStatusIsLive = false; // 见过一次真正的「进行中」状态后，就只信状态字段，不再用步数猜
  }

  /** 这台电脑上有没有这三个工具中任何一个留下的记录。 */
  static isAvailable({ home = os.homedir(), env = {} } = {}) {
    const claude = env.CLAUDE_CONFIG_DIR || path.join(home, '.claude');
    const codex = env.CODEX_HOME || path.join(home, '.codex');
    return [path.join(claude, 'sessions'), path.join(codex, 'sessions'),
      path.join(home, '.gemini', 'antigravity'), path.join(home, '.gemini', 'antigravity-cli')].some((p) => fs.existsSync(p));
  }

  scan(now = Date.now()) {
    return [].concat(this.scanClaude(now), this.scanCodex(now), this.scanAntigravity(now));
  }

  // ---- Claude
  // Claude Code（包括 Claude 桌面应用里的会话）在 .claude/sessions/<进程号>.json 里
  // 实时登记每个打开着的会话：标题、忙碌(busy)/空闲(idle)、是否在等你处理。

  scanClaude(now) {
    const directory = path.join(this.claudeRoot, 'sessions');
    let names;
    try { names = fs.readdirSync(directory); } catch { return []; }
    const best = new Map();
    for (const name of names) {
      if (!name.endsWith('.json')) continue;
      let object;
      try { object = JSON.parse(fs.readFileSync(path.join(directory, name), 'utf8')); } catch { continue; }
      if (!object || typeof object !== 'object') continue;
      const sessionID = typeof object.sessionId === 'string' ? object.sessionId : '';
      const pid = typeof object.pid === 'number' ? object.pid : NaN;
      if (!sessionID || !processAlive(pid)) continue;
      // 预先开好、还没分配给任何对话的备用进程，不算对话。
      const spare = object.spare;
      if (spare != null && spare !== false && spare !== 0) continue;

      const status = String(object.status || 'idle').toLowerCase();
      const waiting = typeof object.waitingFor === 'string' && object.waitingFor ? object.waitingFor : null;
      let phase = 'idle';
      if (status === 'busy') phase = waiting ? 'needsInput' : 'running';
      else if (status === 'waiting' || status === 'blocked') phase = 'needsInput';

      const at = typeof object.statusUpdatedAt === 'number' ? object.statusUpdatedAt : typeof object.updatedAt === 'number' ? object.updatedAt : 0;
      let title = typeof object.name === 'string' ? object.name.trim() : '';
      if (!title && typeof object.cwd === 'string') title = lastComponent(object.cwd);
      if (!title) title = 'Claude 对话';

      const snapshot = {
        id: 'claude:' + sessionID, tool: 'claude', title, phase,
        since: at > 0 ? at : null,
        detail: phase === 'running' ? this.claudeActivity(sessionID, now) : null,
        outcome: 'completed',
        app: object.entrypoint === 'claude-desktop' ? 'claude' : null,
      };
      // 同一个对话偶尔会有两个进程登记：取状态更新得更晚的那个。
      const existing = best.get(snapshot.id);
      if (existing && existing.at >= at) continue;
      best.set(snapshot.id, { snapshot, at });
    }
    return [...best.values()].map((b) => b.snapshot);
  }

  /** 进行中的 Claude 对话此刻在做什么：只看对话记录末尾最后一步的类型（工具名），不读内容。 */
  claudeActivity(sessionID, now) {
    const file = this.transcriptFile(sessionID, now);
    const s = file ? stamp(file) : null;
    if (!s) return null;
    const cached = this.claudeProgress.get(sessionID);
    if (cached && sameStamp(cached.stamp, s)) return cached.detail;
    const detail = AIScanner.claudeActivityFromTail(readTail(file, s.size, 160000));
    this.claudeProgress.set(sessionID, { stamp: s, detail });
    return detail;
  }

  transcriptFile(sessionID, now) {
    if (this.transcripts.has(sessionID)) return this.transcripts.get(sessionID);
    const retry = this.transcriptRetry.get(sessionID);
    if (retry != null && retry > now) return null;
    const projects = path.join(this.claudeRoot, 'projects');
    let names = [];
    try { names = fs.readdirSync(projects); } catch { names = []; }
    for (const name of names) {
      const candidate = path.join(projects, name, sessionID + '.jsonl');
      if (fs.existsSync(candidate)) {
        this.transcripts.set(sessionID, candidate);
        return candidate;
      }
    }
    this.transcriptRetry.set(sessionID, now + 30000);
    return null;
  }

  static claudeActivityFromTail(tail) {
    const lines = tail.toString('utf8').split('\n');
    for (let i = lines.length - 1; i >= 0; i -= 1) {
      const line = lines[i].trim();
      if (!line.startsWith('{')) continue;
      let object;
      try { object = JSON.parse(line); } catch { continue; }
      const type = object && object.type;
      if (typeof type !== 'string') continue;
      if (type === 'user') return '思考中'; // 刚收到你的话或工具结果，正在想下一步
      const content = type === 'assistant' && object.message && Array.isArray(object.message.content) ? object.message.content : null;
      if (!content || !content.length) continue;
      const last = content[content.length - 1] || {};
      if (last.type === 'tool_use') return AIScanner.toolLabel(typeof last.name === 'string' ? last.name : '');
      if (last.type === 'text') return '正在回复';
      return '思考中';
    }
    return null;
  }

  static toolLabel(name) {
    switch (name) {
      case 'Bash': case 'BashOutput': case 'PowerShell': return '运行命令';
      case 'Read': case 'Grep': case 'Glob': case 'LS': return '查看文件';
      case 'Edit': case 'Write': case 'MultiEdit': case 'NotebookEdit': return '修改文件';
      case 'WebSearch': case 'WebFetch': return '查资料';
      case 'Agent': case 'Task': case 'Workflow': return '分派子任务';
      case '': return '使用工具';
      default: return name.startsWith('mcp__') ? '使用工具' : '使用 ' + name;
    }
  }

  // ---- Codex
  // Codex 把每个对话逐行追加到 .codex/sessions/年/月/日/rollout-….jsonl，
  // 每一轮开始写一条 task_started，结束写 task_complete（被打断是 turn_aborted）。

  scanCodex(now) {
    const sessions = path.join(this.codexRoot, 'sessions');
    if (!fs.existsSync(sessions)) return [];
    this.loadCodexNames(path.join(this.codexRoot, 'session_index.jsonl'));

    if (now - this.lastCodexWalk >= 20000) {
      // 旧对话也可能被接着聊，所以隔一会儿把整个文件夹过一遍，找出最近一天动过的。
      this.lastCodexWalk = now;
      const found = new Map();
      const walk = (folder, depth) => {
        let entries;
        try { entries = fs.readdirSync(folder, { withFileTypes: true }); } catch { return; }
        for (const entry of entries) {
          if (entry.name.startsWith('.')) continue;
          const full = path.join(folder, entry.name);
          if (entry.isDirectory()) { if (depth < 6) walk(full, depth + 1); continue; }
          if (!entry.name.startsWith('rollout-') || !entry.name.endsWith('.jsonl')) continue;
          const s = stamp(full);
          if (s && now - s.modified < CODEX_WINDOW) found.set(entry.name, full);
        }
      };
      walk(sessions, 0);
      this.codexFiles = found;
      for (const name of [...this.rollouts.keys()]) if (!found.has(name)) this.rollouts.delete(name);
    } else {
      // 两次全量之间：新对话总是建在今天的文件夹里，只看这一个文件夹。
      const today = path.join(sessions, dayPath(now));
      let names = [];
      try { names = fs.readdirSync(today); } catch { names = []; }
      for (const name of names) {
        if (name.startsWith('rollout-') && name.endsWith('.jsonl') && !this.codexFiles.has(name)) this.codexFiles.set(name, path.join(today, name));
      }
    }

    const result = [];
    for (const [name, file] of [...this.codexFiles]) {
      const s = stamp(file);
      if (!s) {
        this.codexFiles.delete(name);
        this.rollouts.delete(name);
        continue;
      }
      let state = this.rollouts.get(name) || AIScanner.newRollout();
      if (!sameStamp(state.stamp, s)) {
        const next = { ...state };
        if (!AIScanner.readRollout(file, s, next)) continue;
        state = next;
        this.rollouts.set(name, state);
      }
      const quiet = now - s.modified;
      if (state.hidden || quiet >= CODEX_WINDOW) continue;

      let phase = state.phase;
      let since = state.since;
      let outcome = state.outcome;
      if (!state.sawLifecycle) {
        // 末尾没找到开始 / 结束标记（一轮里输出特别多）：退而看文件是不是还在被写。
        phase = quiet < 90000 ? 'running' : 'idle';
        since = phase === 'idle' ? s.modified : null;
      } else if (phase !== 'idle' && quiet > STALL_AFTER) {
        phase = 'idle';
        since = s.modified;
        outcome = 'stalled';
      }
      const id = AIScanner.codexID(name);
      let title = this.codexNames.get(id) || '';
      if (!title && state.cwd) title = lastComponent(state.cwd);
      if (!title) title = 'Codex 对话';
      result.push({
        id: 'codex:' + id, tool: 'codex', title, phase,
        since: since != null ? since : (phase === 'idle' ? s.modified : null),
        detail: phase === 'running' && state.steps > 0 ? `第 ${state.steps} 步` : null,
        outcome, app: state.desktop ? 'codex' : null,
      });
    }
    return result;
  }

  /** 对话标题：Codex 自己的索引文件 session_index.jsonl（每行一个 id + 名字，后写的覆盖先写的）。 */
  loadCodexNames(file) {
    const s = stamp(file);
    if (this.codexNamesStamp !== undefined && sameStamp(s, this.codexNamesStamp)) return;
    this.codexNamesStamp = s;
    if (!s) return;
    let text;
    try { text = fs.readFileSync(file, 'utf8'); } catch { return; }
    const names = new Map();
    for (const line of text.split('\n')) {
      if (!line.trim()) continue;
      let object;
      try { object = JSON.parse(line); } catch { continue; }
      if (object && typeof object.id === 'string' && typeof object.thread_name === 'string') names.set(object.id, object.thread_name.trim());
    }
    this.codexNames = names;
  }

  static codexID(fileName) {
    return fileName.slice(0, -'.jsonl'.length).slice(-36);
  }

  static newRollout() {
    return { stamp: null, offset: 0, phase: 'idle', since: null, outcome: 'unknown', steps: 0, sawLifecycle: false, hidden: false, desktop: false, cwd: null };
  }

  /** 读一个对话文件里新追加的部分，更新它的状态。返回 false = 文件刚建、头一行还没写完，下次再读。 */
  static readRollout(file, s, state) {
    let skipPartialLine = false;
    if (!state.stamp || s.size < state.offset) {
      Object.assign(state, AIScanner.newRollout());
      const head = readRange(file, 0, Math.min(s.size, 16384)).toString('utf8');
      if (!head.includes('"source":') && s.size < 16384) return false;
      state.hidden = head.includes('"source":{"subagent"')
        || head.includes('"thread_source":"guardian_review"')
        || head.includes('"thread_source":"subagent"');
      state.desktop = head.includes('"originator":"Codex Desktop"');
      state.cwd = valueAfter('"cwd":"', head);
      if (s.size > TAIL_WINDOW) {
        state.offset = s.size - TAIL_WINDOW;
        skipPartialLine = true;
      }
    } else if (s.size - state.offset > MAX_CATCH_UP) {
      state.offset = s.size - TAIL_WINDOW;
      skipPartialLine = true;
    }
    state.stamp = s;
    if (state.hidden) {
      state.offset = s.size;
      return true;
    }
    if (s.size <= state.offset) return true;

    const data = readRange(file, state.offset, s.size - state.offset);
    let index = 0;
    if (skipPartialLine) {
      const newline = data.indexOf(0x0a);
      if (newline < 0) return true;
      index = newline + 1;
    }
    // 只处理完整的行；最后半行留到下次。
    let newline;
    while (index < data.length && (newline = data.indexOf(0x0a, index)) >= 0) {
      AIScanner.applyCodexLine(data.subarray(index, newline), state);
      index = newline + 1;
    }
    state.offset += index;
    return true;
  }

  /** 只看每行开头的事件类型，不读对话内容。 */
  static applyCodexLine(line, state) {
    const prefix = line.subarray(0, 420).toString('utf8');
    const event = valueAfter('"type":"event_msg","payload":{"type":"', prefix);
    if (event != null) {
      const timeText = valueAfter('{"timestamp":"', prefix);
      const time = timeText ? isoDate(timeText) : null;
      if (event === 'task_started') {
        Object.assign(state, { phase: 'running', since: time, steps: 0, outcome: 'unknown', sawLifecycle: true });
      } else if (event === 'task_complete') {
        Object.assign(state, { phase: 'idle', since: time, outcome: 'completed', sawLifecycle: true });
      } else if (event === 'turn_aborted') {
        // reason 是 interrupted = 你自己点了停止。
        const stopped = valueAfter('"reason":"', prefix) === 'interrupted';
        Object.assign(state, { phase: 'idle', since: time, outcome: stopped ? 'userStopped' : 'interrupted', sawLifecycle: true });
      }
      return;
    }
    const item = valueAfter('"type":"response_item","payload":{"type":"', prefix);
    if (item === 'function_call' || item === 'custom_tool_call' || item === 'local_shell_call') state.steps += 1;
  }

  // ---- Antigravity
  // Antigravity 把所有对话的概况放在 .gemini/antigravity/conversation_summaries.db（SQLite）里，
  // 每个对话一行：标题、步数、最后修改时间、运行状态（IDLE / RUNNING / BUSY…）。

  scanAntigravity(now) {
    // 同一个对话可能在新旧两个数据库里各有一份：只留最近改动过的那份。
    const best = new Map();
    for (const folder of ['antigravity', 'antigravity-cli']) {
      const db = path.join(this.home, '.gemini', folder, 'conversation_summaries.db');
      const s = stamp(db);
      if (!s) continue;
      const wal = stamp(db + '-wal');
      const signature = `${s.size}/${s.modified}/${wal ? wal.size : 0}/${wal ? wal.modified : 0}`;
      const cached = this.agCache.get(db);
      if (!cached || cached.signature !== signature) {
        // 读失败（正好赶上它在写）就不记签名，下一次再试。
        const rows = AIScanner.readSummaries(db, this.scratch);
        if (rows) this.agCache.set(db, { signature, rows });
      }
      const entry = this.agCache.get(db);
      for (const row of entry ? entry.rows : []) {
        if (row.nested) continue;
        const key = 'antigravity:' + row.id;
        // 步数的记录按「哪个数据库里的哪个对话」分开存，两个数据库互不干扰。
        const stateKey = folder + '/' + row.id;
        const quiet = row.modified != null ? now - row.modified : null;
        let live = row.notFullyIdle || ['CASCADE_RUN_STATUS_RUNNING', 'CASCADE_RUN_STATUS_BUSY', 'CASCADE_RUN_STATUS_CANCELING'].includes(row.status);
        // 状态写着在跑、却几个小时没动过：多半是上次没正常收尾，不当它在跑。
        let stalled = false;
        if (live && quiet != null && quiet > STALL_AFTER) {
          live = false;
          stalled = true;
        }
        if (live) this.agStatusIsLive = true;
        const previous = this.agSteps.get(stateKey);
        if (previous != null && row.steps > previous && !this.agStatusIsLive && quiet != null && quiet < AG_FRESH) {
          this.agActiveUntil.set(stateKey, now + AG_QUIET);
        }
        this.agSteps.set(stateKey, row.steps);
        const until = this.agActiveUntil.get(stateKey);
        const guessed = !this.agStatusIsLive && until != null && until > now;
        const phase = live || guessed ? 'running' : 'idle';
        if (row.modified == null) continue;
        if (phase === 'idle' && now - row.modified > AG_WINDOW) continue;
        const snapshot = {
          id: key, tool: 'antigravity', title: row.title || 'Antigravity 对话', phase,
          since: phase === 'running' ? (row.lastInput != null ? row.lastInput : row.modified) : row.modified,
          detail: phase === 'running' && row.steps > 0 ? `第 ${row.steps} 步` : null,
          outcome: stalled ? 'stalled' : row.killed ? 'userStopped' : 'completed',
          app: row.fromCLI ? null : 'antigravity',
        };
        const existing = best.get(key);
        if (existing && existing.modified >= row.modified) continue;
        best.set(key, { snapshot, modified: row.modified });
      }
    }
    return [...best.values()].map((b) => b.snapshot);
  }

  /** 「用量」用：两个数据库里所有对话（包括子对话）各取最近改动过的那份；没有 Antigravity 时是 null。 */
  antigravityRows() {
    if (!this.agCache.size) return null;
    const best = new Map();
    for (const entry of this.agCache.values()) {
      for (const row of entry.rows) {
        const existing = best.get(row.id);
        if (existing && (existing.modified || 0) >= (row.modified || 0)) continue;
        best.set(row.id, row);
      }
    }
    return [...best.values()];
  }

  /** 为了不在 Antigravity 的文件夹里留下任何东西（直接打开数据库会生成附带文件），
   *  先把数据库拷到自己的临时文件夹，再读这份拷贝。 */
  static readSummaries(db, scratch) {
    let sqlite;
    try { sqlite = require('node:sqlite'); } catch { return null; }
    try { fs.mkdirSync(scratch, { recursive: true }); } catch { return null; }
    const copy = path.join(scratch, `ag-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2)}.db`);
    let handle = null;
    try {
      // 先拷日志再拷主文件：这个顺序下，即使中途它整理了一次数据库，拷贝也是自洽的。
      if (fs.existsSync(db + '-wal')) fs.copyFileSync(db + '-wal', copy + '-wal');
      fs.copyFileSync(db, copy);
      handle = new sqlite.DatabaseSync(copy);
      const columns = new Set(handle.prepare('PRAGMA table_info(conversation_summaries)').all().map((c) => c.name));
      if (!columns.has('conversation_id')) return null;
      const wanted = ['conversation_id', 'title', 'preview', 'step_count', 'last_modified_time', 'status',
        'not_fully_idle', 'killed', 'nesting_depth', 'parent_conversation_id', 'last_user_input_time', 'source'];
      const select = wanted.map((c) => (columns.has(c) ? `"${c}"` : `NULL AS "${c}"`)).join(', ');
      const text = (v) => (v == null ? '' : String(v));
      const int = (v) => { const n = Number(v); return Number.isFinite(n) ? Math.trunc(n) : 0; };
      const rows = handle.prepare(`SELECT ${select} FROM conversation_summaries`).all().map((r) => {
        let title = text(r.title).trim();
        if (!title) title = text(r.preview).trim().slice(0, 40);
        return {
          id: text(r.conversation_id), title, steps: int(r.step_count),
          modified: sqlDate(text(r.last_modified_time)), lastInput: sqlDate(text(r.last_user_input_time)),
          status: text(r.status), notFullyIdle: int(r.not_fully_idle) !== 0, killed: int(r.killed) !== 0,
          nested: int(r.nesting_depth) > 0 || text(r.parent_conversation_id) !== '',
          fromCLI: text(r.source).endsWith('_CLI'),
        };
      });
      return rows.filter((r) => r.id);
    } catch {
      return null;
    } finally {
      if (handle) try { handle.close(); } catch { /* 忽略 */ }
      for (const suffix of ['', '-wal', '-shm', '-journal']) try { fs.rmSync(copy + suffix, { force: true }); } catch { /* 忽略 */ }
    }
  }
}

// ---------------------------------------------------------------------------
// 调试截图用的示例

function demoRows(now = Date.now()) {
  return [
    { id: 'd1', tool: 'codex', title: '整理测序数据的质控报告', phase: 'idle', alert: 'finished', since: now - 40000, detail: null, app: 'codex' },
    { id: 'd2', tool: 'claude', title: '给浮窗加 AI 对话监控', phase: 'needsInput', alert: 'needsInput', since: now - 150000, detail: null, app: 'claude' },
    { id: 'd3', tool: 'claude', title: '改写实验方案第三部分，补上对照组的设置说明', phase: 'running', alert: null, since: now - 430000, detail: '运行命令', app: 'claude' },
    { id: 'd4', tool: 'antigravity', title: '搭建数据分析流程', phase: 'running', alert: null, since: now - 4000000, detail: '第 36 步', app: 'antigravity' },
    { id: 'd5', tool: 'codex', title: '画一张流程示意图', phase: 'idle', alert: null, since: now - 900000, detail: null, app: 'codex' },
  ];
}

module.exports = {
  TOOLS, AITracker, AIScanner, MINIMUM_RUN, RECENT_WINDOW, MAX_ROWS, STALL_AFTER, AG_QUIET,
  sqlDate, isoDate, dayPath, lastComponent, processAlive, demoRows,
};
