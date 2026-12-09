'use strict';
// 浮窗待办 Windows 版：主程序。管窗口、托盘、全局快捷键、到点提醒、inbox、「AI 安排」和「同步」窗口。
// 清单的逻辑都在 core/ 里（和 Mac 版一样的规则、一样的文件格式）。
//
// 调试用的参数（都不碰真的数据）：
//   --data-dir <文件夹>    用另一份数据
//   --snapshot <png>       把界面画成图片后退出；加 --dark / --light，加 --view plan 画「AI 安排」
//   --sub-compose <标题开头>  截图时在那一条下面打开加子项的输入框；--no-sub：示例里不放子项
//   --uitest               模拟点击和打字，把界面从头到尾测一遍；加 --ai-key <假 key> --ai-endpoint <本机地址> 连 AI 安排一起测
// 截图和界面测试时「AI 对话」「资源监控」默认不开，要看的话：
//   --ai-demo 显示几行示例；--ai-home <文件夹> 读一份模拟的用户目录；--ai-live 读这台电脑上真实的记录
//   --sys-demo 显示示例；--sys-local 只看本机；--sys-live 连真实的服务器；
//   --sys-expand [cpu|gpu|memory|disk] 一打开就展开详情（示例数据不写哪一样时，各台展开不同的）
//   --view sync 画「同步」窗口（示例：连着两台设备）；加 --sync-pair 正在添加设备，--sync-off 还没连上

const { app, BrowserWindow, Tray, Menu, ipcMain, globalShortcut, nativeImage, screen, shell, safeStorage, nativeTheme, powerMonitor, net, clipboard, dialog } = require('electron');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const { TodoStore, SubTree } = require('./core/store');
const { DueDate } = require('./core/due');
const { buildView, duePresets } = require('./core/view');
const plan = require('./core/plan');
const ai = require('./core/ai');
const system = require('./core/system');
const monitorView = require('./core/monitorview');
const { AIMonitor } = require('./monitors');
const { SyncEngine, FileSecretStore, ProtectedSecretStore } = require('./core/syncengine');
const qr = require('./core/qr');
const { defaultDirectory } = require('./cli');

// ---------------------------------------------------------------------------
// 参数和文件夹

const argv = process.argv.slice(1);
const option = (name) => { const i = argv.indexOf(name); return i >= 0 && i + 1 < argv.length ? argv[i + 1] : null; };
const flag = (name) => argv.includes(name);

const test = {
  snapshot: option('--snapshot'),
  uitest: flag('--uitest'),
  view: option('--view') || 'float',
  theme: flag('--dark') ? 'dark' : flag('--light') ? 'light' : null,
  aiKey: option('--ai-key'),
  aiEndpoint: option('--ai-endpoint'),
  aiDemo: flag('--ai-demo'),
  aiLimit: flag('--ai-limit'),
  aiHome: option('--ai-home'),
  aiLive: flag('--ai-live'),
  sysDemo: flag('--sys-demo'),
  sysLocal: flag('--sys-local'),
  sysLive: flag('--sys-live'),
  sysExpand: flag('--sys-expand') ? (option('--sys-expand') || '') : null,
};
const testing = !!(test.snapshot || test.uitest);

let dataDir;
if (option('--data-dir')) dataDir = path.resolve(option('--data-dir'));
else if (testing) dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'floattodo-'));
else dataDir = defaultDirectory();
fs.mkdirSync(dataDir, { recursive: true });

// 浏览器内核自己的缓存放在别处（Windows：%LOCALAPPDATA%\FloatTodo），数据文件夹里只有清单。
if (process.platform === 'win32' && !option('--data-dir') && !testing && process.env.LOCALAPPDATA) {
  app.setPath('userData', path.join(process.env.LOCALAPPDATA, 'FloatTodo'));
} else {
  app.setPath('userData', path.join(dataDir, '.electron'));
}
if (process.platform === 'darwin') {
  // 只在 Mac 上开发时会走到：不用钥匙串（不弹授权框），不在程序坞里显示。
  app.commandLine.appendSwitch('use-mock-keychain');
}
app.commandLine.appendSwitch('lang', 'zh-CN');
app.commandLine.appendSwitch('autoplay-policy', 'no-user-gesture-required');
if (process.platform === 'win32') app.setAppUserModelId('local.floattodo');

const ASSETS = path.join(__dirname, '..', 'assets');
const iconPath = path.join(ASSETS, process.platform === 'win32' ? 'icon.ico' : 'icon.png');

// ---------------------------------------------------------------------------
// 设置（窗口位置、筛选、分组……）：数据文件夹里的 settings.json

const settingsFile = path.join(dataDir, 'settings.json');
function readJSON(file, fallback) {
  try { return JSON.parse(fs.readFileSync(file, 'utf8')); } catch { return fallback; }
}
function writeJSON(file, value) {
  try {
    const temporary = file + '.tmp';
    fs.writeFileSync(temporary, JSON.stringify(value, null, 2), 'utf8');
    try { fs.renameSync(temporary, file); } catch { fs.writeFileSync(file, JSON.stringify(value, null, 2), 'utf8'); }
  } catch (error) {
    console.error('FloatTodo: 保存设置失败：', error);
  }
}
const settings = Object.assign({
  filter: 'all', grouped: true, sound: true, alwaysOnTop: true, collapsed: false, hotkey: 'Control+Alt+T',
  showAI: true, aiSound: true, showSystem: true, foldAI: false, foldSystem: false,
}, readJSON(settingsFile, {}));
let settingsTimer = null;
function saveSettings() {
  clearTimeout(settingsTimer);
  settingsTimer = setTimeout(() => writeJSON(settingsFile, settings), 300);
}

// ---------------------------------------------------------------------------
// API Key：Windows 上用系统自带的加密（DPAPI，只有当前 Windows 用户能解开）存在 keys.json 里，不进数据文件夹。

const keyFile = () => path.join(app.getPath('userData'), 'keys.json');
const memoryKeys = {};
function canKeepKeys() {
  return process.platform === 'win32' && !testing && safeStorage.isEncryptionAvailable();
}
function readKey(provider) {
  if (test.aiKey != null) return test.aiKey;
  if (!canKeepKeys()) return memoryKeys[provider] || '';
  const all = readJSON(keyFile(), {});
  if (!all[provider]) return '';
  try { return safeStorage.decryptString(Buffer.from(all[provider], 'base64')); } catch { return ''; }
}
function writeKey(provider, key) {
  const clean = String(key || '').trim();
  if (!canKeepKeys()) {
    if (clean) memoryKeys[provider] = clean; else delete memoryKeys[provider];
    return true;
  }
  const all = readJSON(keyFile(), {});
  if (clean) all[provider] = safeStorage.encryptString(clean).toString('base64');
  else delete all[provider];
  writeJSON(keyFile(), all);
  return true;
}

// ---------------------------------------------------------------------------
// 状态

let store = null;
let win = null;
let planWin = null;
let syncWin = null;
let sync = null;
let tray = null;
let quitting = false;
let lastTick = new Date();
let tickTimer = null;
let inboxWatcher = null;
let inboxTimer = null;
let planController = null;
let aiMonitor = null;
let systemMonitor = null;
let monitorClock = null;

const HEADER_HEIGHT = 44;
/** 截图时放大两倍画，图片清楚一些。 */
const SNAPSHOT_SCALE = 2;
const DEFAULT_SIZE = { width: 300, height: 640 };

/** 拖动排序、上移下移时只在同一类型里动。 */
function groupedSorting() {
  return settings.filter.startsWith('cat:') || !!settings.grouped;
}

