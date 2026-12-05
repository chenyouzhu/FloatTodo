'use strict';
// 资源监控：本机的 CPU / GPU / 内存 / 磁盘，加上服务器列表里每台机器的使用情况。和 Mac 版同样的规则：
// 服务器用系统自带的 ssh 和你 .ssh\config 里已有的配置，只跑一段只读的小脚本（读 /proc、df、nvidia-smi）。
// 点开某一样时还能看是哪些程序（本机）、哪些用户（服务器）在用。

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, execFile } = require('child_process');
const { EventEmitter } = require('events');

// ---------------------------------------------------------------------------
// 数据

function emptyStats() {
  // consumers：本机是各程序，服务器是各用户；null = 还没统计出来（本机只在点开详情时才统计）。
  return { cpu: null, memoryUsed: null, memoryTotal: null, disks: [], homeMount: null, load: null, cores: null, gpus: [], consumers: null };
}

/** 点开一个数看的是哪一样。 */
const RESOURCES = ['cpu', 'gpu', 'memory', 'disk'];

/** 本机上的一个程序，或者服务器上的一个用户，各占了多少。
 *  cpu：用了几个核（1 = 一个核满载）；gpu：本机是 GPU 忙于它的时间占比，服务器是它在各张卡上的占用率之和，null = 读不到；
 *  gpuMemory / gpuCards：服务器上占的显存、在用哪几张卡；diskRead / diskWrite：本机每秒读写多少字节。 */
function usageEntry(name, fields = {}) {
  return { name, cpu: 0, memory: 0, gpu: null, gpuMemory: 0, gpuCards: [], diskRead: 0, diskWrite: 0, processes: 0, ...fields };
}

/** 按某一样从多到少排时用的数。 */
function amount(entry, resource) {
  switch (resource) {
    case 'cpu': return entry.cpu || 0;
    case 'memory': return entry.memory || 0;
    case 'gpu': return entry.gpuMemory > 0 ? entry.gpuMemory : (entry.gpu || 0);
    case 'disk': return (entry.diskRead || 0) + (entry.diskWrite || 0);
    default: return 0;
  }
}

// 太小的不列：半个百分点的一个核、1 MB 内存……
const FLOOR = { cpu: 0.005, memory: 1048576, gpu: 0.0005, disk: 1 };
const byName = (a, b) => (a.name < b.name ? -1 : a.name > b.name ? 1 : 0);

/** 这一样占得最多的几个程序 / 用户。 */
function topConsumers(stats, resource, limit = 5) {
  return (stats.consumers || [])
    .filter((e) => amount(e, resource) >= FLOOR[resource])
    .sort((a, b) => amount(b, resource) - amount(a, resource) || byName(a, b))
    .slice(0, limit);
}

/** 本机 GPU 那一格显示的数：最忙的那块 GPU。 */
function gpuFraction(stats) {
  return stats.gpus && stats.gpus.length ? Math.max(...stats.gpus.map((g) => g.utilization)) : null;
}

const diskTotal = (d) => d.used + d.available;
/** 和 df 的「已用%」同一个算法。 */
const diskFraction = (d) => (diskTotal(d) > 0 ? d.used / diskTotal(d) : 0);

function memoryFraction(stats) {
  if (stats.memoryUsed == null || !(stats.memoryTotal > 0)) return null;
  return stats.memoryUsed / stats.memoryTotal;
}

/** 一行里显示的那块盘：主目录所在的盘，没有就用系统盘。 */
function primaryDisk(stats) {
  const disks = stats.disks || [];
  return disks.find((d) => d.mount === stats.homeMount) || disks.find((d) => d.mount === '/') || disks[0] || null;
}

const copyEntries = (list) => (list ? list.map((e) => ({ ...e, gpuCards: [...(e.gpuCards || [])] })) : null);

function copyStats(stats) {
  return { ...stats, disks: stats.disks.map((d) => ({ ...d })), gpus: stats.gpus.map((g) => ({ ...g })), consumers: copyEntries(stats.consumers) };
}

// ---------------------------------------------------------------------------
// 本机

/** 读这台电脑自己的 CPU、内存、磁盘。都是系统公开的计数，不需要任何权限。（GPU 和各程序见下面的 WinCounters / PSPrograms。） */
class LocalSampler {
  constructor() {
    this.previous = null;
    this.lastCPU = null;
    this.disk = null;
    this.diskCheckedAt = -Infinity;
  }

  sample(now = Date.now()) {
    const stats = emptyStats();
    const ticks = LocalSampler.cpuTicks();
    if (ticks) {
      // 两次读数之间计数没变（采得太快）时，沿用上一次的结果。
      if (this.previous) {
        const total = ticks.total - this.previous.total;
        const busy = ticks.busy - this.previous.busy;
        if (total > 0 && busy >= 0) this.lastCPU = Math.min(1, busy / total);
      }
      if (!this.previous || ticks.total !== this.previous.total) this.previous = ticks;
      stats.cpu = this.lastCPU;
    }
    const memory = LocalSampler.memory();
    if (memory) {
      stats.memoryUsed = memory.used;
      stats.memoryTotal = memory.total;
    }
    // 磁盘变化慢，半分钟看一次就够。
    if (now - this.diskCheckedAt >= 30000 || !this.disk) {
      this.diskCheckedAt = now;
      this.disk = LocalSampler.disk();
    }
    if (this.disk) {
      stats.disks = [{ ...this.disk }];
      stats.homeMount = this.disk.mount;
    }
    // Windows 没有「负载」这个数（os.loadavg 总是 0），就不显示。
    if (process.platform !== 'win32') {
      const load = os.loadavg()[0];
      if (Number.isFinite(load)) stats.load = load;
    }
    const cores = os.cpus().length;
    stats.cores = cores > 0 ? cores : null;
    return stats;
  }

