'use strict';
// 「AI 对话」一栏顶上的用量（和 Mac 版 AIUsage.swift 一样）。只读本机记录：
// - Codex 每一轮都在对话记录里记下 5 小时 / 每周额度用了百分之几、几点重置；
// - Claude 应用每次查用量都在它自己的文件夹里存一笔百分比（plan-usage-history.json），
//   撞到上限时对话记录里还有一笔「几点恢复」（由此推出每周几点重置）；
// - Antigravity 的额度不存文件：开着的时候问它在本机跑的服务（只连 127.0.0.1，只读），记下最近一次的数；
//   另外数今天的对话和步数。

const fs = require('fs');
const path = require('path');
const http = require('http');

const pad = (n) => String(n).padStart(2, '0');
const WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];

function startOfDay(ms) {
  const d = new Date(ms);
  return new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();
}

function dayString(ms) {
  const d = new Date(ms);
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
}

function isoDate(text) {
  const t = Date.parse(text);
  return Number.isFinite(t) ? t : null;
}

// ---------------------------------------------------------------------------
// 文字

function windowName(minutes) {
  if (minutes === 300) return '5 小时';
  if (minutes === 10080) return '每周';
  if (minutes > 0 && minutes % 1440 === 0) return `${minutes / 1440} 天`;
  if (minutes > 0 && minutes % 60 === 0) return `${minutes / 60} 小时`;
  if (minutes > 0) return `${minutes} 分钟`;
  return '额度';
}

/** 「15:20」「明天 08:00」「周三 21:00」「12月20日」。 */
function when(ms, now) {
  const d = new Date(ms);
  const time = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  const days = Math.round((startOfDay(ms) - startOfDay(now)) / 86400000);
  if (days === 0) return time;
  if (days === 1) return '明天 ' + time;
  if (days > 1 && days < 7) return WEEKDAYS[d.getDay()] + ' ' + time;
  return `${d.getMonth() + 1}月${d.getDate()}日`;
}

/** 过了重置时间，就是从零开始。 */
function currentWindow(w, now) {
  if (w.resetsAt != null && w.resetsAt <= now) return { ...w, usedPercent: 0, resetsAt: null };
  return w;
}

function resetText(w, now) {
  return w.resetsAt != null && w.resetsAt > now ? when(w.resetsAt, now) + ' 重置' : '已重置';
}

/** 不按时长叫的额度有自己的名字（「每周 Opus」）。 */
const label = (w) => w.name || windowName(w.minutes);

/** 「刚刚」「12 分钟前」「5 小时前」「3 天前」。 */
function age(ms) {
  if (ms < 60000) return '刚刚';
  if (ms < 3600000) return `${Math.floor(ms / 60000)} 分钟前`;
  if (ms < 86400000) return `${Math.floor(ms / 3600000)} 小时前`;
  return `${Math.floor(ms / 86400000)} 天前`;
}

/** Claude、Antigravity 进度条下面的字：几点重置（只知道最晚几点的，写「最晚」）。 */
function resetLine(w, now) {
  if (w.resetsAt == null) return '';
  if (w.resetsAt <= now) return '已重置';
  return (w.resetIsLatest ? '最晚 ' : '') + when(w.resetsAt, now) + ' 重置';
}

/** 数不新鲜了（一小时以前的），就在工具名下面写是多久以前的。 */
function staleNote(recorded, now) {
  const old = now - recorded;
  return old >= 3600000 ? age(old) : null;
}

/** 「Gemini 还剩 20%，Claude 还剩 100%」。 */
function remaining(windows, now) {
  return windows.map((w) => `${label(w)} 还剩 ${Math.round(100 - currentWindow(w, now).usedPercent)}%`).join('，');
}

function claudeKind(kind) {
  const k = String(kind || '');
  if (k.startsWith('five_hour')) return '5 小时额度';
  if (k.startsWith('seven_day_opus')) return '每周 Opus 额度';
  if (k.startsWith('seven_day_sonnet')) return '每周 Sonnet 额度';
  if (k.startsWith('seven_day')) return '每周额度';
  return '额度';
}