function currentView() {
  const view = buildView(store, { filter: settings.filter, grouped: settings.grouped, now: new Date() });
  settings.filter = view.filter;
  view.ui = {
    collapsed: !!settings.collapsed,
    sound: !!settings.sound,
    hotkey: hotkeyLabel(),
    platform: process.platform,
  };
  return view;
}

let pushQueued = false;
function pushState() {
  if (pushQueued) return;
  pushQueued = true;
  setImmediate(() => {
    pushQueued = false;
    if (win && !win.isDestroyed()) win.webContents.send('state', currentView());
    updateTray();
  });
  pushMonitors();
}

/** 浮窗上的提示条。界面还没画好时先存着，画好了再显示。 */
let floatReady = false;
const queuedNotices = [];
function notice(text, kind = 'info') {
  if (!win || win.isDestroyed()) return;
  if (!floatReady) { queuedNotices.push({ text, kind }); return; }
  win.webContents.send('notice', { text, kind });
}

function trayTip() {
  const alerts = aiMonitor && aiMonitor.visible ? aiMonitor.alertCount : 0;
  if (alerts) return `浮窗待办：${alerts} 个 AI 对话有新进展`;
  const view = buildView(store, { filter: 'all', now: new Date() });
  const left = view.total - view.done;
  return `浮窗待办 · 还有 ${left} 件` + (view.overdueCount ? `（${view.overdueCount} 件已过期）` : '');
}

function hotkeyLabel() {
  return String(settings.hotkey || '').replace('Control', 'Ctrl').replace('CommandOrControl', 'Ctrl');
}

// ---------------------------------------------------------------------------
// 浮窗

function visibleOnSomeScreen(bounds) {
  return screen.getAllDisplays().some((d) => {
    const a = d.workArea;
    return bounds.x + 60 > a.x && bounds.x < a.x + a.width - 60 && bounds.y >= a.y - 10 && bounds.y < a.y + a.height - 30;
  });
}

function initialBounds() {
  const area = screen.getPrimaryDisplay().workArea;
  const saved = settings.bounds;
  if (test.snapshot) return { x: 0, y: 0, width: DEFAULT_SIZE.width * SNAPSHOT_SCALE, height: 700 * SNAPSHOT_SCALE };
  if (testing) return { x: 40, y: 40, width: DEFAULT_SIZE.width, height: DEFAULT_SIZE.height };
  if (saved && Number.isFinite(saved.x) && visibleOnSomeScreen(saved)) {
    const height = settings.collapsed ? HEADER_HEIGHT : Math.max(200, saved.height || DEFAULT_SIZE.height);
    return { x: saved.x, y: saved.y, width: Math.max(240, saved.width || DEFAULT_SIZE.width), height };
  }
  const width = DEFAULT_SIZE.width;
  const height = settings.collapsed ? HEADER_HEIGHT : Math.min(DEFAULT_SIZE.height, area.height - 40);
  return { x: area.x + area.width - width - 20, y: area.y + 20, width, height };
}

function createWindow() {
  const bounds = initialBounds();
  win = new BrowserWindow({
    ...bounds,
    minWidth: 240,
    minHeight: settings.collapsed ? HEADER_HEIGHT : 200,
    frame: false,
    resizable: !settings.collapsed,
    maximizable: false,
    minimizable: false,
    fullscreenable: false,
    alwaysOnTop: !!settings.alwaysOnTop,
    skipTaskbar: true,
    show: false,
    title: '浮窗待办',
    icon: iconPath,
    backgroundColor: nativeTheme.shouldUseDarkColors ? '#202020' : '#f3f3f3',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      spellcheck: false,
      offscreen: testing,
    },
  });
  win.setMenu(null);
  if (test.snapshot) {
    win.setMinimumSize(1, 1);
    win.setBounds(bounds);
    win.webContents.on('did-finish-load', () => win.webContents.setZoomFactor(SNAPSHOT_SCALE));
  }
  win.loadFile(path.join(__dirname, 'ui', 'float.html'));
  win.once('ready-to-show', () => { if (!testing) win.show(); });
  win.on('close', (event) => {
    if (!quitting && !testing) { event.preventDefault(); win.hide(); }
  });
  const remember = () => {
    if (testing || win.isDestroyed()) return;
    const b = win.getBounds();
    settings.bounds = { x: b.x, y: b.y, width: b.width, height: settings.collapsed ? (settings.bounds && settings.bounds.height) || DEFAULT_SIZE.height : b.height };
    saveSettings();
  };
  win.on('moved', remember);
  win.on('resized', remember);
  win.webContents.on('will-navigate', (event) => event.preventDefault());
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
}

function setCollapsed(collapsed) {
  if (!win) return;
  const b = win.getBounds();
  if (collapsed && !settings.collapsed) {
    settings.bounds = { x: b.x, y: b.y, width: b.width, height: b.height };
    settings.collapsed = true;
    win.setMinimumSize(240, HEADER_HEIGHT);
    win.setResizable(false);
    win.setBounds({ x: b.x, y: b.y, width: b.width, height: HEADER_HEIGHT });
  } else if (!collapsed && settings.collapsed) {
    settings.collapsed = false;
    const height = Math.max(200, (settings.bounds && settings.bounds.height) || DEFAULT_SIZE.height);
    win.setResizable(true);
    win.setMinimumSize(240, 200);
    win.setBounds({ x: b.x, y: b.y, width: b.width, height });
  }
  saveSettings();
  pushState();
}

/** 快捷键、托盘：浮窗没显示（或收起了）就叫出来并且可以直接打字；已经在前面就藏起来。 */
function summon() {
  if (!win) return;
  if (win.isVisible() && win.isFocused() && !settings.collapsed) { win.hide(); return; }
  if (settings.collapsed) setCollapsed(false);
  win.show();
  win.focus();
  win.webContents.send('ui', { type: 'focusInput' });
}

function toggleFromTray() {
  if (!win) return;
  if (win.isVisible()) win.hide();
  else { win.show(); win.focus(); }
}

// ---------------------------------------------------------------------------
// 托盘、快捷键、开机启动

function autostartEnabled() {
  try { return app.getLoginItemSettings().openAtLogin; } catch { return false; }
}
function setAutostart(on) {
  try { app.setLoginItemSettings({ openAtLogin: !!on, path: process.execPath }); } catch (error) { notice('没能设置开机启动：' + error.message, 'error'); }
}

function monitorMenuItems() {
  const items = [];
  if (aiMonitor && aiMonitor.available) {
    items.push(
      { label: '显示 AI 对话（Claude / Codex / Antigravity）', type: 'checkbox', checked: aiMonitor.enabled, click: (i) => setShowAI(i.checked) },
      { label: 'AI 对话结束时响一声', type: 'checkbox', checked: aiMonitor.sound, click: (i) => setAISound(i.checked) },
    );
  }
  items.push(
    { label: '显示资源监控（本机和服务器）', type: 'checkbox', checked: !!(systemMonitor && systemMonitor.enabled), click: (i) => setShowSystem(i.checked) },
    { label: '编辑服务器列表…', click: () => editServers() },
  );
  return items;
}

function trayMenu() {
  return Menu.buildFromTemplate([
    { label: '显示浮窗', click: () => { if (settings.collapsed) setCollapsed(false); win.show(); win.focus(); } },
    { label: 'AI 安排…', click: () => openPlanner('') },
    { label: syncMenuLabel(), click: () => openSyncWindow() },
    { type: 'separator' },
    { label: '始终置顶', type: 'checkbox', checked: !!settings.alwaysOnTop, click: (i) => setAlwaysOnTop(i.checked) },
    { label: '开机自动启动', type: 'checkbox', checked: autostartEnabled(), click: (i) => setAutostart(i.checked) },
    ...monitorMenuItems(),
    { type: 'separator' },
    { label: '打开数据文件夹', click: () => shell.openPath(dataDir) },
    { type: 'separator' },
    { label: '退出浮窗待办', click: () => { quitting = true; app.quit(); } },
  ]);
}