  /** 开机以来 CPU 忙 / 总共走过的时间；两次相减就是这段时间的占用率。 */
  static cpuTicks() {
    const cpus = os.cpus();
    if (!cpus || !cpus.length) return null;
    let busy = 0;
    let total = 0;
    for (const { times } of cpus) {
      const b = times.user + times.nice + times.sys + times.irq;
      busy += b;
      total += b + times.idle;
    }
    return { busy, total };
  }

  /** 已用内存 = 总量 − 可用（Windows 上和任务管理器的「使用中」差不多）。 */
  static memory() {
    const total = os.totalmem();
    if (!(total > 0)) return null;
    const free = os.freemem();
    return { used: Math.max(0, Math.min(total, total - free)), total };
  }

  /** 主目录所在的盘（Windows 上一般是 C:）。 */
  static disk() {
    try {
      const home = os.homedir();
      const s = fs.statfsSync(home);
      const size = Number(s.blocks) * Number(s.bsize);
      const available = Number(s.bavail) * Number(s.bsize);
      if (!(size > 0)) return null;
      const mount = process.platform === 'win32' ? (path.parse(home).root.replace(/[\\/]+$/, '') || 'C:') : '/';
      return { mount, used: Math.max(0, size - available), available: Math.max(0, Math.min(available, size)) };
    } catch {
      return null;
    }
  }
}

const DIGITS = /^\d+$/;
const NUMBER = /^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/;
const toNumber = (text) => (NUMBER.test(String(text).trim()) ? Number(String(text).trim()) : null);

