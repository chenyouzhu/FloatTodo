'use strict';
// 资源监控：本机的 CPU / 内存 / 磁盘，加上服务器列表里每台机器的使用情况。和 Mac 版同样的规则：
// 服务器用系统自带的 ssh 和你 .ssh\config 里已有的配置，只跑一段只读的小脚本（读 /proc、df、nvidia-smi）。

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const { EventEmitter } = require('events');

// ---------------------------------------------------------------------------
// 数据

function emptyStats() {
  return { cpu: null, memoryUsed: null, memoryTotal: null, disks: [], homeMount: null, load: null, cores: null, gpus: [] };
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

function copyStats(stats) {
  return { ...stats, disks: stats.disks.map((d) => ({ ...d })), gpus: stats.gpus.map((g) => ({ ...g })) };
}

// ---------------------------------------------------------------------------
// 本机

/** 读这台电脑自己的 CPU、内存、磁盘。都是系统公开的计数，不需要任何权限。 */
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

// ---------------------------------------------------------------------------
// 服务器

const DIGITS = /^\d+$/;
const NUMBER = /^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/;
const toNumber = (text) => (NUMBER.test(String(text).trim()) ? Number(String(text).trim()) : null);

/** 把服务器那头回传的文字一行行喂进来，收齐一轮就给出一份数据。 */
class RemoteStatsParser {
  constructor() {
    this.previous = null;
    this.stats = emptyStats();
    this.disks = [];
    this.gpus = [];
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
      case '@slow':
        stats.disks = this.disks;
        stats.gpus = this.gpus;
        break;
      case '@end':
        return copyStats(stats);
      default:
        break;
    }
    return null;
  }
}

/** 在服务器上循环执行：每 5 秒报一次 CPU / 内存，每 30 秒报一次磁盘和显卡。
 *  最多跑一小时就自己退出（浮窗会自动重连），这样即使连接异常断开也不会留下常驻进程。 */
const REMOTE_SCRIPT = `export LC_ALL=C
n=$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo)
head -n 1 /proc/stat
sleep 1
i=0
while [ $i -lt 720 ]; do
  echo "@tick $i"
  head -n 1 /proc/stat
  echo "ncpu $n"
  echo "load $(cat /proc/loadavg)"
  grep -E '^(MemTotal|MemAvailable):' /proc/meminfo
  if [ $((i % 6)) -eq 0 ]; then
    echo "home $(df -kP "$HOME" 2>/dev/null | awk 'NR==2 {print $6}')"
    df -kP -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null | awk 'NR>1 && $2 > 0 {print "disk", $2, $3, $4, $6}'
    if command -v nvidia-smi >/dev/null 2>&1; then
      nvidia-smi --query-gpu=utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits 2>/dev/null | sed 's/^/gpu /'
    fi
    echo "@slow"
  fi
  echo "@end"
  i=$((i+1))
  sleep 5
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
  constructor({ servers = [], enabled = true, demo = null, command = null, interval = 3000 } = {}) {
    super();
    this.servers = servers;
    this.command = command;
    this.interval = interval;
    this.isDemo = !!demo;
    this.machines = demo || [];
    this.enabled = this.isDemo ? true : !!enabled;
    this.timer = null;
    this.links = [];
    if (this.enabled && !this.isDemo) this.start();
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
    let ticks = 0;
    const sample = () => {
      const now = Date.now();
      const stats = sampler.sample(now);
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

function demoMachines(now = Date.now()) {
  const gb = 1073741824;
  const disk = (mount, used, available) => ({ mount, used: used * gb, available: available * gb });
  const stats = (s) => ({ ...emptyStats(), ...s });
  return [
    { id: LOCAL_ID, name: '本机', link: { state: 'local', reason: null }, updated: now,
      stats: stats({ cpu: 0.23, memoryUsed: 11 * gb, memoryTotal: 16 * gb, disks: [disk(process.platform === 'win32' ? 'C:' : '/', 280, 180)],
        homeMount: process.platform === 'win32' ? 'C:' : '/', load: process.platform === 'win32' ? null : 2.31, cores: 10 }) },
    { id: 'a', name: '计算节点', link: { state: 'online', reason: null }, updated: now,
      stats: stats({ cpu: 0.02, memoryUsed: 9 * gb, memoryTotal: 376 * gb, disks: [disk('/', 296, 560), disk('/scratch_ssd', 2855, 620)],
        homeMount: '/', load: 0.19, cores: 80 }) },
    { id: 'b', name: 'lab-0', link: { state: 'online', reason: null }, updated: now,
      stats: stats({ cpu: 0.77, memoryUsed: 705 * gb, memoryTotal: 1511 * gb,
        disks: [disk('/', 28358, 6800), disk('/home', 34436, 700), disk('/data', 117363, 5200)], homeMount: '/home', load: 111.2, cores: 144 }) },
    { id: 'c', name: 'lab-1', link: { state: 'online', reason: null }, updated: now,
      stats: stats({ cpu: 0.0, memoryUsed: 8 * gb, memoryTotal: 376 * gb, disks: [disk('/', 272, 590), disk('/home', 25705, 620)],
        homeMount: '/home', load: 0.03, cores: 96, gpus: [{ utilization: 0.35, memoryUsed: 3 * gb, memoryTotal: 12 * gb }] }) },
    { id: 'd', name: '另一台', link: { state: 'offline', reason: '连接超时' }, stats: emptyStats(), updated: null },
  ];
}

module.exports = {
  emptyStats, diskTotal, diskFraction, memoryFraction, primaryDisk,
  LocalSampler, RemoteStatsParser, RemoteLink, REMOTE_SCRIPT, isValidHost, findSSH, sshArguments, describeSSHError,
  SERVERS_GUIDE, serversFile, serversGuideFile, writeServersGuide, loadServers,
  SystemMonitor, LOCAL_ID, demoMachines,
};