function trayImage(alert) {
  const name = process.platform === 'win32' ? (alert ? 'icon-alert.ico' : 'icon.ico') : (alert ? 'tray-alert.png' : 'tray.png');
  const image = nativeImage.createFromPath(path.join(ASSETS, name));
  return image.isEmpty() ? nativeImage.createFromPath(iconPath) : image;
}

function createTray() {
  tray = new Tray(trayImage(false));
  tray.setToolTip('浮窗待办');
  tray.on('click', toggleFromTray);
  tray.on('right-click', () => tray.popUpContextMenu(trayMenu()));
  updateTray();
}

/** 浮窗藏起来时也看得到：AI 对话有新进展时，托盘图标右下角多一个绿点，悬停写着有几个。 */
let trayAlert = false;
function updateTray() {
  if (!tray) return;
  const alert = !!(aiMonitor && aiMonitor.visible && aiMonitor.alertCount > 0);
  if (alert !== trayAlert) {
    trayAlert = alert;
    tray.setImage(trayImage(alert));
  }
  tray.setToolTip(trayTip());
}

function registerHotkey() {
  globalShortcut.unregisterAll();
  if (!settings.hotkey) return;
  let ok = false;
  try { ok = globalShortcut.register(settings.hotkey, summon); } catch { ok = false; }
  if (!ok) notice(`快捷键 ${hotkeyLabel()} 被别的程序占用了，用托盘图标打开浮窗。`, 'error');
}

function setAlwaysOnTop(on) {
  settings.alwaysOnTop = !!on;
  if (win) win.setAlwaysOnTop(settings.alwaysOnTop);
  saveSettings();
}

// ---------------------------------------------------------------------------
// 「AI 对话」「资源监控」两栏