/** 可执行文件 → 显示的名字：Mac 上在某个 .app 里面的算作那个应用；Windows 的进程名去掉「#2」这种编号；其余用文件名。 */
function programName(file) {
  const text = String(file || '').trim();
  const app = /^(.*?\.app)(\/|$)/.exec(text);
  if (app) return app[1].split('/').pop().replace(/\.app$/, '') || text;
  const last = text.split(/[\\/]/).pop() || text;
  return last.replace(/#\d+$/, '').replace(/\.exe$/i, '');
}

/** ps 的输出（Mac / Linux 上开发时用）：「进程号 CPU%（一个核 = 100）常驻内存KB 可执行文件路径」，路径里可以有空格。 */
function parsePS(text) {
  const rows = [];
  for (const line of String(text).split('\n')) {
    const m = /^\s*(\d+)\s+([\d.]+)\s+(\d+)\s+(.+?)\s*$/.exec(line);
    if (m) rows.push({ pid: Number(m[1]), cpu: Number(m[2]), rss: Number(m[3]), file: m[4] });
  }
  return rows;
}

/** 同一个程序的多个进程算在一起。 */
function programsFromPS(text) {
  const map = new Map();
  for (const row of parsePS(text)) {
    if (row.file === '/bin/ps' || row.file === 'ps') continue; // 统计时临时开的 ps 不算
    const name = programName(row.file);
    const e = map.get(name) || usageEntry(name);
    e.cpu += Math.max(0, row.cpu) / 100;
    e.memory += row.rss * 1024;
    e.processes += 1;
    map.set(name, e);
  }
  return [...map.values()].sort(byName);
}

/** Mac / Linux 上开发时：点开本机详情后，每次采样顺便跑一下 ps（不等它，下一次用结果）。 */
class PSPrograms {
  constructor() { this.latest = null; this.busy = false; }

  poll() {
    if (this.busy) return;
    this.busy = true;
    const options = { timeout: 5000, maxBuffer: 16 * 1024 * 1024, env: { ...process.env, LC_ALL: 'C' } };
    execFile(fs.existsSync('/bin/ps') ? '/bin/ps' : 'ps', ['-axo', 'pid=,pcpu=,rss=,comm='], options, (error, stdout) => {
      this.busy = false;
      if (!error) this.latest = programsFromPS(stdout);
    });
  }
}

// ---------------------------------------------------------------------------
// Windows 本机的 GPU 和各程序：用系统自带的 PowerShell 读性能计数（WMI 里的类名不随系统语言变，中文系统也能读）。
// 小助手一直开着（显示 GPU 那一格要用），每 3 秒回一轮；点开本机详情时换成连各程序一起读的那一种。

/** 小助手的输出（用 Tab 分隔）：
 *   g <引擎名> <占用%>                         每个进程在每个 GPU 引擎上的占用（引擎名里带进程号、哪块显卡）
 *   m <显卡名> <独占显存字节> <共享显存字节>
 *   @programs                                  下面是各进程（只在要看各程序时）
 *   p <进程号> <进程名> <CPU%（一个核 = 100）> <私有内存字节> <每秒读字节> <每秒写字节>
 *   @end */
const ENGINE = /^pid_(\d+)_luid_(0x[0-9a-f]+_0x[0-9a-f]+)_phys_(\d+)_eng_(\d+)_engtype_/i;
const ADAPTER = /luid_(0x[0-9a-f]+_0x[0-9a-f]+)_phys_(\d+)/i;

class CounterParser {
  constructor() { this.reset(); }

  reset() {
    this.engines = [];
    this.memory = [];
    this.procs = [];
    this.programs = false;
  }

  /** 一轮读完返回 { gpus, programs }（programs 为 null 表示这一轮没读各程序）。 */
  feed(rawLine) {
    const parts = String(rawLine).replace(/\r$/, '').split('\t');
    switch (parts[0]) {
      case 'g': {
        const value = toNumber(parts[2]);
        if (parts[1] && value != null) this.engines.push({ name: parts[1], value });
        break;
      }
      case 'm': {
        const dedicated = toNumber(parts[2]);
        const shared = toNumber(parts[3]);
        if (parts[1] && (dedicated != null || shared != null)) this.memory.push({ name: parts[1], dedicated: dedicated || 0, shared: shared || 0 });
        break;
      }
      case '@programs':
        this.programs = true;
        break;
      case 'p': {
        if (parts.length < 7 || !DIGITS.test(parts[1])) break;
        const [cpu, memory, read, write] = parts.slice(3, 7).map(toNumber);
        this.procs.push({ pid: Number(parts[1]), name: parts[2], cpu: cpu || 0, memory: memory || 0, read: read || 0, write: write || 0 });
        break;
      }
      case '@end': {
        const result = summarizeCounters(this);
        this.reset();
        return result;
      }
      default:
        break;
    }
    return null;
  }
}

/** 每个引擎的占用 = 各进程加起来；每块显卡的占用 = 最忙的那个引擎（和任务管理器一样）。各程序的 GPU = 它最忙的那个引擎。 */
function summarizeCounters({ engines, memory, procs, programs }) {
  const adapters = new Map(); // 显卡 → { engines: Map(引擎 → 占用), memoryUsed }
  const adapter = (key) => {
    if (!adapters.has(key)) adapters.set(key, { engines: new Map(), memoryUsed: 0 });
    return adapters.get(key);
  };
  const perPid = new Map(); // 进程号 → Map(引擎 → 占用)
  for (const e of engines) {
    const m = ENGINE.exec(e.name);
    if (!m) continue;
    const key = `${m[2]}_${m[3]}`.toLowerCase();
    const engine = `${key}_${m[4]}`;
    const a = adapter(key);
    a.engines.set(engine, (a.engines.get(engine) || 0) + Math.max(0, e.value));
    if (!perPid.has(m[1])) perPid.set(m[1], new Map());
    const p = perPid.get(m[1]);
    p.set(engine, (p.get(engine) || 0) + Math.max(0, e.value));
  }
  for (const m of memory) {
    const match = ADAPTER.exec(m.name);
    if (!match) continue;
    adapter(`${match[1]}_${match[2]}`.toLowerCase()).memoryUsed = m.dedicated > 0 ? m.dedicated : m.shared;
  }
  const gpus = [...adapters.keys()].sort().map((key) => {
    const a = adapters.get(key);
    const busiest = Math.max(0, ...a.engines.values());
    return { utilization: Math.min(1, busiest / 100), memoryUsed: a.memoryUsed, memoryTotal: 0 };
  });
  let list = null;
  if (programs) {
    const map = new Map();
    for (const p of procs) {
      if (p.pid === 0) continue; // 「空闲」和「合计」
      const name = programName(p.name);
      const e = map.get(name) || usageEntry(name, { gpu: 0 });
      e.cpu += Math.max(0, p.cpu) / 100;
      e.memory += Math.max(0, p.memory);
      e.diskRead += Math.max(0, p.read);
      e.diskWrite += Math.max(0, p.write);
      const engineUse = perPid.get(String(p.pid));
      if (engineUse) e.gpu = Math.min(1, e.gpu + Math.max(0, ...engineUse.values()) / 100);
      e.processes += 1;
      map.set(name, e);
    }
    list = [...map.values()].sort(byName);
  }
  return { gpus, programs: list };
}

function powershellPath() {
  const builtIn = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  return fs.existsSync(builtIn) ? builtIn : 'powershell.exe';
}

/** 小助手本身。浮窗退出后它自己也退出；只读，不改任何东西。programs：要不要连各程序一起读。 */
function countersScript(parentPid, programs) {
  return `$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$parent = ${Number(parentPid) || 0}
$programs = ${programs ? '$true' : '$false'}
$first = $true
while ($true) {
  if (-not (Get-Process -Id $parent)) { exit 0 }
  $out = New-Object System.Text.StringBuilder
  foreach ($e in @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine)) {
    [void]$out.AppendLine("g\`t" + $e.Name + "\`t" + $e.UtilizationPercentage)
  }
  foreach ($m in @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUAdapterMemory)) {
    [void]$out.AppendLine("m\`t" + $m.Name + "\`t" + $m.DedicatedUsage + "\`t" + $m.SharedUsage)
  }
  if ($programs) {
    $list = @(Get-CimInstance Win32_PerfFormattedData_PerfProc_Process)
    # 第一次读到的「每秒」都是 0：只当起点，不报。
    if (-not $first) {
      [void]$out.AppendLine('@programs')
      foreach ($p in $list) {
        if ($p.IDProcess -eq 0) { continue }
        [void]$out.AppendLine("p\`t" + $p.IDProcess + "\`t" + $p.Name + "\`t" + $p.PercentProcessorTime + "\`t" + $p.WorkingSetPrivate + "\`t" + $p.IOReadBytesPersec + "\`t" + $p.IOWriteBytesPersec)
      }
    }
  }
  $first = $false
  [void]$out.AppendLine('@end')
  [Console]::Out.Write($out.ToString())
  [Console]::Out.Flush()
  Start-Sleep -Seconds 3
}
`;
}

/** Windows 上的小助手：一直开着；要看各程序时重开成连各程序一起读的那种。读不到（比如没有显卡计数）就什么也不显示。 */
class WinCounters {
  constructor({ spawnHelper = null } = {}) {
    this.spawnHelper = spawnHelper;
    this.child = null;
    this.programs = false;
    this.latest = null;
    this.failures = 0;
    this.retryTimer = null;
    this.stopped = true;
  }

  start(programs) {
    programs = !!programs;
    if (!this.stopped && this.child && this.programs === programs) return;
    this.stopped = false;
    this.programs = programs;
    if (this.latest) this.latest = { gpus: this.latest.gpus, programs: null };
    this.kill();
    this.launch();
  }

  stop() {
    this.stopped = true;
    clearTimeout(this.retryTimer);
    this.kill();
    this.latest = null;
  }

  kill() {
    const child = this.child;
    this.child = null;
    if (child) { try { child.kill(); } catch { /* 已经没了 */ } }
  }

  launch() {
    clearTimeout(this.retryTimer);
    if (this.stopped || this.failures >= 5) return;
    const script = countersScript(process.pid, this.programs);
    let child;
    try {
      child = this.spawnHelper ? this.spawnHelper(script)
        : spawn(powershellPath(), ['-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(script, 'utf16le').toString('base64')],
          { windowsHide: true, stdio: ['ignore', 'pipe', 'ignore'] });
    } catch {
      this.failures = 5;
      return;
    }
    this.child = child;
    const parser = new CounterParser();
    let buffer = '';
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk) => {
      if (child !== this.child) return;
      buffer += chunk;
      if (buffer.length > 4000000) buffer = '';
      let newline;
      while ((newline = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, newline);
        buffer = buffer.slice(newline + 1);
        const result = parser.feed(line);
        if (result) {
          this.failures = 0;
          // 还没轮到报各程序的那一轮：先留着上一轮的。
          this.latest = { gpus: result.gpus, programs: result.programs || (this.programs && this.latest ? this.latest.programs : null) };
        }
      }
    });
    child.on('error', () => { if (child === this.child) { this.child = null; this.failures = 5; } });
    child.on('exit', () => {
      if (child !== this.child) return;
      this.child = null;
      this.failures += 1;
      // 意外退出：过一会儿再开（连着失败几次就算了）。
      if (!this.stopped) this.retryTimer = setTimeout(() => this.launch(), 30000);
    });
  }
}