const isWarning = (limit) => limit.status === 'allowed_warning';
/** 还没到恢复时间。 */
const isActive = (limit, now) => !!limit && (limit.status === 'rejected' || isWarning(limit)) && limit.resetsAt > now;

function claudeText(limit, now) {
  if (!isActive(limit, now)) return { text: '没碰到上限', warn: false };
  const kind = claudeKind(limit.kind);
  const time = when(limit.resetsAt, now);
  return isWarning(limit) ? { text: `${kind}快用完了 · ${time} 重置`, warn: true } : { text: `${kind}用完了 · ${time} 恢复`, warn: true };
}

function antigravityText(a) {
  if (a.conversations === 0 && a.steps === 0) return '今天还没用';
  if (a.stepsSince == null) return `今天 ${a.conversations} 个对话 · ${a.steps} 步`;
  const d = new Date(a.stepsSince);
  return `今天 ${a.conversations} 个对话 · ${pad(d.getHours())}:${pad(d.getMinutes())} 以来 ${a.steps} 步`;
}

/** 「12月8日 14:05」。 */
function moment(ms) {
  const d = new Date(ms);
  return `${d.getMonth() + 1}月${d.getDate()}日 ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

// ---------------------------------------------------------------------------
// Antigravity 今天走了多少步：记下每天开始时每个对话的步数，现在的减去它。

function newCounter() {
  return { day: '', base: {}, last: {}, from: null };
}

/** 用最新的步数更新。第一次用：从现在开始算；换了一天：昨天最后看到的就是今天的起点。返回 true = 换了一天。 */
function updateCounter(counter, counts, today, now) {
  let newDay = false;
  if (!counter.day) {
    counter.base = { ...counts };
    counter.day = today;
    counter.from = now;
    newDay = true;
  } else if (counter.day !== today) {
    counter.base = { ...counter.last };
    counter.day = today;
    counter.from = null;
    newDay = true;
  }
  counter.last = { ...counts };
  return newDay;
}

/** 起点里没有的对话是今天新开的，步数全算今天的。 */
function stepsToday(counter, counts) {
  let total = 0;
  for (const [id, steps] of Object.entries(counts)) total += Math.max(0, steps - (counter.base[id] || 0));
  return total;
}

// ---------------------------------------------------------------------------
// 读记录

const QUOTA_MARKER = Buffer.from('"quotaLimits":');
const TOKEN_MARKER = Buffer.from('"token_count"');
const LIMITS_MARKER = Buffer.from('"rate_limits":{');
const TAIL_WINDOW = 512 * 1024;
/** 每周上限最长一周才恢复：更早没动过的对话记录不用看。 */
const CLAUDE_LOOKBACK = 8 * 86400000;
const CLAUDE_INTERVAL = 30000;
const CODEX_INTERVAL = 30000;

function stamp(file) {
  try {
    const s = fs.statSync(file);
    return { size: s.size, modified: s.mtimeMs };
  } catch {
    return null;
  }
}

function claudeQuota(line) {
  let object;
  try { object = JSON.parse(line.toString('utf8')); } catch { return null; }
  const quota = object && object.quotaLimits;
  if (!quota || typeof quota !== 'object' || typeof quota.status !== 'string' || typeof quota.resetsAt !== 'number') return null;
  return {
    status: quota.status,
    kind: typeof quota.rateLimitType === 'string' ? quota.rateLimitType : '',
    resetsAt: quota.resetsAt * 1000,
    recorded: (typeof object.timestamp === 'string' && isoDate(object.timestamp)) || 0,
  };
}

/** 对话记录里撞到上限的记录：最近的一笔，以及最近的「每周」「5 小时」各一笔（推算重置时间用）。 */
function newFound() {
  return { latest: null, weekly: null, fiveHour: null };
}

function addQuota(found, limit) {
  const newer = (old) => !old || old.recorded <= limit.recorded;
  if (newer(found.latest)) found.latest = limit;
  if (limit.kind.startsWith('seven_day') && newer(found.weekly)) found.weekly = limit;
  if (limit.kind.startsWith('five_hour') && newer(found.fiveHour)) found.fiveHour = limit;
  return found;
}

/** 从 start 读到 end，一块一块地找带 quotaLimits 的行；返回 { offset（最后一个完整行之后）, found }。 */
function scanQuota(file, start, end, chunk, found = newFound()) {
  let fd;
  let offset = start;
  try {
    fd = fs.openSync(file, 'r');
    const buffer = Buffer.alloc(Math.min(chunk, Math.max(0, end - start)) || 1);
    while (offset < end) {
      const count = Math.min(chunk, end - offset);
      const read = fs.readSync(fd, buffer, 0, count, offset);
      if (read <= 0) break;
      const data = buffer.subarray(0, read);
      const newline = data.lastIndexOf(0x0a);
      if (newline < 0) {
        // 一整块都没有换行：要么是文件末尾没写完的半行（下次再读），
        // 要么是一行特别长的内容（撞上限的记录都很短，不会是它），跳过。
        if (read < chunk) break;
        offset += read;
        continue;
      }
      const complete = data.subarray(0, newline + 1);
      let at = complete.indexOf(QUOTA_MARKER);
      while (at >= 0) {
        const lineStart = complete.lastIndexOf(0x0a, at) + 1;
        const lineEnd = complete.indexOf(0x0a, at);
        const limit = claudeQuota(complete.subarray(lineStart, lineEnd < 0 ? complete.length : lineEnd));
        if (limit) addQuota(found, limit);
        at = complete.indexOf(QUOTA_MARKER, at + QUOTA_MARKER.length);
      }
      offset += newline + 1;
    }
  } catch {
    /* 读不了就算了，下次再试 */
  } finally {
    if (fd !== undefined) try { fs.closeSync(fd); } catch { /* 忽略 */ }
  }
  return { offset, found };
}

// ---------------------------------------------------------------------------
// Claude 应用自己查到的用量：它每次查用量都往 plan-usage-history.json 追加一笔（同一个账户最多 4.5 分钟一笔，留 30 天）

/** 文件里的键 → 哪个额度（其他的键是别的产品的额度，不显示）。 */
const PLAN_KEYS = [
  { key: 'fh', minutes: 300, name: null },
  { key: 'sd', minutes: 10080, name: null },
  { key: 'so', minutes: 10080, name: '每周 Opus' },
  { key: 'sn', minutes: 10080, name: '每周 Sonnet' },
];
const WEEK = 7 * 86400000;

/** Claude 应用放这个文件的地方（Windows：%APPDATA%\Claude；商店版在 Packages 里）。 */
function planCandidates(home, env = {}) {
  const name = 'plan-usage-history.json';
  if (process.platform === 'darwin' && !env.APPDATA) return [path.join(home, 'Library', 'Application Support', 'Claude', name)];
  const list = [path.join(env.APPDATA || path.join(home, 'AppData', 'Roaming'), 'Claude', name)];
  const packages = path.join(env.LOCALAPPDATA || path.join(home, 'AppData', 'Local'), 'Packages');
  try {
    for (const folder of fs.readdirSync(packages)) {
      if (folder.startsWith('Claude_')) list.push(path.join(packages, folder, 'LocalCache', 'Roaming', 'Claude', name));
    }
  } catch { /* 没有商店版 */ }
  return list;
}

/** 最近的一笔（就是现在登录的账户的）。新格式 {version: 2, samples: [{t, org, u: {fh, sd…}}]}，旧格式 samples: [{t, fh, sd}]。 */
function latestPlanSample(text) {
  let object;
  try { object = JSON.parse(text); } catch { return null; }
  const samples = object && Array.isArray(object.samples) ? object.samples : null;
  if (!samples) return null;
  let best = null;
  for (const sample of samples) {
    if (!sample || typeof sample.t !== 'number') continue;
    if (best && best.time > sample.t) continue;
    const source = sample.u && typeof sample.u === 'object' ? sample.u : sample;
    const values = {};
    for (const { key } of PLAN_KEYS) if (typeof source[key] === 'number') values[key] = source[key];
    best = { time: sample.t, values };
  }
  return best;
}

/** 每周额度每 7 天在同一时间重置：从记下的某一次重置时间，推出 time 之后的下一次。 */
function nextWeekly(time, anchor) {
  return anchor + (Math.floor((time - anchor) / WEEK) + 1) * WEEK;
}

function claudePlan(sample, now, weeklyReset, fiveHour) {
  const windows = [];
  for (const { key, minutes, name } of PLAN_KEYS) {
    if (typeof sample.values[key] !== 'number') continue;
    // 窗口在查之前就开始了：最晚查完一个窗口那么久以后重置。
    // 每周的从撞上限的记录推出准确时间；5 小时的撞过上限才知道准确时间。
    let resetsAt = sample.time + minutes * 60000;
    let resetIsLatest = true;
    if (minutes === 10080 && weeklyReset != null) {
      resetsAt = nextWeekly(sample.time, weeklyReset);
      resetIsLatest = false;
    } else if (minutes === 300 && fiveHour && fiveHour.resetsAt > sample.time && fiveHour.resetsAt <= resetsAt) {
      resetsAt = fiveHour.resetsAt;
      resetIsLatest = false;
    }
    windows.push({ usedPercent: sample.values[key], minutes, resetsAt, name, resetIsLatest });
  }
  return windows.length ? { windows: windows.slice(0, 2), recorded: sample.time } : null;
}

/** 从后往前找最后一条带额度的 token_count（只读额度那几个数，不读对话内容）。 */
function codexLimits(data) {
  let end = data.length;
  while (end > 0) {
    let start = data.lastIndexOf(0x0a, end - 1);
    const line = data.subarray(start + 1, end);
    end = start < 0 ? 0 : start;
    if (!line.length || line.length >= 64000 || line.indexOf(TOKEN_MARKER) < 0 || line.indexOf(LIMITS_MARKER) < 0) continue;
    let object;
    try { object = JSON.parse(line.toString('utf8')); } catch { continue; }
    const payload = object && object.payload;
    const limits = payload && payload.type === 'token_count' ? payload.rate_limits : null;
    if (!limits || typeof limits !== 'object') continue;
    const recorded = (typeof object.timestamp === 'string' && isoDate(object.timestamp)) || 0;
    const windowOf = (key) => {
      const w = limits[key];
      if (!w || typeof w !== 'object' || typeof w.used_percent !== 'number') return null;
      let resetsAt = typeof w.resets_at === 'number' ? w.resets_at * 1000 : null;
      // 旧版 Codex 记的是「还有几秒」
      if (resetsAt == null && typeof w.resets_in_seconds === 'number' && recorded) resetsAt = recorded + w.resets_in_seconds * 1000;
      return { usedPercent: w.used_percent, minutes: typeof w.window_minutes === 'number' ? w.window_minutes : 0, resetsAt };
    };
    const primary = windowOf('primary');
    const secondary = windowOf('secondary');
    if (!primary && !secondary) continue;
    return { primary, secondary, recorded };
  }
  return null;
}

function readTail(file, size, maxBytes) {
  const count = Math.min(size, maxBytes);
  if (count <= 0) return Buffer.alloc(0);
  let fd;
  try {
    fd = fs.openSync(file, 'r');
    const buffer = Buffer.alloc(count);
    const read = fs.readSync(fd, buffer, 0, count, size - count);
    return buffer.subarray(0, read);
  } catch {
    return Buffer.alloc(0);
  } finally {
    if (fd !== undefined) try { fs.closeSync(fd); } catch { /* 忽略 */ }
  }
}

// ---------------------------------------------------------------------------
// Antigravity 的额度：问它在本机跑的服务（只连 127.0.0.1，只读）

const AG_QUOTA_INTERVAL = 60000;
const AG_PATH = '/exa.language_server_pb.LanguageServerService/GetUserStatus';

/** Antigravity 开着时，它的本机服务把端口和访问令牌写在 ~/.gemini/antigravity/daemon/hub_<pid>.json 里；
 *  只认进程还在的那个（关掉以后文件会留下）。 */
function liveHub(home) {
  const folder = path.join(home, '.gemini', 'antigravity', 'daemon');
  let names = [];
  try { names = fs.readdirSync(folder); } catch { return null; }
  let best = null;
  for (const name of names) {
    if (!name.startsWith('hub_') || !name.endsWith('.json')) continue;
    const file = path.join(folder, name);
    const s = stamp(file);
    let object;
    try { object = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { continue; }
    if (!s || !object || !(object.pid > 0) || !(object.httpPort > 0) || typeof object.csrfToken !== 'string' || !object.csrfToken) continue;
    try { process.kill(object.pid, 0); } catch (e) { if (!e || e.code !== 'EPERM') continue; }
    if (!best || best.modified < s.modified) best = { port: object.httpPort, token: object.csrfToken, modified: s.modified };
  }
  return best ? { port: best.port, token: best.token } : null;
}

/** 发一次请求（最多等 3 秒）；成功返回响应文字，否则 null。 */
function fetchHub(hub) {
  return new Promise((resolve) => {
    const body = JSON.stringify({ metadata: { ideName: 'antigravity', extensionName: 'antigravity', locale: 'zh' } });
    const request = http.request({
      host: '127.0.0.1', port: hub.port, path: AG_PATH, method: 'POST', timeout: 3000,
      headers: { 'Content-Type': 'application/json', 'Connect-Protocol-Version': '1', 'X-Codeium-Csrf-Token': hub.token, 'Content-Length': Buffer.byteLength(body) },
    }, (response) => {
      const chunks = [];
      response.on('data', (c) => chunks.push(c));
      response.on('end', () => resolve(response.statusCode === 200 ? Buffer.concat(chunks).toString('utf8') : null));
      response.on('error', () => resolve(null));
    });
    request.on('timeout', () => request.destroy());
    request.on('error', () => resolve(null));
    request.end(body);
  });
}

/** 几个模型共用一份额度：剩的比例和重置时间都一样的算一组，用模型的系列名（Gemini、Claude）叫它。
 *  额度用完时 remainingFraction 是 0，按 protobuf 的规矩不写出来。 */
function agPools(text) {
  let object;
  try { object = JSON.parse(text); } catch { return null; }
  const configs = object && object.userStatus && object.userStatus.cascadeModelConfigData
    && object.userStatus.cascadeModelConfigData.clientModelConfigs;
  if (!Array.isArray(configs)) return null;
  const groups = new Map();
  for (const config of configs) {
    const quota = config && config.quotaInfo;
    if (!quota || typeof quota !== 'object') continue;
    const fraction = typeof quota.remainingFraction === 'number' ? quota.remainingFraction : 0;
    const reset = typeof quota.resetTime === 'string' ? quota.resetTime : '';
    const key = `${fraction}|${reset}`;
    if (!groups.has(key)) groups.set(key, { fraction, reset, families: [] });
    const family = String(config.label || '').split(' ')[0];
    const group = groups.get(key);
    if (family && family !== 'Orchestrator' && !group.families.includes(family)) group.families.push(family);
  }
  return [...groups.values()].map((g) => ({
    name: g.families.length ? g.families.join('/') : '模型',
    remaining: Math.min(1, Math.max(0, g.fraction)),
    resetsAt: isoDate(g.reset),
  }));
}

/** 用得最多的两组。一点没用的那组，Antigravity 给的重置时间只是「从现在算起」，每次问都往后挪，不显示。 */
function antigravityPlan(quota) {
  if (!quota || !Array.isArray(quota.pools) || !quota.pools.length) return null;
  const windows = [...quota.pools].sort((a, b) => a.remaining - b.remaining).slice(0, 2)
    .map((p) => ({ usedPercent: (1 - p.remaining) * 100, minutes: 0, resetsAt: p.remaining >= 1 ? null : p.resetsAt, name: p.name, resetIsLatest: false }));
  return { windows, recorded: quota.fetched };
}

class AIUsageReader {
  /** stateFile：记 Antigravity 每天步数起点的小文件（放在浮窗的数据文件夹里）；null = 不记。 */
  /** agFetch：发给 Antigravity 本机服务的请求（测试时可以换掉）。 */
  constructor({ home, env = {}, stateFile = null, chunkSize = 8 * 1024 * 1024, agFetch = fetchHub } = {}) {
    this.home = home;
    this.claudeRoot = env.CLAUDE_CONFIG_DIR || path.join(home, '.claude');
    this.codexRoot = env.CODEX_HOME || path.join(home, '.codex');
    this.stateFile = stateFile;
    this.chunkSize = chunkSize;
    this.claudeFiles = new Map();
    this.lastClaudeScan = -Infinity;
    this.claudeFound = newFound();
    this.planFiles = [];
    this.lastPlanWalk = -Infinity;
    this.planStamp = null;
    this.planSample = null;
    this.codexCandidates = [];
    this.lastCodexWalk = -Infinity;
    this.codexCache = new Map();
    // 存在浮窗自己数据文件夹里的小文件：Antigravity 每天的步数起点、Claude 每周几点重置
    this.state = { antigravity: newCounter(), claudeWeeklyReset: null, antigravityQuota: null };
    this.agFetch = agFetch;
    this.lastAGFetch = -Infinity;
    /** 正在问 Antigravity 的那次请求（测试时等它）。 */
    this.agPending = null;
    this.lastSave = -Infinity;
    if (stateFile) {
      try {
        const saved = JSON.parse(fs.readFileSync(stateFile, 'utf8'));
        const c = saved && saved.antigravity;
        if (c && typeof c.day === 'string' && c.base && c.last) {
          this.state.antigravity = { day: c.day, base: c.base, last: c.last, from: typeof c.from === 'number' ? c.from : null };
        }
        if (saved && typeof saved.claudeWeeklyReset === 'number') this.state.claudeWeeklyReset = saved.claudeWeeklyReset;
        const q = saved && saved.antigravityQuota;
        if (q && Array.isArray(q.pools) && typeof q.fetched === 'number') this.state.antigravityQuota = q;
      } catch { /* 没有或者坏了：从头数 */ }
    }
  }

  get counter() { return this.state.antigravity; }
  get claudeLatest() { return this.claudeFound.latest; }

  saveState(now) {
    if (!this.stateFile) return;
    this.lastSave = now;
    try {
      const temporary = this.stateFile + '.tmp';
      fs.writeFileSync(temporary, JSON.stringify(this.state), 'utf8');
      fs.renameSync(temporary, this.stateFile);
    } catch { /* 存不了就下次再存 */ }
  }

  /** agRows：AIScanner.antigravityRows()；没有 Antigravity 时是 null。 */
  read(now, agRows) {
    const usage = { claudePresent: false, claudeLimit: null, claudePlan: null, codex: null, antigravity: null, antigravityPlan: null };
    const projects = fs.existsSync(path.join(this.claudeRoot, 'projects'));
    if (projects) {
      this.scanClaude(now);
      usage.claudeLimit = this.claudeLatest;
    }
    usage.claudePlan = this.readClaudePlan(now);
    usage.claudePresent = projects || usage.claudePlan != null;
    usage.codex = this.scanCodex(now);
    if (agRows) usage.antigravity = this.countAntigravity(agRows, now);
    this.refreshAntigravityQuota(now);
    usage.antigravityPlan = antigravityPlan(this.state.antigravityQuota);
    return usage;
  }

  // ---- Claude：找最近一笔「撞到上限」的记录

  scanClaude(now) {
    if (now - this.lastClaudeScan < CLAUDE_INTERVAL) return;
    this.lastClaudeScan = now;
    const projects = path.join(this.claudeRoot, 'projects');
    const seen = new Set();
    let folders = [];
    try { folders = fs.readdirSync(projects); } catch { /* 没有 */ }
    for (const folder of folders) {
      let names = [];
      try { names = fs.readdirSync(path.join(projects, folder)); } catch { continue; }
      for (const name of names) {
        if (!name.endsWith('.jsonl')) continue;
        const file = path.join(projects, folder, name);
        const s = stamp(file);
        if (!s || now - s.modified >= CLAUDE_LOOKBACK) continue;
        seen.add(file);
        let entry = this.claudeFiles.get(file) || { offset: 0, found: newFound() };
        if (s.size < entry.offset) entry = { offset: 0, found: newFound() }; // 文件被重写了：从头再来
        if (s.size > entry.offset) {
          const result = scanQuota(file, entry.offset, s.size, this.chunkSize, entry.found);
          entry = { offset: result.offset, found: result.found };
        }
        this.claudeFiles.set(file, entry);
      }
    }
    for (const file of [...this.claudeFiles.keys()]) if (!seen.has(file)) this.claudeFiles.delete(file);
    const all = newFound();
    for (const entry of this.claudeFiles.values()) {
      for (const limit of [entry.found.latest, entry.found.weekly, entry.found.fiveHour]) if (limit) addQuota(all, limit);
    }
    this.claudeFound = all;
    // 记下每周几点重置（对话记录过一阵就不看了，所以存起来）
    if (all.weekly && all.weekly.resetsAt > (this.state.claudeWeeklyReset || -Infinity)) {
      this.state.claudeWeeklyReset = all.weekly.resetsAt;
      this.saveState(now);
    }
  }

  // ---- Antigravity 的额度（请求在后台跑，回来以后下一次 read 就用上）

  refreshAntigravityQuota(now) {
    if (this.agPending || now - this.lastAGFetch < AG_QUOTA_INTERVAL) return;
    const hub = liveHub(this.home);
    if (!hub) return;
    this.lastAGFetch = now;
    this.agPending = Promise.resolve()
      .then(() => this.agFetch(hub))
      .then((text) => {
        const pools = text ? agPools(text) : null;
        if (!pools) return;
        const old = this.state.antigravityQuota;
        const changed = !old || JSON.stringify(old.pools) !== JSON.stringify(pools);
        this.state.antigravityQuota = { pools, fetched: now };
        if (changed || now - this.lastSave >= 600000) this.saveState(now);
      })
      .catch(() => {})
      .finally(() => { this.agPending = null; });
  }

  // ---- Claude 应用自己查到的用量

  readClaudePlan(now) {
    if (now - this.lastPlanWalk >= CLAUDE_INTERVAL) {
      this.lastPlanWalk = now;
      this.planFiles = planCandidates(this.home, this.env);
    }
    let file = null;
    let fileStamp = null;
    for (const candidate of this.planFiles) {
      const s = stamp(candidate);
      if (s && (!fileStamp || s.modified > fileStamp.modified)) { file = candidate; fileStamp = s; }
    }
    const key = file ? `${file}|${fileStamp.size}|${fileStamp.modified}` : null;
    if (key !== this.planStamp) {
      this.planStamp = key;
      let text = null;
      try { text = file ? fs.readFileSync(file, 'utf8') : null; } catch { text = null; }
      this.planSample = text ? latestPlanSample(text) : null;
    }
    if (!this.planSample) return null;
    return claudePlan(this.planSample, now, this.state.claudeWeeklyReset, this.claudeFound.fiveHour);
  }

  // ---- Codex：最近写过的对话记录里，最后一条带额度的 token_count

  scanCodex(now) {
    if (now - this.lastCodexWalk >= CODEX_INTERVAL) {
      this.lastCodexWalk = now;
      const files = [];
      const walk = (dir, depth) => {
        let entries;
        try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
        for (const e of entries) {
          const full = path.join(dir, e.name);
          if (e.isDirectory()) { if (depth < 4) walk(full, depth + 1); continue; }
          if (!e.name.startsWith('rollout-') || !e.name.endsWith('.jsonl')) continue;
          const s = stamp(full);
          if (s) files.push({ file: full, modified: s.modified });
        }
      };
      walk(path.join(this.codexRoot, 'sessions'), 0);
      walk(path.join(this.codexRoot, 'archived_sessions'), 0);
      files.sort((a, b) => b.modified - a.modified);
      this.codexCandidates = files.slice(0, 4).map((f) => f.file);
      for (const key of [...this.codexCache.keys()]) if (!this.codexCandidates.includes(key)) this.codexCache.delete(key);
    }
    let best = null;
    for (const file of this.codexCandidates) {
      const s = stamp(file);
      if (!s) continue;
      const cached = this.codexCache.get(file);
      if (!cached || cached.size !== s.size || cached.modified !== s.modified) {
        this.codexCache.set(file, { size: s.size, modified: s.modified, limits: codexLimits(readTail(file, s.size, TAIL_WINDOW)) });
      }
      const limits = this.codexCache.get(file).limits;
      if (limits && (!best || best.recorded < limits.recorded)) best = limits;
    }
    return best;
  }

  // ---- Antigravity：今天的对话数和步数

  countAntigravity(rows, now) {
    const counts = {};
    for (const row of rows) counts[row.id] = row.steps;
    const before = JSON.stringify(this.counter);
    const newDay = updateCounter(this.counter, counts, dayString(now), now);
    if (JSON.stringify(this.counter) !== before && (newDay || now - this.lastSave >= 60000)) this.saveState(now);
    const start = startOfDay(now);
    const conversations = rows.filter((r) => !r.nested && r.modified != null && r.modified >= start).length;
    return { conversations, steps: stepsToday(this.counter, counts), stepsSince: this.counter.from };
  }
}

// ---------------------------------------------------------------------------
// 调试截图用的示例

function usageDemo(now = Date.now(), claudeLimited = false) {
  return {
    claudePresent: true,
    claudeLimit: claudeLimited ? { status: 'rejected', kind: 'seven_day', resetsAt: now + 2 * 86400000 + 3600000, recorded: now - 600000 } : null,
    claudePlan: {
      windows: [
        { usedPercent: 22, minutes: 300, resetsAt: now + 3 * 3600000 + 1200000, name: null },
        { usedPercent: 46, minutes: 10080, resetsAt: now + 4 * 86400000 + 5 * 3600000, name: null },
      ],
      recorded: now - 420000,
    },
    codex: {
      primary: { usedPercent: 38, minutes: 300, resetsAt: now + 2 * 3600000 + 900000 },
      secondary: { usedPercent: 81, minutes: 10080, resetsAt: now + 3 * 86400000 },
      recorded: now - 5 * 3600000 - 300000,
    },
    antigravity: { conversations: 3, steps: 126, stepsSince: null },
    antigravityPlan: {
      windows: [
        { usedPercent: 64, minutes: 0, resetsAt: now + 20 * 3600000, name: 'Gemini', resetIsLatest: false },
        { usedPercent: 12, minutes: 0, resetsAt: now + 5 * 3600000 + 600000, name: 'Claude', resetIsLatest: false },
      ],
      recorded: now - 40000,
    },
  };
}

module.exports = {
  AIUsageReader, windowName, when, currentWindow, resetText, claudeKind, claudeText, isActive, antigravityText, moment,
  label, age, resetLine, staleNote, remaining, newFound, addQuota, planCandidates, latestPlanSample, nextWeekly, claudePlan,
  liveHub, fetchHub, agPools, antigravityPlan, AG_PATH,
  newCounter, updateCounter, stepsToday, scanQuota, claudeQuota, codexLimits, usageDemo, dayString,
};