function createMonitors() {
  // AI 对话
  // 记 Antigravity 每天步数起点的小文件，和清单放在一起
  const usageState = path.join(dataDir, 'ai-usage.json');
  if (test.aiDemo) {
    aiMonitor = new AIMonitor({ demo: true, demoLimit: test.aiLimit });
  } else if (test.aiHome || test.uitest) {
    const home = test.aiHome ? path.resolve(test.aiHome) : path.join(dataDir, 'ai-home');
    if (test.uitest) fs.mkdirSync(path.join(home, '.claude', 'sessions'), { recursive: true });
    aiMonitor = new AIMonitor({ home, env: {}, enabled: true, sound: !!test.uitest, silent: !test.uitest, usageState });
  } else if (testing) {
    aiMonitor = new AIMonitor({ home: os.homedir(), env: process.env, enabled: test.aiLive, sound: false, silent: true });
  } else {
    aiMonitor = new AIMonitor({ home: os.homedir(), env: process.env, enabled: settings.showAI !== false, sound: settings.aiSound !== false, usageState });
  }
  aiMonitor.on('change', () => { pushMonitors(); updateTray(); });
  aiMonitor.on('alert', ({ color }) => { if (win && !win.isDestroyed()) win.webContents.send('flash', { color }); });
  aiMonitor.on('sound', () => { if (win && !win.isDestroyed()) win.webContents.send('sound', 'ai'); });

  // 资源监控
  if (test.sysDemo) {
    systemMonitor = new system.SystemMonitor({ demo: system.demoMachines(Date.now()) });
  } else if (test.uitest) {
    // 界面测试：本机 + 一台假的服务器（test/fake-ssh.js 冒充 ssh，回一些固定的数）。
    const fake = path.join(__dirname, '..', 'test', 'fake-ssh.js');
    systemMonitor = new system.SystemMonitor({
      servers: [{ name: '测试服务器', host: 'fake-host' }], enabled: true,
      command: { file: process.execPath, args: () => [fake, 'ok'], env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' } },
    });
  } else if (testing) {
    systemMonitor = new system.SystemMonitor({ servers: test.sysLive ? system.loadServers(defaultDirectory()) : [], enabled: test.sysLive || test.sysLocal });
  } else {
    systemMonitor = new system.SystemMonitor({ servers: system.loadServers(dataDir), enabled: settings.showSystem !== false });
  }
  systemMonitor.on('change', pushMonitors);
  // 「3 分钟」「5 分钟前」「N 秒前的数据」这些字隔一会儿刷新一次。
  monitorClock = setInterval(pushMonitors, 10000);
}

function stopMonitors() {
  clearInterval(monitorClock);
  if (aiMonitor) aiMonitor.dispose();
  if (systemMonitor) systemMonitor.stop();
}

/** 本机的详情开着、这一栏也没折叠时，才统计各程序。 */
let programsWanted = false;
function applyPrograms() {
  if (systemMonitor) systemMonitor.setShowsPrograms(programsWanted && !settings.foldSystem && systemMonitor.visible);
}

/** 截图用：--sys-expand 时一打开就展开哪些。 */
function expandForTest() {
  if (test.sysExpand == null || !systemMonitor) return null;
  if (test.sysDemo && !system.RESOURCES.includes(test.sysExpand)) return { ...system.DEMO_EXPANDED };
  const res = system.RESOURCES.includes(test.sysExpand) ? test.sysExpand : 'cpu';
  return Object.fromEntries(systemMonitor.machines.map((m) => [m.id, res]));
}

function monitorsView() {
  const now = Date.now();
  const view = { ai: null, system: null, expand: expandForTest() };
  if (aiMonitor && aiMonitor.visible) {
    view.ai = monitorView.aiSection(aiMonitor.rows, now, { folded: !!settings.foldAI, collapsed: !!settings.collapsed, usage: aiMonitor.usage });
  }
  if (systemMonitor && systemMonitor.visible) {
    view.system = monitorView.systemSection(systemMonitor.machines, now,
      { folded: !!settings.foldSystem, localBase: process.platform === 'darwin' ? 1000 : 1024 });
  }
  return view;
}

let monitorsQueued = false;
let lastMonitors = '';
function pushMonitors() {
  if (monitorsQueued) return;
  monitorsQueued = true;
  setImmediate(() => {
    monitorsQueued = false;
    if (!win || win.isDestroyed()) return;
    const view = monitorsView();
    const text = JSON.stringify(view);
    if (text === lastMonitors) return;
    lastMonitors = text;
    win.webContents.send('monitors', view);
  });
}

function setShowAI(on) {
  settings.showAI = !!on;
  saveSettings();
  aiMonitor.setEnabled(!!on);
}

function setAISound(on) {
  settings.aiSound = !!on;
  saveSettings();
  aiMonitor.setSound(!!on);
}

function setShowSystem(on) {
  settings.showSystem = !!on;
  saveSettings();
  systemMonitor.setEnabled(!!on);
  applyPrograms();
}

/** 服务器列表是数据文件夹里的 servers.json：每台一个名字加一个 ssh 主机名。改完重新打开浮窗待办生效。 */
function editServers() {
  system.loadServers(dataDir); // 文件不存在时先生成一份空的
  system.writeServersGuide(dataDir);
  const files = [system.serversGuideFile(dataDir), system.serversFile(dataDir)];
  if (testing) return files;
  for (const file of files) {
    if (process.platform === 'win32') {
      try {
        const child = spawn('notepad.exe', [file], { detached: true, stdio: 'ignore' });
        child.on('error', () => shell.openPath(file));
        child.unref();
      } catch {
        shell.openPath(file);
      }
    } else {
      shell.openPath(file);
    }
  }
  notice('改好 servers.json 保存以后，退出并重新打开浮窗待办，就会连上这些服务器。');
  return files;
}

// ---------------------------------------------------------------------------
// 每分钟：换天整理、读 inbox、到点提醒、刷新「还有几分钟」之类的文字

function collectInbox() {
  clearTimeout(inboxTimer);
  const added = plan.collectInbox(store, { grace: 5000 });
  if (added.length) {
    const names = added.slice(0, 3).map((i) => i.title).join('、');
    notice(`收到 ${added.length} 条：${names}${added.length > 3 ? '…' : ''}`);
  }
  // 还有没读完的（可能正在写）：过一会儿再看。
  if (plan.inboxWaiting(dataDir)) inboxTimer = setTimeout(collectInbox, 2000);
}

function watchInbox() {
  const folder = plan.inboxFolder(dataDir);
  fs.mkdirSync(folder, { recursive: true });
  try {
    let debounce = null;
    inboxWatcher = fs.watch(folder, () => {
      clearTimeout(debounce);
      debounce = setTimeout(collectInbox, 200);
    });
    inboxWatcher.on('error', () => { /* 每分钟还会再看一次 */ });
  } catch { /* 每分钟还会再看一次 */ }
}

function tick() {
  const now = new Date();
  store.rolloverIfNeeded();
  collectInbox();
  // 睡眠醒来时只提醒最近十分钟里到点的，太早的不再响。
  const since = new Date(Math.max(lastTick.getTime(), now.getTime() - 10 * 60 * 1000));
  const due = store.becameDue(since, now);
  lastTick = now;
  if (due.length) remind(due);
  pushState();
  scheduleTick();
}

function scheduleTick() {
  clearTimeout(tickTimer);
  const now = Date.now();
  const next = Math.min(
    Math.floor(now / 60000) * 60000 + 60000 + 300,
    (() => { const m = store.nextDueMoment(new Date(now)); return m ? m.getTime() + 300 : Infinity; })(),
  );
  tickTimer = setTimeout(tick, Math.max(1000, next - now));
}

function remind(items) {
  if (!win || win.isDestroyed()) return;
  win.webContents.send('due', { ids: items.map((i) => i.id), sound: !!settings.sound });
  const titles = items.map((i) => i.title).join('、');
  notice(`到点了：${titles}`, 'due');
  if (process.platform === 'win32' && tray && (!win.isVisible() || settings.collapsed)) {
    tray.displayBalloon({ title: '到点了', content: titles, iconType: 'info' });
  }
}

// ---------------------------------------------------------------------------
// 浮窗里的操作

function parseDue(value) {
  if (!value) return null;
  return value instanceof DueDate ? value : DueDate.parse(String(value));
}

function moveBy(id, where) {
  const i = store.index(id);
  if (i < 0) return;
  const peers = store.peers(i, groupedSorting());
  const position = peers.indexOf(i);
  const target = where === 'top' ? 0 : position + where;
  if (target < 0 || target >= peers.length || target === position) return;
  store.move(id, store.items[peers[target]].id, groupedSorting());
}

const actions = {
  add(text, options = {}) {
    const item = store.add(String(text || ''), {
      category: options.category || null,
      urgent: !!options.urgent,
      due: parseDue(options.due),
      dueKind: options.dueKind === 'deadline' ? 'deadline' : 'plan',
    });
    if (item && item.dueKind === 'plan' && item.due && item.due.dayOffset(new Date()) > 0 && settings.filter !== 'schedule') {
      notice(`「${item.title}」安排在${item.due.label(new Date())}，到那天才出现在清单里。`);
    }
    return !!item;
  },
  toggle: (id) => store.toggle(id),
  rename: (id, title) => store.rename(id, String(title || '')),
  // 子项
  addSub(title, parent, after) {
    const node = store.addSubItem(String(title || ''), String(parent || ''), after ? String(after) : null);
    return node ? node.id : null;
  },
  toggleSub: (id) => store.toggleSub(id),
  renameSub: (id, title) => store.renameSub(id, String(title || '')),
  deleteSub: (id) => store.deleteSub(id),
  moveSub: (id, offset) => store.moveSub(id, offset < 0 ? -1 : 1),
  indentSub: (id) => store.indentSub(id),
  outdentSub: (id) => store.outdentSub(id),
  setFolded: (id, on) => store.setFolded(id, !!on),
  delete: (id) => store.delete(id),
  setUrgent: (id, on) => store.setUrgent(id, on),
  setDaily: (id, on) => store.setDaily(id, on),
  setCategory: (id, categoryId) => store.setCategory(id, categoryId),
  setDue: (id, due) => store.setDue(id, parseDue(due)),
  setDueKind: (id, kind) => store.setDueKind(id, kind),
  move: (id, targetId) => store.move(id, targetId, groupedSorting()),
  moveBy: (id, where) => moveBy(id, where),
  clearCompleted: () => store.clearCompleted(),
  addCategory: (name, color) => store.addCategory(name == null ? null : String(name), color || null),
  renameCategory: (id, name) => store.renameCategory(id, String(name || '')),
  setCategoryColor: (id, color) => store.setCategoryColor(id, color),
  deleteCategory: (id) => store.deleteCategory(id),
  moveCategory: (id, offset) => store.moveCategory(id, offset),
  setFilter(filter) { settings.filter = String(filter || 'all'); saveSettings(); pushState(); },
  setGrouped(on) { settings.grouped = !!on; saveSettings(); pushState(); },
  setCollapsed: (on) => setCollapsed(!!on),
  hide: () => win && win.hide(),
  setFold(which, on) {
    if (which === 'ai') settings.foldAI = !!on;
    else if (which === 'system') settings.foldSystem = !!on;
    else return;
    saveSettings();
    applyPrograms();
    pushMonitors();
  },
  // 浮窗里本机的详情开着 / 收起了。
  sysPrograms(on) { programsWanted = !!on; applyPrograms(); },
  aiOpen: (id) => aiMonitor && aiMonitor.open(String(id)),
  aiAckAll: () => aiMonitor && aiMonitor.acknowledgeAll(),
  setShowAI: (on) => setShowAI(on),
  setAISound: (on) => setAISound(on),
  setShowSystem: (on) => setShowSystem(on),
  editServers: () => editServers(),
  presets: (current) => duePresets(new Date(), current || null),
  today: () => DueDate.of(new Date()).dateString,
  dueLabel(value, kind) {
    const due = DueDate.parse(String(value || ''));
    return due ? (kind === 'deadline' ? '截止 ' : '') + due.label(new Date()) : '';
  },
};

// 原生的右键菜单、⋯ 菜单。点了菜单项以后有的直接改清单，有的告诉界面去做（比如打开改时间的小卡片）。

function popup(template, sender) {
  return new Promise((resolve) => {
    let chosen;
    const wrap = (items) => items.map((item) => {
      const copy = { ...item };
      if (copy.submenu) copy.submenu = wrap(copy.submenu);
      if (copy.choose !== undefined) {
        const value = copy.choose;
        delete copy.choose;
        const original = copy.click;
        copy.click = (...args) => { chosen = value; if (original) original(...args); resolve(value); };
      }
      return copy;
    });
    const menu = Menu.buildFromTemplate(wrap(template));
    const owner = BrowserWindow.fromWebContents(sender) || win;
    menu.popup({ window: owner, callback: () => setTimeout(() => resolve(chosen === undefined ? null : chosen), 30) });
  });
}

function categoryTemplate(current, choose, manage) {
  return [
    { label: '不分类', type: 'checkbox', checked: !current, click: () => choose(null) },
    ...store.categories.map((c) => ({ label: c.name, type: 'checkbox', checked: current === c.id, click: () => choose(c.id) })),
    { type: 'separator' },
    { label: '管理类型…', click: manage },
  ];
}

function dueTemplate(current, kind, choose, chooseKind, custom) {
  const presets = duePresets(new Date(), current ? current.string : null);
  return [
    ...presets.map((p) => ({ label: p.title, type: 'checkbox', checked: p.checked, click: () => choose(p.due) })),
    { label: '自定义日期和时间…', click: custom },
    { type: 'separator' },
    { label: '安排在这天：到那天才显示', type: 'checkbox', checked: kind === 'plan', click: () => chooseKind('plan') },
    { label: '截止日期：一直显示', type: 'checkbox', checked: kind === 'deadline', click: () => chooseKind('deadline') },
    { type: 'separator' },
    { label: '不定时间', type: 'checkbox', checked: !current, click: () => choose(null) },
  ];
}

function editDue(id, sender) {
  const item = store.find(id);
  if (!item) return;
  if (!item.due) store.setDue(id, DueDate.of(new Date()));
  sender.send('ui', { type: 'editDue', id });
}

const menus = {
  row(sender, id, sortable, expanded) {
    const item = store.find(id);
    if (!item) return null;
    const manage = () => sender.send('ui', { type: 'manageCategories' });
    const template = [];
    if (!item.done) template.push({ label: '添加子项', click: () => sender.send('ui', { type: 'subCompose', parent: id }) });
    if (item.children.length) {
      template.push({ label: expanded ? '收起子项' : '展开子项', click: () => sender.send('ui', { type: 'toggleSubs', id }) });
    }
    if (!item.done || item.children.length) template.push({ type: 'separator' });
    if (!item.done) {
      template.push(
        { label: '修改…', click: () => sender.send('ui', { type: 'edit', id }) },
        { label: item.urgent ? '取消紧急' : '标为紧急', click: () => store.setUrgent(id, !item.urgent) },
        { label: '类型', submenu: categoryTemplate(store.categoryID(item), (c) => store.setCategory(id, c), manage) },
        { label: '时间', submenu: dueTemplate(item.due, item.dueKind, (d) => store.setDue(id, parseDue(d)), (k) => store.setDueKind(id, k), () => editDue(id, sender)) },
      );
    }
    template.push({ label: item.daily ? '取消每天重复' : '设为每天重复', click: () => store.setDaily(id, !item.daily) });
    template.push({ type: 'separator' });
    if (sortable) {
      template.push(
        { label: '移到最前', click: () => moveBy(id, 'top') },
        { label: '上移', click: () => moveBy(id, -1) },
        { label: '下移', click: () => moveBy(id, 1) },
        { type: 'separator' },
      );
    }
    template.push({ label: '删除', click: () => store.delete(id) });
    return popup(template, sender);
  },
  /** 子项的右键菜单。 */
  sub(sender, id) {
    const node = store.subItem(id);
    if (!node) return null;
    const level = store.level(id);
    const parent = store.parentID(id);
    const siblings = store.subChildren(parent);
    const j = siblings.findIndex((n) => n.id === id);
    const max = SubTree.maxLevel;
    const template = [];
    if (level < max) template.push({ label: '添加子项', click: () => sender.send('ui', { type: 'subCompose', parent: id }) });
    template.push({ label: '在下面加一项', click: () => sender.send('ui', { type: 'subCompose', parent, after: id }) });
    template.push(
      { type: 'separator' },
      { label: '上移', enabled: j > 0, click: () => store.moveSub(id, -1) },
      { label: '下移', enabled: j < siblings.length - 1, click: () => store.moveSub(id, 1) },
    );
    if (level < max) {
      template.push({ label: '降一级（放到上一项下面）', enabled: j > 0 && level + 1 + SubTree.height(node.children) <= max, click: () => store.indentSub(id) });
    }
    if (level > 2) template.push({ label: '升一级', click: () => store.outdentSub(id) });
    template.push({ type: 'separator' }, { label: '删除', click: () => store.deleteSub(id) });
    return popup(template, sender);
  },
  category(sender, id) {
    const item = store.find(id);
    if (!item) return null;
    return popup(categoryTemplate(store.categoryID(item), (c) => store.setCategory(id, c), () => sender.send('ui', { type: 'manageCategories' })), sender);
  },
  due(sender, id) {
    const item = store.find(id);
    if (!item || item.done) return null;
    return popup(dueTemplate(item.due, item.dueKind, (d) => store.setDue(id, parseDue(d)), (k) => store.setDueKind(id, k), () => editDue(id, sender)), sender);
  },
  /** 输入栏的「类型」按钮：选给下一条用的类型。 */
  newCategory(sender, current) {
    const template = [
      { label: '不分类', type: 'checkbox', checked: !current, choose: { category: null } },
      ...store.categories.map((c) => ({ label: c.name, type: 'checkbox', checked: current === c.id, choose: { category: c.id } })),
      { type: 'separator' },
      { label: '管理类型…', choose: { manage: true } },
    ];
    return popup(template, sender);
  },
  /** 输入栏的「时间」按钮：选给下一条用的时间。 */
  newDue(sender, current, kind) {
    const presets = duePresets(new Date(), current || null);
    return popup([
      ...presets.map((p) => ({ label: p.title, type: 'checkbox', checked: p.checked, choose: { due: p.due } })),
      { label: '自定义日期和时间…', choose: { custom: true } },
      { type: 'separator' },
      { label: '安排在这天：到那天才显示', type: 'checkbox', checked: kind !== 'deadline', choose: { kind: 'plan' } },
      { label: '截止日期：一直显示', type: 'checkbox', checked: kind === 'deadline', choose: { kind: 'deadline' } },
      { type: 'separator' },
      { label: '不定时间', type: 'checkbox', checked: !current, choose: { due: null } },
    ], sender);
  },
  color(sender, id) {
    const c = store.category(id);
    if (!c) return null;
    const { PALETTE, PALETTE_NAMES } = require('./core/store');
    return popup(PALETTE.map((color) => ({ label: PALETTE_NAMES[color], type: 'checkbox', checked: c.color === color, click: () => store.setCategoryColor(id, color) })), sender);
  },
  more(sender) {
    const view = buildView(store, { filter: 'all', now: new Date() });
    return popup([
      { label: '清除已完成', enabled: view.finished.some((i) => !i.daily), click: () => store.clearCompleted() },
      { label: '待办按类型分组显示', type: 'checkbox', checked: !!settings.grouped, click: (i) => actions.setGrouped(i.checked) },
      { label: '待办到点时响一声', type: 'checkbox', checked: !!settings.sound, click: (i) => { settings.sound = i.checked; saveSettings(); pushState(); } },
      { label: 'AI 安排…', accelerator: 'Ctrl+Enter', click: () => openPlanner('') },
      { label: syncMenuLabel(), click: () => openSyncWindow() },
      { label: '管理类型…', click: () => sender.send('ui', { type: 'manageCategories' }) },
      { type: 'separator' },
      { label: '始终置顶', type: 'checkbox', checked: !!settings.alwaysOnTop, click: (i) => setAlwaysOnTop(i.checked) },
      { label: '开机自动启动', type: 'checkbox', checked: autostartEnabled(), enabled: process.platform === 'win32', click: (i) => setAutostart(i.checked) },
      { label: `快捷键 ${hotkeyLabel()}：随时叫出浮窗`, enabled: false },
      ...monitorMenuItems(),
      { type: 'separator' },
      { label: '打开数据文件夹', click: () => shell.openPath(dataDir) },
      { label: '隐藏浮窗', click: () => win.hide() },
      { label: '退出浮窗待办', click: () => { quitting = true; app.quit(); } },
    ], sender);
  },
};

// ---------------------------------------------------------------------------
// 「AI 安排」窗口

function openPlanner(text) {
  if (planWin && !planWin.isDestroyed()) {
    if (text) planWin.webContents.send('plan:text', text);
    if (!testing) { planWin.show(); planWin.focus(); }
    return planWin;
  }
  const near = win && !win.isDestroyed() ? win.getBounds() : null;
  const area = screen.getPrimaryDisplay().workArea;
  const width = 460;
  const height = 640;
  let x = near ? near.x - width - 12 : area.x + (area.width - width) / 2;
  if (x < area.x) x = near ? near.x + near.width + 12 : area.x + 20;
  planWin = new BrowserWindow({
    width, height, minWidth: 380, minHeight: 480,
    x: Math.round(Math.min(x, area.x + area.width - width)), y: Math.round(near ? near.y : area.y + 40),
    title: 'AI 安排',
    icon: iconPath,
    show: false,
    alwaysOnTop: !!settings.alwaysOnTop,
    autoHideMenuBar: true,
    backgroundColor: nativeTheme.shouldUseDarkColors ? '#202020' : '#f3f3f3',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      spellcheck: false,
      offscreen: testing,
    },
  });
  planWin.setMenu(null);
  if (test.snapshot) {
    planWin.setMinimumSize(1, 1);
    planWin.setBounds({ x: 0, y: 0, width: width * SNAPSHOT_SCALE, height: 600 * SNAPSHOT_SCALE });
    planWin.webContents.on('did-finish-load', () => planWin.webContents.setZoomFactor(SNAPSHOT_SCALE));
  }
  planWin.loadFile(path.join(__dirname, 'ui', 'plan.html'), { query: { text: text || '' } });
  planWin.once('ready-to-show', () => { if (!testing) planWin.show(); });
  planWin.on('closed', () => {
    if (planController) planController.abort();
    planWin = null;
  });
  planWin.webContents.on('will-navigate', (event, url) => {
    event.preventDefault();
    if (/^https:\/\//.test(url)) shell.openExternal(url);
  });
  planWin.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https:\/\//.test(url)) shell.openExternal(url);
    return { action: 'deny' };
  });
  return planWin;
}