// ---------------------------------------------------------------------------
// 服务器

/** 把服务器那头回传的文字一行行喂进来，收齐一轮就给出一份数据。 */
class RemoteStatsParser {
  constructor() {
    this.previous = null;
    this.stats = emptyStats();
    this.disks = [];
    this.gpus = [];
    this.users = [];
    this.gpuUsers = [];
    this.lastUsers = null;
    this.lastGPUUsers = null;
  }

  /** 各用户的 CPU / 内存（10 秒一报）和显卡（30 秒一报）合到一起。CPU / 内存报过一次才算统计出来了。 */
  mergedUsers() {
    if (!this.lastUsers) return null;
    const merged = new Map();
    for (const u of this.lastUsers) merged.set(u.name, { ...u, gpuCards: [...u.gpuCards] });
    for (const g of this.lastGPUUsers || []) {
      const e = merged.get(g.name) || usageEntry(g.name);
      e.gpu = g.gpu;
      e.gpuMemory = g.gpuMemory;
      e.gpuCards = [...g.gpuCards];
      merged.set(g.name, e);
    }
    return [...merged.values()].sort(byName);
  }

  feed(rawLine) {
    const line = String(rawLine).replace(/\r$/, '').trim();
    const parts = line.split(/[ \t]+/).filter(Boolean);
    const key = parts[0];
    if (!key) return null;
    const stats = this.stats;
    switch (key) {
      case '@tick':
        this.disks = [];
        this.gpus = [];
        this.users = [];
        this.gpuUsers = [];
        break;
      case 'cpu': {
        // /proc/stat 第一行：user nice system idle iowait irq softirq steal …
        const values = parts.slice(1).filter((p) => DIGITS.test(p)).map(Number);
        if (values.length < 4) break;
        const at = (i) => (i < values.length ? values[i] : 0);
        const busy = at(0) + at(1) + at(2) + at(5) + at(6) + at(7);
        const total = busy + at(3) + at(4);
        const previous = this.previous;
        if (previous && total > previous.total && busy >= previous.busy) {
          stats.cpu = Math.min(1, (busy - previous.busy) / (total - previous.total));
        }
        this.previous = { busy, total };
        break;
      }
      case 'ncpu':
        if (parts.length > 1 && DIGITS.test(parts[1])) stats.cores = Number(parts[1]);
        break;
      case 'load':
        if (parts.length > 1) { const v = toNumber(parts[1]); if (v != null) stats.load = v; }
        break;
      case 'MemTotal:':
        if (parts.length > 1 && DIGITS.test(parts[1])) stats.memoryTotal = Number(parts[1]) * 1024;
        break;
      case 'MemAvailable:':
        if (parts.length > 1 && DIGITS.test(parts[1]) && stats.memoryTotal != null) {
          const available = Number(parts[1]) * 1024;
          stats.memoryUsed = stats.memoryTotal > available ? stats.memoryTotal - available : 0;
        }
        break;
      case 'home':
        if (parts.length > 1) stats.homeMount = parts.slice(1).join(' ');
        break;
      case 'disk': {
        // disk <总 KB> <已用 KB> <可用 KB> <挂载点>
        if (parts.length < 5 || !DIGITS.test(parts[2]) || !DIGITS.test(parts[3])) break;
        const mount = parts.slice(4).join(' ');
        if (!this.disks.some((d) => d.mount === mount)) {
          this.disks.push({ mount, used: Number(parts[2]) * 1024, available: Number(parts[3]) * 1024 });
        }
        break;
      }
      case 'gpu': {
        // gpu <占用%>, <已用显存 MiB>, <总显存 MiB>
        const numbers = line.slice(3).split(',').map(toNumber);
        if (numbers.length < 3 || numbers[1] == null || numbers[2] == null) break;
        this.gpus.push({
          utilization: Math.min(1, Math.max(0, (numbers[0] || 0) / 100)),
          memoryUsed: Math.max(0, numbers[1]) * 1048576,
          memoryTotal: Math.max(0, numbers[2]) * 1048576,
        });
        break;
      }
      case 'uu': {
        // uu <用户> <用了几个核> <常驻内存 KB> <进程数>
        const cores = parts.length >= 5 ? toNumber(parts[2]) : null;
        if (cores == null || !DIGITS.test(parts[3])) break;
        this.users.push(usageEntry(userName(parts[1]), {
          cpu: Math.max(0, cores), memory: Number(parts[3]) * 1024, processes: DIGITS.test(parts[4]) ? Number(parts[4]) : 0,
        }));
        break;
      }
      case '@users':
        this.lastUsers = this.users;
        this.users = [];
        break;
      case 'gu': {
        // gu <用户> <显存 MiB> <各卡占用%之和，读不到是 -> <卡号,卡号，没有是 ->
        const mib = parts.length >= 5 ? toNumber(parts[2]) : null;
        if (mib == null) break;
        const sm = toNumber(parts[3]);
        const cards = parts[4] === '-' ? [] : parts[4].split(',').filter((c) => DIGITS.test(c)).map(Number);
        this.gpuUsers.push(usageEntry(userName(parts[1]), {
          gpu: sm == null ? null : Math.max(0, sm) / 100, gpuMemory: Math.max(0, mib) * 1048576, gpuCards: cards,
        }));
        break;
      }
      case '@slow':
        stats.disks = this.disks;
        stats.gpus = this.gpus;
        this.lastGPUUsers = this.gpuUsers;
        this.gpuUsers = [];
        break;
      case '@end':
        stats.consumers = this.mergedUsers();
        return copyStats(stats);
      default:
        break;
    }
    return null;
  }
}

