'use strict';
// 主程序这边的 AI 对话监控：每两秒在后台线程里看一眼三个工具的对话状态；有对话结束（或卡住等你）时
// 让浮窗边框闪几下、响一声、标题栏上显示铃铛和数量。和 Mac 版同样的规则。
//
// Windows 上另外做两件 Mac 系统自带的事（只在需要时才做，都用 Windows 自带的 PowerShell，只读）：
//   · 看你切到了哪个应用：切到 Claude / Codex / Antigravity 桌面应用时，它的提醒就算看过了；
//   · 点一行时把对应的桌面应用叫到前面。

const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');
const { EventEmitter } = require('events');
const { Worker } = require('worker_threads');
const { AITracker, AIScanner, demoRows } = require('./core/aiscan');
const { AIUsageReader, usageDemo } = require('./core/aiusage');
const { ALERT } = require('./core/monitorview');

// ---------------------------------------------------------------------------
// Windows 上的桌面应用：按进程名认。Claude Code 命令行版也叫 claude.exe、Codex 命令行版也叫 codex.exe，
// 按它们的位置排除掉（命令行版在 .local\bin 或 node_modules 里）。

const APP_PROCESS = { claude: 'claude', codex: 'codex', antigravity: 'antigravity' };
const NOT_DESKTOP = /[\\/]\.local[\\/]bin[\\/]|[\\/]node_modules[\\/]/i;

function appForProcess(name, file) {
  const n = String(name || '').trim().toLowerCase().replace(/\.exe$/, '');
  if (!n || NOT_DESKTOP.test(String(file || ''))) return null;
  for (const [app, processName] of Object.entries(APP_PROCESS)) if (processName === n) return app;
  return null;
}

/** 前台监视器的一行输出：「front 进程名|路径」。返回 { app }，看不懂返回 null。 */
function parseFrontLine(line) {
  const m = /^front (.*)$/.exec(String(line).replace(/\r$/, ''));
  if (!m) return null;
  const [name, ...rest] = m[1].split('|');
  return { app: appForProcess(name, rest.join('|')) };
}

function powershellPath() {
  const builtIn = path.join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
  return fs.existsSync(builtIn) ? builtIn : 'powershell.exe';
}

function runPowerShell(script, stdio = 'ignore') {
  const encoded = Buffer.from(script, 'utf16le').toString('base64');
  return spawn(powershellPath(), ['-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', encoded],
    { windowsHide: true, stdio: ['ignore', stdio, 'ignore'] });
}

/** 每 0.8 秒看一次前台窗口属于哪个进程，变了就输出一行。浮窗退出后它自己也退出。 */
function frontScript(parentPid) {
  return `$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$parent = ${Number(parentPid) || 0}
Add-Type -Namespace FloatTodo -Name Front -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
'@
if (-not ('FloatTodo.Front' -as [type])) { [Console]::Out.WriteLine('unavailable'); exit 2 }
[Console]::Out.WriteLine('ready')
$lastId = -1
while ($true) {
  if (-not (Get-Process -Id $parent)) { exit 0 }
  $id = [uint32]0
  [void][FloatTodo.Front]::GetWindowThreadProcessId([FloatTodo.Front]::GetForegroundWindow(), [ref]$id)
  if ($id -ne $lastId) {
    $lastId = $id
    $line = 'front '
    $p = Get-Process -Id $id
    if ($p) { $line += $p.ProcessName + '|' + $p.Path }
    [Console]::Out.WriteLine($line)
  }
  Start-Sleep -Milliseconds 800
}
`;
}

/** 把某个桌面应用的窗口叫到前面（最小化了就先还原）。 */
function activateScript(app) {
  const name = APP_PROCESS[app];
  return `$ErrorActionPreference = 'SilentlyContinue'
$p = Get-Process -Name '${name}' | Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero -and -not ("$($_.Path)" -match '${NOT_DESKTOP.source}') } | Select-Object -First 1
if (-not $p) { exit 3 }
$h = $p.MainWindowHandle
Add-Type -Namespace FloatTodo -Name Show -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
'@
if ('FloatTodo.Show' -as [type]) {
  if ([FloatTodo.Show]::IsIconic($h)) { [void][FloatTodo.Show]::ShowWindowAsync($h, 9) }
  [void][FloatTodo.Show]::SetForegroundWindow($h)
} else {
  [void](New-Object -ComObject WScript.Shell).AppActivate($p.Id)
}
`;
}

/** 点一行时调用。只在 Windows 上有用；应用没开着就什么也不做。 */
function activateApp(app) {
  if (process.platform !== 'win32' || !APP_PROCESS[app]) return false;
  try {
    const child = runPowerShell(activateScript(app));
    child.on('error', () => { /* 没有 PowerShell：算了 */ });
    return true;
  } catch {
    return false;
  }
}