// ---------------------------------------------------------------------------
// 同步：和 Mac、iPhone 经自己的服务器同步（core/sync.js、core/syncengine.js）

/** 正在用的那份数据（Windows）：凭证和密钥用 DPAPI 加密放在 %LOCALAPPDATA%\FloatTodo；测试、--data-dir 时放在数据文件夹里。 */
function syncKeepsSecretsSafely() {
  return process.platform === 'win32' && !testing && !option('--data-dir') && safeStorage.isEncryptionAvailable();
}

function createSync() {
  const secrets = syncKeepsSecretsSafely()
    ? new ProtectedSecretStore(path.join(app.getPath('userData'), 'sync-secrets.json'), safeStorage)
    : new FileSecretStore(path.join(dataDir, 'sync-secrets.json'));
  const name = String(os.hostname() || '').trim();
  const engine = new SyncEngine({
    store,
    secrets,
    // net.fetch 走 Windows 的网络设置（包括系统代理）。
    fetch: (url, init) => net.fetch(url, init),
    deviceName: (name || 'Windows 电脑').slice(0, 40),
  });
  engine.on('change', pushSyncState);
  if (test.view === 'sync' && !flag('--sync-off')) engine.loadDemo(flag('--sync-pair'));
  else if (!testing) engine.start();
  return engine;
}