/** 进程的主人在系统里找不到（比如容器里跑的程序）时，服务器那头写的是「?」。 */
const userName = (raw) => (raw === '?' ? '未知用户' : raw);

/** 在服务器上循环执行：每 5 秒报一次 CPU / 内存，每 10 秒报一次各用户占的 CPU / 内存
 *  （读 /proc 里每个进程的计数，隔 1 秒读两次相减），每 30 秒报一次磁盘、显卡和各用户占的显卡。
 *  最多跑一小时就自己退出（浮窗会自动重连），这样即使连接异常断开也不会留下常驻进程。 */
const REMOTE_SCRIPT = `export LC_ALL=C
n=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo)
hz=$(getconf CLK_TCK 2>/dev/null || echo 100)
pg=$(getconf PAGESIZE 2>/dev/null || echo 4096)
owners() { ps -eo pid=,user:32= 2>/dev/null | sed 's/^/u /'; }
users() {
  {
    owners
    echo "t $(cut -d ' ' -f 1 /proc/uptime)"
    cat /proc/[0-9]*/stat 2>/dev/null | sed 's/^/a /'
    sleep 1
    echo "t $(cut -d ' ' -f 1 /proc/uptime)"
    cat /proc/[0-9]*/stat 2>/dev/null | sed 's/^/b /'
  } | awk -v hz="$hz" -v pg="$pg" '
    $1 == "u" { owner[$2] = $3; next }
    $1 == "t" { if (t0 == "") t0 = $2; else t1 = $2; next }
    {
      pid = $2; s = $0; sub(/^.*\\) /, "", s); split(s, f, " ")
      t = f[12] + f[13]
      if ($1 == "a") { first[pid] = t; next }
      if (!(pid in owner)) next
      u = owner[pid]
      if ((pid in first) && t > first[pid]) ticks[u] += t - first[pid]
      rss[u] += f[22] * pg
      procs[u]++
    }
    END {
      w = t1 - t0
      if (w <= 0) w = 1
      for (u in procs) printf "uu %s %.2f %.0f %d\\n", u, ticks[u] / hz / w, rss[u] / 1024, procs[u]
    }'
  echo "@users"
}
gpuusers() {
  {
    owners
    nvidia-smi --query-gpu=index,uuid --format=csv,noheader 2>/dev/null | sed 's/^/i /'
    nvidia-smi --query-compute-apps=gpu_uuid,pid,used_memory --format=csv,noheader,nounits 2>/dev/null | sed 's/^/c /'
    nvidia-smi pmon -c 1 -s u 2>/dev/null | sed 's/^/p /'
  } | awk '
    function who(pid) { return (pid in owner) ? owner[pid] : "?" }
    function addcard(u, c) { if (c == "" || ((u, c) in on)) return; on[u, c] = 1; cards[u] = (cards[u] == "") ? c : cards[u] "," c }
    { gsub(/,/, " ") }
    $1 == "u" { owner[$2] = $3; next }
    $1 == "i" { card[$3] = $2; next }
    $1 == "c" && $3 ~ /^[0-9]+$/ { u = who($3); mem[u] += ($4 ~ /^[0-9]+$/) ? $4 : 0; addcard(u, card[$2]); next }
    $1 == "p" && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ { u = who($3); mem[u] += 0; addcard(u, $2); if ($5 ~ /^[0-9]+$/) { sm[u] += $5; busy[u] = 1 } }
    END { for (u in mem) printf "gu %s %d %s %s\\n", u, mem[u], (u in busy) ? sm[u] : "-", (cards[u] == "") ? "-" : cards[u] }'
}
head -n 1 /proc/stat
sleep 1
i=0
while [ $i -lt 720 ]; do
  echo "@tick $i"
  head -n 1 /proc/stat
  echo "ncpu $n"
  echo "load $(cat /proc/loadavg)"
  grep -E '^(MemTotal|MemAvailable):' /proc/meminfo
  pause=5
  if [ $((i % 2)) -eq 0 ]; then
    users
    pause=4
  fi
  if [ $((i % 6)) -eq 0 ]; then
    echo "home $(df -kP "$HOME" 2>/dev/null | awk 'NR==2 {print $6}')"
    df -kP -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | awk 'NR>1 && $2 > 0 {print "disk", $2, $3, $4, $6}'
    if command -v nvidia-smi >/dev/null 2>&1; then
      nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null | sed 's/^/gpu /'
      gpuusers
    fi
    echo "@slow"
  fi
  echo "@end"
  i=$((i+1))
  sleep $pause
done
`;

/** 主机名只允许字母、数字和 . _ - @ :，而且不能以 - 开头（避免被 ssh 当成选项）。 */
function isValidHost(host) {
  if (typeof host !== 'string' || !host || host.length > 255 || host.startsWith('-')) return false;
  return /^[A-Za-z0-9._\-@:]+$/.test(host);
}