class FrontWatcher extends EventEmitter {
  constructor() {
    super();
    this.child = null;
    this.broken = false;
    this.app = null;
  }

  get running() { return !!this.child; }

  start() {
    if (this.child || this.broken || process.platform !== 'win32') return;
    let child;
    try { child = runPowerShell(frontScript(process.pid), 'pipe'); } catch { this.broken = true; return; }
    this.child = child;
    const startedAt = Date.now();
    let buffer = '';
    child.stdout.setEncoding('utf8');
    child.stdout.on('data', (chunk) => {
      buffer += chunk;
      let i;
      while ((i = buffer.indexOf('\n')) >= 0) {
        const line = buffer.slice(0, i).trim();
        buffer = buffer.slice(i + 1);
        if (line === 'unavailable') this.broken = true;
        const front = parseFrontLine(line);
        if (front && front.app !== this.app) {
          this.app = front.app;
          this.emit('front', front.app);
        }
      }
    });
    const ended = () => {
      if (this.child !== child) return;
      this.child = null;
      this.app = null;
      // 一启动就退出了（比如系统不让用 PowerShell）：这次运行里不再试。
      if (Date.now() - startedAt < 15000) this.broken = true;
    };
    child.on('error', () => { this.broken = true; ended(); });
    child.on('close', ended);
  }

  stop() {
    const child = this.child;
    this.child = null;
    this.app = null;
    if (child) try { child.kill(); } catch { /* 已经没了 */ }
  }
}

// ---------------------------------------------------------------------------
// AI 对话监控

class AIMonitor extends EventEmitter {
  /** home / env：读谁的记录（测试时换成临时文件夹）。silent：测试、截图时不出声，也不看前台应用。
   *  inline：不开后台线程，直接在这里扫描（后台线程开不起来时也会自动退回这样）。
   *  usageState：记 Antigravity 每天步数起点的小文件（浮窗的数据文件夹里）；demoLimit：示例里 Claude 撞到了上限。 */
  constructor({ home, env = {}, enabled = true, sound = true, silent = false, demo = false, inline = false, interval = 2000,
    usageState = null, demoLimit = false } = {}) {
    super();
    this.home = home;
    this.env = env;
    this.usageState = usageState;
    this.isDemo = !!demo;
    /** 三个工具的额度 / 用量（显示在这一栏顶上）。 */
    this.usage = this.isDemo ? usageDemo(Date.now(), demoLimit) : null;
    this.reader = null;
    this.available = this.isDemo ? true : AIScanner.isAvailable({ home, env });
    this.enabled = this.isDemo ? true : !!enabled;
    this.sound = this.isDemo ? false : !!sound;
    this.silent = this.isDemo || !!silent;
    this.inline = !!inline;
    this.interval = interval;
    this.tracker = new AITracker();
    this.rows = this.isDemo ? demoRows(Date.now()) : [];
    this.timer = null;
    this.worker = null;
    this.scanner = null;
    this.busy = false;
    this.waiting = null;
    this.watcher = new FrontWatcher();
    this.watcher.on('front', (app) => this.applicationActivated(app));
    this.watcherStop = null;
    if (this.enabled) this.start();
  }

  get visible() { return this.enabled && this.available; }
  get alertCount() { return this.rows.filter((r) => r.alert).length; }

  setEnabled(on) {
    on = !!on;
    if (on === this.enabled) return;
    this.enabled = on;
    if (on) this.start(); else this.stop();
    this.emit('change');
  }

  setSound(on) {
    this.sound = !!on;
    this.emit('change');
  }

  start() {
    if (this.timer || !this.available || this.isDemo) return;
    this.timer = setInterval(() => this.tick(), this.interval);
    this.tick();
  }

  stop() {
    clearInterval(this.timer);
    this.timer = null;
    if (this.worker) { this.worker.terminate().catch(() => {}); this.worker = null; }
    this.busy = false;
    this.waiting = null;
    this.tracker = new AITracker();
    this.stopWatcher(true);
    if (!this.isDemo && this.rows.length) {
      this.rows = [];
      this.emit('change');
    }
  }

  /** 扫描一次（后台线程里做；上一次还没回来就跳过）。返回 { snapshots, usage }。 */
  scan(now) {
    if (this.inline || !this.ensureWorker()) {
      if (!this.scanner) this.scanner = new AIScanner({ home: this.home, env: this.env });
      if (!this.reader) this.reader = new AIUsageReader({ home: this.home, env: this.env, stateFile: this.usageState });
      const snapshots = this.scanner.scan(now);
      let usage = null;
      try { usage = this.reader.read(now, this.scanner.antigravityRows()); } catch { usage = null; }
      return Promise.resolve({ snapshots, usage });
    }
    return new Promise((resolve) => {
      this.waiting = resolve;
      this.worker.postMessage({ now });
    });
  }