function syncMenuLabel() {
  const label = sync && sync.isConnected ? sync.shortLabel : '';
  return label ? `同步（${label}）…` : '同步（手机、电脑）…';
}

function syncView() {
  const view = sync.view();
  if (view.pairing) {
    const rows = qr.encode(view.pairing.link);
    view.pairing.qr = rows ? qr.svg(rows, { size: 156 }) : '';
  }
  view.keyWhere = syncKeepsSecretsSafely() ? '密钥用 Windows 自带的加密存在这台电脑上。' : '密钥存在数据文件夹的 sync-secrets.json 里。';
  return view;
}

function pushSyncState() {
  if (syncWin && !syncWin.isDestroyed()) syncWin.webContents.send('sync:state', syncView());
}

/** 做一件可能出错的事，出错了把原因（中文）交给界面显示。 */
async function syncRun(fn) {
  try {
    await fn();
    return { ok: true };
  } catch (error) {
    if (error && error.cancelled) return { ok: true };
    return { error: error && error.message ? error.message : String(error) };
  }
}

/** 问一句「确定吗」。测试时不弹窗，按 syncConfirmAnswer 回答。 */
let syncConfirmAnswer = true;
async function syncConfirm(message, detail, action) {
  if (testing) return syncConfirmAnswer;
  const parent = syncWin && !syncWin.isDestroyed() ? syncWin : undefined;
  const { response } = await dialog.showMessageBox(parent, {
    type: 'warning', title: '同步', message, detail, buttons: [action, '取消'], defaultId: 1, cancelId: 1, noLink: true,
  });
  return response === 0;
}

function openSyncWindow() {
  if (syncWin && !syncWin.isDestroyed()) {
    if (!testing) { syncWin.show(); syncWin.focus(); }
    return syncWin;
  }
  const near = win && !win.isDestroyed() ? win.getBounds() : null;
  const area = screen.getPrimaryDisplay().workArea;
  const width = 460;
  const height = 520;
  let x = near ? near.x - width - 12 : area.x + (area.width - width) / 2;
  if (x < area.x) x = near ? near.x + near.width + 12 : area.x + 20;
  syncWin = new BrowserWindow({
    width, height, useContentSize: true, resizable: false, maximizable: false, minimizable: false, fullscreenable: false,
    x: Math.round(Math.min(x, area.x + area.width - width)), y: Math.round(near ? near.y : area.y + 40),
    title: '同步',
    icon: iconPath,
    show: false,
    alwaysOnTop: !!settings.alwaysOnTop,
    autoHideMenuBar: true,
    backgroundColor: nativeTheme.shouldUseDarkColors ? '#202020' : '#f3f3f3',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      spellcheck: false,
      offscreen: testing,
    },
  });
  syncWin.setMenu(null);
  if (test.snapshot) {
    syncWin.setMinimumSize(1, 1);
    syncWin.setContentSize(width * SNAPSHOT_SCALE, height * SNAPSHOT_SCALE);
    syncWin.webContents.on('did-finish-load', () => syncWin.webContents.setZoomFactor(SNAPSHOT_SCALE));
  }
  syncWin.loadFile(path.join(__dirname, 'ui', 'sync.html'));
  syncWin.once('ready-to-show', () => { if (!testing) syncWin.show(); });
  syncWin.on('closed', () => {
    syncWin = null;
    if (sync) sync.closePairing();
  });
  syncWin.webContents.on('will-navigate', (event) => event.preventDefault());
  syncWin.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  return syncWin;
}