/** 系统自带的 ssh：Windows 10 1809 以后自带 OpenSSH 客户端；没有就用 PATH 里的（比如 Git 带的）。 */
function findSSH() {
  if (process.platform === 'win32') {
    const builtIn = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'OpenSSH', 'ssh.exe');
    return fs.existsSync(builtIn) ? builtIn : 'ssh.exe';
  }
  return fs.existsSync('/usr/bin/ssh') ? '/usr/bin/ssh' : 'ssh';
}

function sshArguments(host) {
  // BatchMode：绝不弹密码询问，登不上就直接报失败。ControlPath=none：不碰你已有的共享连接。
  return ['-T', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10',
    '-o', 'ServerAliveInterval=10', '-o', 'ServerAliveCountMax=2',
    '-o', 'ControlMaster=no', '-o', 'ControlPath=none', '-o', 'LogLevel=ERROR',
    '--', host, '/bin/sh'];
}

/** 把 ssh 的报错换成一句人话。 */
function describeSSHError(errorText) {
  const text = String(errorText || '').toLowerCase();
  if (text.includes('permission denied')) return '登录被拒绝（需要能免密码登录）';
  if (text.includes('host key verification failed')) return '不认识这台主机，先在终端里 ssh 连一次';
  if (text.includes('could not resolve')) return '找不到这台主机';
  if (text.includes('no route to host') || text.includes('network is unreachable')) {
    return process.platform === 'darwin' ? '网络不通（或系统没允许访问本地网络）' : '网络不通';
  }
  if (text.includes('connection refused')) return '连接被拒绝';
  if (text.includes('timed out') || text.includes('timeout')) return '连接超时';
  return '连接断开，稍后重试';
}

const NO_SSH = process.platform === 'win32'
  ? '这台电脑上找不到 ssh（设置 → 系统 → 可选功能 → 添加「OpenSSH 客户端」）'
  : '这台电脑上找不到 ssh';

/** 和一台服务器之间的一条 SSH 连接。onChange(link, stats, date)：link 是 { state, reason }。
 *  command：测试时换成假的 ssh（{ file, args(host), env }）。 */
class RemoteLink {
  constructor(server, { command = null, retryDelay = 15000 } = {}) {
    this.server = server;
    this.command = command;
    this.onChange = null;
    this.child = null;
    this.parser = new RemoteStatsParser();
    this.buffer = '';
    this.errorText = '';
    this.baseDelay = retryDelay;
    this.retryDelay = retryDelay;
    this.startedAt = 0;
    this.lastTick = null;
    this.everOnline = false;
    this.stopped = true;
    this.retryTimer = null;
  }

  emit(state, reason, stats = null, date = null) {
    if (this.onChange) this.onChange({ state, reason: reason || null }, stats, date);
  }

  start() {
    if (!this.stopped) return;
    this.stopped = false;
    this.connect();
  }

  stop() {
    this.stopped = true;
    clearTimeout(this.retryTimer);
    this.tearDown();
  }

  /** 电脑睡醒、换了网络之后：旧连接多半已经死了，直接重连。 */
  reconnect() {
    if (this.stopped) return;
    clearTimeout(this.retryTimer);
    this.tearDown();
    this.retryDelay = this.baseDelay;
    this.connect();
  }

  /** 定期调用：连接看着还在、却很久没数据了，就断开重连。 */
  checkHealth(now = Date.now()) {
    if (this.stopped || !this.child) return;
    const reference = this.lastTick != null ? this.lastTick : this.startedAt;
    if (now - reference > 40000) {
      this.errorText = 'timed out';
      try { this.child.kill(); } catch { /* 已经没了 */ }
    }
  }

  tearDown() {
    const child = this.child;
    if (!child) return;
    this.child = null;
    try { child.kill(); } catch { /* 已经没了 */ }
  }

  connect() {
    if (this.stopped || this.child) return;
    const host = this.server.host;
    if (!isValidHost(host)) { this.emit('offline', '主机名写得不对'); return; }
    if (!this.everOnline) this.emit('connecting');
    this.parser = new RemoteStatsParser();
    this.buffer = '';
    this.errorText = '';
    this.startedAt = Date.now();
    this.lastTick = null;

    const file = this.command ? this.command.file : findSSH();
    const args = this.command ? this.command.args(host) : sshArguments(host);
    const env = this.command && this.command.env ? this.command.env : process.env;
    let child;
    try {
      child = spawn(file, args, { windowsHide: true, stdio: ['pipe', 'pipe', 'pipe'], env });
    } catch {
      this.emit('offline', NO_SSH);
      return;
    }
    this.child = child;
    let failed = false;
    child.on('error', (error) => {
      if (child !== this.child) return;
      failed = true;
      this.child = null;
      // 和 Mac 版一样：没有 ssh 就不再重试（装好以后重新打开浮窗）。
      if (error && error.code === 'ENOENT') { this.emit('offline', NO_SSH); return; }
      this.ended(child, 255, true);
    });
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk) => this.consume(chunk, child));
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', (chunk) => {
      if (child === this.child && this.errorText.length < 4000) this.errorText += chunk;
    });
    child.on('close', (code) => { if (!failed) this.ended(child, code); });
    // 脚本从标准输入送过去（服务器上的登录 shell 不管是 bash、zsh 还是别的都一样）。
    child.stdin.on('error', () => { /* 连接已经断了：close 里处理 */ });
    child.stdin.end(REMOTE_SCRIPT);
  }

  consume(chunk, child) {
    if (child !== this.child || !chunk) return;
    this.buffer += chunk;
    if (this.buffer.length > 1000000) this.buffer = '';
    let newline;
    while ((newline = this.buffer.indexOf('\n')) >= 0) {
      const line = this.buffer.slice(0, newline);
      this.buffer = this.buffer.slice(newline + 1);
      const stats = this.parser.feed(line);
      if (stats) {
        const now = Date.now();
        this.lastTick = now;
        this.everOnline = true;
        this.retryDelay = this.baseDelay;
        this.emit('online', null, stats, now);
      }
    }
  }

  ended(child, code, force = false) {
    if (!force && child !== this.child) return;
    this.child = null;
    if (this.stopped) return;
    // 脚本跑满一小时正常退出：马上接着连，不算掉线。
    const finishedNormally = code === 0 && this.lastTick != null && Date.now() - this.lastTick < 20000;
    let delay;
    if (finishedNormally) {
      delay = 1000;
    } else {
      this.emit('offline', describeSSHError(this.errorText));
      delay = this.retryDelay;
      this.retryDelay = Math.min(this.retryDelay * 2, 120000);
    }
    clearTimeout(this.retryTimer);
    this.retryTimer = setTimeout(() => this.connect(), delay);
  }
}