  ensureWorker() {
    if (this.worker) return true;
    try {
      const worker = new Worker(path.join(__dirname, 'core', 'aiworker.js'),
        { workerData: { home: this.home, env: this.env, usageState: this.usageState } });
      worker.on('message', (message) => {
        const resolve = this.waiting;
        this.waiting = null;
        if (resolve) resolve({ snapshots: message && Array.isArray(message.snapshots) ? message.snapshots : [], usage: message ? message.usage : null });
      });
      const fail = () => {
        if (this.worker !== worker) return;
        // 后台线程出了问题：以后直接在这里扫描。
        this.worker = null;
        this.inline = true;
        const resolve = this.waiting;
        this.waiting = null;
        if (resolve) resolve({ snapshots: [], usage: null });
      };
      worker.on('error', fail);
      worker.on('exit', fail);
      this.worker = worker;
      return true;
    } catch {
      this.inline = true;
      return false;
    }
  }

  async tick() {
    if (this.busy || !this.timer) return;
    this.busy = true;
    try {
      const now = Date.now();
      const { snapshots, usage } = await this.scan(now);
      this.applyUsage(usage);
      this.apply(snapshots, now);
    } finally {
      this.busy = false;
    }
  }

  apply(snapshots, now) {
    if (!this.enabled || !this.timer) return;
    const fresh = this.tracker.update(snapshots, now);
    this.publish(now);
    this.updateWatcher();
    if (!fresh.length) return;
    const latest = this.rows.find((r) => r.alert);
    this.emit('alert', { color: latest ? ALERT[latest.alert].color : 'green', count: fresh.length });
    if (!this.sound || this.silent) return;
    // 你正开着那个应用、而且这一轮很短：多半正看着它，就不响了。
    const front = this.watcher.app;
    const worthSound = fresh.some((a) => !a.app || a.app !== front || (a.duration == null ? Infinity : a.duration) >= 30000);
    if (worthSound) this.emit('sound');
  }

  applyUsage(usage) {
    if (!this.enabled || !this.timer || !usage) return;
    if (JSON.stringify(usage) === JSON.stringify(this.usage)) return;
    this.usage = usage;
    this.emit('change');
  }

  publish(now = Date.now()) {
    const next = this.tracker.rows(now);
    if (JSON.stringify(next) === JSON.stringify(this.rows)) return;
    this.rows = next;
    this.emit('change');
  }

  acknowledge(id) {
    if (this.isDemo) {
      const row = this.rows.find((r) => r.id === id);
      if (row && row.alert) { row.alert = null; this.emit('change'); }
      return;
    }
    if (this.tracker.acknowledge(id)) this.publish();
  }

  acknowledgeAll() {
    if (this.isDemo) {
      if (this.rows.some((r) => r.alert)) { this.rows.forEach((r) => { r.alert = null; }); this.emit('change'); }
      return;
    }
    if (this.tracker.acknowledgeAll()) this.publish();
  }

  /** 点某一行：标为已看，并把对应的桌面应用叫到前面。 */
  open(id) {
    const row = this.rows.find((r) => r.id === id);
    this.acknowledge(id);
    if (row && row.app && !this.silent) activateApp(row.app);
  }

  /** 你切到了某个 AI 应用：它的提醒就算看过了。 */
  applicationActivated(app) {
    if (app && this.tracker.acknowledgeAll(app)) this.publish();
  }

  /** 只有在列表里有桌面应用里的对话时，才需要看前台是哪个应用。不需要了也等一分钟再停，免得来回开关。 */
  updateWatcher() {
    const needed = process.platform === 'win32' && !this.silent && this.enabled
      && [...this.tracker.known.values()].some((s) => s.app);
    if (needed) {
      clearTimeout(this.watcherStop);
      this.watcherStop = null;
      this.watcher.start();
    } else if (this.watcher.running && !this.watcherStop) {
      this.watcherStop = setTimeout(() => { this.watcherStop = null; this.watcher.stop(); }, 60000);
    }
  }

  stopWatcher(now = false) {
    clearTimeout(this.watcherStop);
    this.watcherStop = null;
    if (now) this.watcher.stop();
  }

  dispose() {
    this.stop();
    this.removeAllListeners();
  }
}

module.exports = { AIMonitor, FrontWatcher, appForProcess, parseFrontLine, frontScript, activateScript, activateApp, APP_PROCESS };