ipcMain.handle('sync:state', () => syncView());
ipcMain.handle('sync:create', (event, server) => syncRun(() => sync.create(String(server || ''))));
ipcMain.handle('sync:join', (event, link) => syncRun(() => sync.join(String(link || ''))));
ipcMain.handle('sync:now', () => { sync.syncNow(); return true; });
ipcMain.handle('sync:pair', () => syncRun(() => sync.offerPairing()));
ipcMain.handle('sync:closePairing', () => { sync.closePairing(); return true; });
ipcMain.handle('sync:devices', () => sync.refreshDevices().then(() => true));
let copiedForTest = '';
ipcMain.handle('sync:copyLink', () => {
  if (!sync.pairing) return false;
  // 测试时不动系统剪贴板（用的人可能正复制着东西）。
  if (testing) copiedForTest = sync.pairing.link;
  else clipboard.writeText(sync.pairing.link);
  return true;
});
ipcMain.handle('sync:remove', async (event, id, name) => {
  const yes = await syncConfirm(`把「${String(name || '')}」移出同步？`, '那台设备马上就不能再同步了（它上面的待办还在）。手机丢了也可以这样把它踢出去。', '移出');
  return yes ? syncRun(() => sync.remove(String(id || ''))) : { ok: false };
});
ipcMain.handle('sync:disconnect', async () => {
  const yes = await syncConfirm('断开同步？', '这台电脑上的待办都还在，只是不再和别的设备同步。以后可以用配对链接重新加入。', '断开');
  return yes ? syncRun(() => sync.disconnect()) : { ok: false };
});
ipcMain.on('sync:resize', (event, height) => {
  if (!syncWin || syncWin.isDestroyed() || BrowserWindow.fromWebContents(event.sender) !== syncWin) return;
  const area = screen.getDisplayMatching(syncWin.getBounds()).workArea;
  const zoom = test.snapshot ? SNAPSHOT_SCALE : 1;
  const wanted = Math.round(Math.max(200, Math.min(Number(height) || 0, area.height - 40)) * zoom);
  const [w, h] = syncWin.getContentSize();
  if (Math.abs(h - wanted) > 1) syncWin.setContentSize(w, wanted);
});

function aiSettings(provider) {
  const s = ai.loadAISettings(settings.ai, provider || null);
  if (test.aiEndpoint) s.baseURL = test.aiEndpoint;
  return s;
}

function describeTask(task, now) {
  const { due, kind } = plan.resolveTime(task, now);
  let category = null;
  let text = task.text || null;
  let fields = null;
  if (task.text && !task.title) fields = plan.toItemFields(task, now, store.categories);
  const name = task.category ? task.category.toLowerCase() : null;
  const hit = fields ? store.category(fields.category) : (name ? store.categories.find((c) => c.name.toLowerCase() === name) : null);
  if (hit) category = { name: hit.name, color: hit.color };
  const d = fields ? fields.due : due;
  const k = fields ? fields.dueKind : kind;
  return {
    task,
    title: fields ? fields.title : task.title.trim(),
    text,
    label: d ? (k === 'deadline' ? '截止 ' : '') + d.label(now) : '不定时间',
    symbol: !d ? 'inbox' : k === 'deadline' ? 'hourglass' : d.hasTime ? 'clock' : 'calendar',
    state: !d ? null : k === 'deadline' ? d.state(now) : d.planState(now),
    category,
    urgent: fields ? fields.urgent : task.urgent === true,
    daily: task.daily === true,
    steps: plan.stepLines(task.children),
  };
}

const PLAN_DEMO = {
  text: '明天上午跑 Western，下午两点到四点组会；周五前把第二轮审稿意见回了；要订 β-actin 和 HRP 二抗两种抗体，还有枪头；每天整理实验记录。',
  note: '明天上午留给 Western，下午是组会；审稿意见按截止日期放着，一直显示；订的东西放在「订实验用品」下面，不定时间。',
};
function planDemoTasks(now) {
  const tomorrow = DueDate.of(new Date(now.getTime() + 86400000)).dateString;
  const friday = (() => { const d = new Date(now); d.setDate(d.getDate() + ((5 - d.getDay() + 7) % 7 || 7)); return DueDate.of(d).dateString; })();
  return [
    { title: '跑 Western blot', category: '实验', kind: 'plan', date: tomorrow, start: '09:00', end: '12:00' },
    { title: '组会', kind: 'plan', date: tomorrow, start: '14:00', end: '16:00' },
    { title: '回复第二轮审稿意见', category: '文章', kind: 'deadline', date: friday, urgent: true },
    { title: '订实验用品', category: '实验', kind: 'todo', children: [{ title: '抗体', children: ['β-actin', 'HRP 二抗'] }, '枪头'] },
    { title: '整理实验记录', category: '实验', kind: 'todo', daily: true },
  ].map((t) => plan.normalizeTask(t));
}

function planInit(event) {
  const s = aiSettings();
  const has = {};
  for (const p of Object.keys(ai.PROVIDERS)) has[p] = !!readKey(p);
  const result = { settings: s, providers: ai.PROVIDERS, hasKey: has, keepsKeys: canKeepKeys(), testing };
  if (test.snapshot && test.view === 'plan') {
    const now = new Date();
    result.demo = { text: PLAN_DEMO.text, note: PLAN_DEMO.note, drafts: planDemoTasks(now).map((t) => describeTask(t, now)) };
  }
  return result;
}

ipcMain.handle('plan:init', planInit);
ipcMain.handle('plan:settings', (event, provider) => {
  const s = aiSettings(provider);
  return { settings: s, hasKey: !!readKey(s.provider) };
});
ipcMain.handle('plan:saveSettings', (event, s) => {
  if (!s || !ai.PROVIDERS[s.provider]) return false;
  settings.ai = ai.saveAISettings(settings.ai, s);
  saveSettings();
  return true;
});
ipcMain.handle('plan:saveKey', (event, provider, key) => {
  if (!ai.PROVIDERS[provider]) return false;
  return writeKey(provider, key);
});
ipcMain.handle('plan:removeKey', (event, provider) => (ai.PROVIDERS[provider] ? writeKey(provider, '') : false));
ipcMain.handle('plan:run', async (event, text, includeContext) => {
  if (planController) planController.abort();
  const controller = new AbortController();
  planController = controller;
  const s = aiSettings();
  s.includeContext = includeContext !== false;
  const now = new Date();
  try {
    // net.fetch 走 Windows 的网络设置（包括系统代理），和浏览器一样能连上的它就能连上。
    const envelope = await ai.runPlanner(s, readKey(s.provider), text, ai.planContext(store, now, s.includeContext), { signal: controller.signal, fetch: net.fetch });
    return { ok: true, note: envelope.note, drafts: envelope.tasks.map((t) => describeTask(t, now)) };
  } catch (error) {
    return { ok: false, code: error.code || 'error', error: error.message || String(error) };
  } finally {
    if (planController === controller) planController = null;
  }
});
ipcMain.handle('plan:cancel', () => { if (planController) planController.abort(); });
ipcMain.handle('plan:apply', (event, tasks) => {
  const list = (Array.isArray(tasks) ? tasks : []).map((t) => { try { return plan.normalizeTask(t); } catch { return null; } }).filter(Boolean);
  const added = store.addPlanned(list, plan.toItemFields);
  if (added.length) {
    const later = added.filter((i) => i.dueKind === 'plan' && i.due && i.due.dayOffset(new Date()) > 0).length;
    notice(`AI 安排的 ${added.length} 条已经加进来了` + (later ? `（其中 ${later} 条安排在以后，到那天才出现，在「日程」里看得到）` : '。'));
  }
  return added.length;
});

// ---------------------------------------------------------------------------
// 和界面说话