// ---------------------------------------------------------------------------
// 服务器列表：数据文件夹里的 servers.json

const SERVERS_GUIDE_NAME = '服务器列表说明.txt';
const SERVERS_GUIDE = [
  '在 servers.json 里列出想在浮窗里监控的服务器。每台写一个名字，加一个 ssh 主机名',
  '（就是你平时在 PowerShell 或命令提示符里输入「ssh 主机名」能直接登录、不用输密码的那个，',
  '可以是 C:\\Users\\你的用户名\\.ssh\\config 里写的 Host）。例如：',
  '',
  '[',
  '  {"name": "实验室服务器", "host": "lab-server"},',
  '  {"name": "云主机", "host": "me@203.0.113.10"}',
  ']',
  '',
  '一台都不需要的话保持 [] 就行。改完后退出并重新打开浮窗待办生效（托盘图标右键 → 退出浮窗待办）。',
  '浮窗只会在服务器上运行只读的查看命令（CPU、内存、磁盘、显卡占用），不会改动任何东西。',
  '',
  '用的是 Windows 自带的 OpenSSH 客户端（Windows 10 1809 以后都有）。浮窗里显示「找不到 ssh」的话：',
  '设置 → 系统 → 可选功能 → 添加功能 →「OpenSSH 客户端」。',
  '',
].join('\r\n');

const serversFile = (directory) => path.join(directory, 'servers.json');
const serversGuideFile = (directory) => path.join(directory, SERVERS_GUIDE_NAME);

/** 把填写说明放到数据文件夹里（已经有就不动）。 */
function writeServersGuide(directory) {
  const file = serversGuideFile(directory);
  if (fs.existsSync(file)) return;
  try {
    fs.mkdirSync(directory, { recursive: true });
    fs.writeFileSync(file, SERVERS_GUIDE, 'utf8');
  } catch { /* 写不了也不要紧 */ }
}

/** 读服务器列表；文件不存在就写一份空的（不带任何人的服务器）。文件写坏了就先不连任何服务器（也不覆盖你的文件）。 */
function loadServers(directory) {
  const file = serversFile(directory);
  let text = null;
  try { text = fs.readFileSync(file, 'utf8'); } catch { text = null; }
  if (text != null) {
    let list;
    try { list = JSON.parse(text.replace(/^\uFEFF/, '')); } catch { list = null; }
    if (!Array.isArray(list)) {
      console.log('FloatTodo: servers.json 读不懂，暂时不连服务器');
      return [];
    }
    return list
      .filter((s) => s && typeof s.name === 'string' && typeof s.host === 'string')
      .map((s) => ({ name: s.name, host: s.host }))
      .filter((s) => s.name && isValidHost(s.host));
  }
  try {
    fs.mkdirSync(directory, { recursive: true });
    fs.writeFileSync(file, '[\n\n]\n', 'utf8');
  } catch { /* 写不了也不要紧 */ }
  writeServersGuide(directory);
  return [];
}

// ---------------------------------------------------------------------------
// 给界面用的监控器

const LOCAL_ID = 'local';

/** 本机的 CPU / 内存 / 磁盘，加上服务器列表里每台机器的使用情况。有变化时发 'change'。 */
class SystemMonitor extends EventEmitter {
  constructor({ servers = [], enabled = true, demo = null, command = null, interval = 3000, counters = null } = {}) {
    super();
    this.servers = servers;
    this.command = command;
    this.interval = interval;
    this.isDemo = !!demo;
    this.machines = demo || [];
    this.enabled = this.isDemo ? true : !!enabled;
    this.timer = null;
    this.links = [];
    this.wantsPrograms = false;
    // Windows：读 GPU 和各程序的小助手；别的系统上开发时用 ps 看各程序（没有 GPU）。测试时可以换成假的。
    this.counters = counters || (process.platform === 'win32' ? new WinCounters() : null);
    this.ps = this.counters ? null : new PSPrograms();
    if (this.enabled && !this.isDemo) this.start();
  }

  /** 本机的详情点开时才统计各程序，收起就停。 */
  setShowsPrograms(on) {
    on = !!on;
    if (this.isDemo || on === this.wantsPrograms) return;
    this.wantsPrograms = on;
    if (this.counters && this.timer) this.counters.start(on);
    if (this.ps) {
      this.ps.latest = null;
      if (on && this.timer) this.ps.poll();
    }
  }

  get visible() { return this.enabled; }

  setEnabled(on) {
    on = !!on;
    if (on === this.enabled) return;
    this.enabled = on;
    if (on) this.start(); else this.stop();
    this.emit('change');
  }

  start() {
    if (this.timer || this.isDemo) return;
    this.machines = [{ id: LOCAL_ID, name: '本机', link: { state: 'local', reason: null }, stats: emptyStats(), updated: null }]
      .concat(this.servers.map((s) => ({ id: s.host, name: s.name, link: { state: 'connecting', reason: null }, stats: emptyStats(), updated: null })));
    const sampler = new LocalSampler();
    if (this.counters) this.counters.start(this.wantsPrograms);
    let ticks = 0;
    const sample = () => {
      const now = Date.now();
      const stats = sampler.sample(now);
      const counted = this.counters && this.counters.latest;
      if (counted) stats.gpus = counted.gpus.map((g) => ({ ...g }));
      if (this.wantsPrograms) {
        if (this.ps) this.ps.poll();
        stats.consumers = copyEntries(this.counters ? (counted ? counted.programs : null) : this.ps.latest);
      }
      ticks += 1;
      if (ticks % 4 === 0) this.links.forEach((l) => l.checkHealth(now));
      this.update(LOCAL_ID, { state: 'local', reason: null }, stats, now);
    };
    this.timer = setInterval(sample, this.interval);
    sample();
    this.links = this.servers.map((server) => {
      const link = new RemoteLink(server, { command: this.command });
      link.onChange = (state, stats, date) => this.update(server.host, state, stats, date);
      link.start();
      return link;
    });
  }

  stop() {
    clearInterval(this.timer);
    this.timer = null;
    this.links.forEach((l) => l.stop());
    this.links = [];
    if (this.counters) this.counters.stop();
    if (this.ps) this.ps.latest = null;
    if (!this.isDemo) this.machines = [];
  }

  /** 电脑睡醒后调用。 */
  reconnect() {
    this.links.forEach((l) => l.reconnect());
  }

  update(id, link, stats, date) {
    if (!this.enabled || !this.timer) return;
    const machine = this.machines.find((m) => m.id === id);
    if (!machine) return;
    machine.link = link;
    if (stats) {
      machine.stats = stats;
      machine.updated = date;
    }
    this.emit('change');
  }
}

// ---------------------------------------------------------------------------
// 调试截图用的示例

/** 示例截图里各台展开哪一样。 */
const DEMO_EXPANDED = { [LOCAL_ID]: 'gpu', b: 'cpu', c: 'gpu' };

function demoMachines(now = Date.now()) {
  const gb = 1073741824;
  const mb = 1048576;
  const disk = (mount, used, available) => ({ mount, used: used * gb, available: available * gb });
  const stats = (s) => ({ ...emptyStats(), ...s });
  const program = (name, cpu, memory, gpu, diskRead = 0, diskWrite = 0) => usageEntry(name, { cpu, memory: memory * mb, gpu, diskRead, diskWrite, processes: 1 });
  const user = (name, cpu, memory, gpu = null, gpuMemory = 0, gpuCards = []) => usageEntry(name, { cpu, memory: memory * gb, gpu, gpuMemory: gpuMemory * gb, gpuCards, processes: 3 });
  return [
    { id: LOCAL_ID, name: '本机', link: { state: 'local', reason: null }, updated: now,
      stats: stats({ cpu: 0.23, memoryUsed: 11 * gb, memoryTotal: 16 * gb, disks: [disk(process.platform === 'win32' ? 'C:' : '/', 280, 180)],
        homeMount: process.platform === 'win32' ? 'C:' : '/', load: process.platform === 'win32' ? null : 2.31, cores: 10,
        gpus: [{ utilization: 0.31, memoryUsed: 2 * gb + 400 * mb, memoryTotal: 0 }],
        consumers: [
          program('浏览器', 0.92, 3100, 0.12, 1200000, 300000), program('桌面窗口管理器', 0.41, 820, 0.14),
          program('照片', 0.18, 640, 0.04, 8400000), program('浮窗待办', 0.02, 90, 0.003), program('音乐', 0.05, 310, 0),
        ] }) },
    { id: 'a', name: '计算节点', link: { state: 'online', reason: null }, updated: now,
      stats: stats({ cpu: 0.02, memoryUsed: 9 * gb, memoryTotal: 376 * gb, disks: [disk('/', 296, 560), disk('/scratch_ssd', 2855, 620)],
        homeMount: '/', load: 0.19, cores: 80 }) },
    { id: 'b', name: 'lab-0', link: { state: 'online', reason: null }, updated: now,
      stats: stats({ cpu: 0.77, memoryUsed: 705 * gb, memoryTotal: 1511 * gb,
        disks: [disk('/', 28358, 6800), disk('/home', 34436, 700), disk('/data', 117363, 5200)], homeMount: '/home', load: 111.2, cores: 144,
        consumers: [user('alice', 64.2, 380), user('bob', 31.5, 210), user('carol', 12.0, 72), user('root', 0.6, 18)] }) },
    { id: 'c', name: 'lab-1', link: { state: 'online', reason: null }, updated: now,
      stats: stats({ cpu: 0.0, memoryUsed: 8 * gb, memoryTotal: 376 * gb, disks: [disk('/', 272, 590), disk('/home', 25705, 620)],
        homeMount: '/home', load: 0.03, cores: 96, gpus: [{ utilization: 0.35, memoryUsed: 3 * gb, memoryTotal: 12 * gb }],
        consumers: [user('dave', 1.0, 6, 0.35, 3, [0]), user('root', 0.1, 2)] }) },
    { id: 'd', name: '另一台', link: { state: 'offline', reason: '连接超时' }, stats: emptyStats(), updated: null },
  ];
}

module.exports = {
  emptyStats, diskTotal, diskFraction, memoryFraction, primaryDisk, gpuFraction,
  RESOURCES, usageEntry, amount, topConsumers,
  LocalSampler, RemoteStatsParser, RemoteLink, REMOTE_SCRIPT, isValidHost, findSSH, sshArguments, describeSSHError,
  programName, parsePS, programsFromPS, PSPrograms, CounterParser, summarizeCounters, countersScript, WinCounters,
  SERVERS_GUIDE, serversFile, serversGuideFile, writeServersGuide, loadServers,
  SystemMonitor, LOCAL_ID, DEMO_EXPANDED, demoMachines,
};