ipcMain.handle('state', () => currentView());
ipcMain.handle('monitors', () => { const view = monitorsView(); lastMonitors = JSON.stringify(view); return view; });
ipcMain.handle('act', (event, name, ...args) => {
  const fn = actions[name];
  if (!fn) throw new Error('没有这个操作：' + name);
  return fn(...args);
});
ipcMain.handle('menu', (event, kind, ...args) => {
  const fn = menus[kind];
  return fn ? fn(event.sender, ...args) : null;
});
ipcMain.handle('plan:open', (event, text) => { openPlanner(String(text || '')); return true; });
ipcMain.on('rendered', (event) => {
  const w = BrowserWindow.fromWebContents(event.sender);
  if (!w) return;
  if (w === win && !floatReady) {
    floatReady = true;
    for (const n of queuedNotices.splice(0)) win.webContents.send('notice', n);
  }
  w.emit('floattodo-rendered');
});

// ---------------------------------------------------------------------------
// 测试：截图、模拟操作

function waitRendered(w, timeout = 8000) {
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, timeout);
    w.once('floattodo-rendered', () => { clearTimeout(timer); setTimeout(resolve, 400); });
  });
}

function seedDemo() {
  const now = new Date();
  const s = store;
  const at = (minutes) => DueDate.of(new Date(now.getTime() + minutes * 60000), true);
  const inProgress = DueDate.of(new Date(now.getTime() - 30 * 60000), true);
  const endMinute = Math.min(inProgress.minute + 150, 23 * 60 + 59);
  s.add('跑 Western blot，下午三点前上样', { category: 'experiment', urgent: true, due: inProgress.withTime(inProgress.minute, endMinute > inProgress.minute ? endMinute : null) });
  const meeting = at(180);
  if (meeting.dayOffset(now) === 0) s.add('组会', { due: meeting.withTime(meeting.minute, Math.min(meeting.minute + 60, 23 * 60 + 59)) });
  s.add('回复导师的邮件', { due: DueDate.of(now) });
  s.add('准备下周的课 @明天');
  s.add('回复审稿意见', { category: 'paper', due: DueDate.of(new Date(now.getTime() + 2 * 86400000)), dueKind: 'deadline' });
  s.add('订抗体', { category: 'experiment' });
  s.add('改 Figure 3 的配色', { category: 'paper' });
  s.add('整理实验记录', { category: 'experiment' });
  const daily = s.items.find((i) => i.title === '整理实验记录');
  s.setDaily(daily.id, true);
  s.add('交报销单');
  s.toggle(s.items.find((i) => i.title === '交报销单').id);
  if (!flag('--no-sub')) {
    // 子项示例：跑 Western 分成几步（上样下面再分一层），审稿意见按审稿人分开、先收起来。
    const western = s.items.find((i) => i.title.startsWith('跑 Western')).id;
    const first = s.addSubItem('配胶', western);
    const load = s.addSubItem('上样', western);
    s.addSubItem('样品 1–6', load.id);
    s.addSubItem('Marker', load.id);
    s.addSubItem('转膜、封闭', western);
    s.toggleSub(first.id);
    const review = s.items.find((i) => i.title === '回复审稿意见').id;
    s.toggleSub(s.addSubItem('Reviewer 1', review).id);
    s.addSubItem('Reviewer 2', review);
    s.addSubItem('Reviewer 3', review);
    s.setFolded(review, true);
  }
}

async function snapshot(file) {
  if (test.theme) nativeTheme.themeSource = test.theme;
  if (flag('--demo') || test.view === 'plan') seedDemo();
  let target = win;
  if (test.view === 'plan') target = openPlanner('');
  if (test.view === 'sync') target = openSyncWindow();
  await waitRendered(target);
  if (test.view === 'edit') {
    // 平时要点开才看得到的：改时间的小卡片、类型管理、悬停时的按钮、提示条。
    await win.webContents.executeJavaScript(`(() => {
      const f = window.__floattodo;
      f.ui.managing = true;
      const rows = [...document.querySelectorAll('#list .row')];
      const meeting = rows.find((r) => r.querySelector('.title').textContent === '组会') || rows[1];
      f.openDueCard(meeting.dataset.id, f.rowsById.get(meeting.dataset.id).due.string, 'plan');
      rows.find((r) => r.querySelector('.title').textContent === '订抗体')?.classList.add('force-actions');
      return true;
    })()`, true);
    notice('收到 2 条：从命令行来的、写组会幻灯片');
    pushState();
    await new Promise((resolve) => setTimeout(resolve, 600));
  }
  const compose = option('--sub-compose');
  if (compose) {
    // 在标题以这几个字开头的那一条下面打开加子项的输入框。
    const owner = store.items.find((i) => i.title.startsWith(compose));
    if (owner) await win.webContents.executeJavaScript(`window.__floattodo.beginSubItem(${JSON.stringify(owner.id)})`, true);
    await new Promise((resolve) => setTimeout(resolve, 400));
  }
  const image = await target.webContents.capturePage();
  fs.writeFileSync(file, image.toPNG());
  const size = image.getSize();
  process.stdout.write(`snapshot ${size.width}x${size.height} → ${file}\n`);
  quitting = true;
  stopMonitors();
  app.exit(0);
}

// ---------------------------------------------------------------------------
// 启动

if (!testing && !app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', () => { if (win) { if (settings.collapsed) setCollapsed(false); win.show(); win.focus(); } });
  app.whenReady().then(async () => {
    if (process.platform === 'darwin' && app.dock) app.dock.hide();
    store = new TodoStore(dataDir);
    store.onChange(pushState);
    sync = createSync();
    if (testing && !test.snapshot) settings.filter = 'all';
    createMonitors();
    createWindow();
    collectInbox();
    watchInbox();
    scheduleTick();
    powerMonitor.on('resume', () => {
      tick();
      // 睡醒后网络要过几秒才恢复，稍等一下再重连服务器。
      setTimeout(() => { if (systemMonitor) systemMonitor.reconnect(); }, 5000);
      setTimeout(() => { if (sync) sync.syncNow(); }, 3000);
    });
    nativeTheme.on('updated', pushState);
    if (test.snapshot) {
      await waitRendered(win);
      await snapshot(path.resolve(test.snapshot));
      return;
    }
    if (test.uitest) {
      let code = 1;
      try {
        const { runUITest } = require('./uitest');
        code = await runUITest({
          win: () => win, planWin: () => planWin, store: () => store, settings, dataDir, test, waitRendered, openPlanner, setCollapsed,
          aiMonitor: () => aiMonitor, systemMonitor: () => systemMonitor, editServers,
          sync: () => sync, syncWin: () => syncWin, openSyncWindow, setSyncConfirm: (yes) => { syncConfirmAnswer = !!yes; }, copiedLink: () => copiedForTest,
        });
      } catch (error) {
        process.stdout.write(`界面测试没能跑完：${error && error.stack ? error.stack : error}\n`);
      }
      quitting = true;
      stopMonitors();
      app.exit(code);
      return;
    }
    createTray();
    registerHotkey();
    if (!settings.welcomed) {
      notice(`浮窗在屏幕右上角，${hotkeyLabel()} 随时叫出来；任务栏右下角的托盘里也有图标。`);
      settings.welcomed = true;
      saveSettings();
    }
  });
  app.on('window-all-closed', () => { if (testing) app.quit(); });
  app.on('before-quit', () => { quitting = true; });
  app.on('will-quit', () => {
    if (sync) sync.stop();
    globalShortcut.unregisterAll();
    stopMonitors();
    clearTimeout(settingsTimer);
    if (!testing) writeJSON(settingsFile, settings);
    if (inboxWatcher) inboxWatcher.close();
  });
}
