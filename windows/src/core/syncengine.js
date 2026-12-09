'use strict';
// 同步的联网部分（和 Mac 版 SyncClient.swift 一样）：连服务器、上传下载改动包、配对新设备。
// 盯着本机清单的改动，加密上传；一直等着服务器上的新改动，合并进本机清单。
// 只用传进来的 fetch（浮窗里是 Electron 的 net.fetch，走 Windows 的代理设置；测试时是 Node 自带的）。

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { EventEmitter } = require('events');
const { SyncMap, SyncReplica, SyncCrypto, SyncLink, SyncServerAddress } = require('./sync');
const { DEFAULT_CATEGORIES } = require('./store');

// ---------------------------------------------------------------------------
// 出错

const MESSAGES = {
  badServer: '服务器地址不对：要以 https:// 开头（本机测试可以用 http://127.0.0.1）',
  badLink: '配对链接不对：要以 floattodo://pair 开头，整串复制过来',
  closed: '这台服务器不能再新建同步：请在已经连上的设备上点「添加设备」，用配对链接加入',
  unauthorized: '这台设备已经被移出同步（或者凭证不对），需要重新配对',
  wrongKey: '服务器上的内容解不开：配对链接里的密钥和别的设备的不一样',
  notConnected: '还没有连上同步',
};

class SyncError extends Error {
  /** code：上面那几种，或者 network（连不上）、server（服务器出错）。 */
  constructor(code, { text = '', status = 0, error = '' } = {}) {
    let message = MESSAGES[code];
    if (code === 'network') message = `连不上服务器：${text}`;
    if (code === 'server') message = `服务器出错（${status}）：${text}`;
    super(message || code);
    this.code = code;
    this.text = text;
    this.status = status;
    this.error = error;
  }
}

/** 不用再等了（断开了、换了设置、退出了）：不算出错。 */
class Cancelled extends Error {
  constructor() { super('cancelled'); this.cancelled = true; }
}

/** 连不上的原因，说成人话。 */
function networkText(error) {
  const raw = `${error && error.message ? error.message : error} ${error && error.cause ? `${error.cause.code || ''} ${error.cause.message || ''}` : ''}`;
  if (/NAME_NOT_RESOLVED|ENOTFOUND|EAI_AGAIN/.test(raw)) return '找不到这个服务器（地址写错了，或者没联网）';
  if (/INTERNET_DISCONNECTED|ENETUNREACH|NETWORK_CHANGED|ADDRESS_UNREACHABLE/.test(raw)) return '没有联网';
  if (/CONNECTION_REFUSED|ECONNREFUSED/.test(raw)) return '服务器拒绝连接（服务可能没开）';
  if (/CONNECTION_RESET|ECONNRESET|CONNECTION_CLOSED|EMPTY_RESPONSE|socket hang up|UND_ERR_SOCKET|other side closed/.test(raw)) return '连接被断开了';
  if (/CERT|certificate|SSL/i.test(raw)) return '服务器的证书不对';
  if (/PROXY/.test(raw)) return '代理连不上';
  if (/TimeoutError|TIMED_OUT|ETIMEDOUT|timeout/i.test(raw)) return '等了太久没有回应';
  const cause = error && error.cause && error.cause.message;
  return String(cause || (error && error.message) || error);
}

/** 等一会儿；signal 一停就不等了。 */
function sleep(ms, signal) {
  return new Promise((resolve) => {
    if (signal && signal.aborted) { resolve(); return; }
    const timer = setTimeout(done, ms);
    function done() {
      clearTimeout(timer);
      if (signal) signal.removeEventListener('abort', done);
      resolve();
    }
    if (signal) signal.addEventListener('abort', done, { once: true });
  });
}

// ---------------------------------------------------------------------------
// 密钥放哪里：设备凭证（token）和加密密钥（key）

/** 测试、调试（--data-dir）时用：放在那个数据文件夹里的一个文件，不动系统的钥匙。 */
class FileSecretStore {
  constructor(file) { this.file = file; }

  load() { try { return JSON.parse(fs.readFileSync(this.file, 'utf8')) || {}; } catch { return {}; } }

  read(name) {
    const value = this.load()[name];
    return typeof value === 'string' && value ? Buffer.from(value, 'base64') : null;
  }

  write(name, data) {
    const all = this.load();
    if (data && data.length) all[name] = Buffer.from(data).toString('base64'); else delete all[name];
    try {
      if (!Object.keys(all).length) { fs.rmSync(this.file, { force: true }); return true; }
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      writePrivate(this.file, JSON.stringify(all));
      return true;
    } catch {
      return false;
    }
  }
}

/** 正式使用（Windows）：用系统自带的加密（DPAPI，只有当前 Windows 用户能解开）存在一个文件里，不进数据文件夹。 */
class ProtectedSecretStore extends FileSecretStore {
  constructor(file, safeStorage) {
    super(file);
    this.safeStorage = safeStorage;
  }

  read(name) {
    const value = this.load()[name];
    if (typeof value !== 'string' || !value) return null;
    try { return Buffer.from(this.safeStorage.decryptString(Buffer.from(value, 'base64')), 'base64'); } catch { return null; }
  }

  write(name, data) {
    const all = this.load();
    if (data && data.length) {
      all[name] = this.safeStorage.encryptString(Buffer.from(data).toString('base64')).toString('base64');
    } else {
      delete all[name];
    }
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      writePrivate(this.file, JSON.stringify(all));
      return true;
    } catch {
      return false;
    }
  }
}

/** 写文件（先写临时文件再换掉），只有自己能读。 */
function writePrivate(file, text) {
  const temporary = file + '.tmp';
  fs.writeFileSync(temporary, text, { encoding: 'utf8', mode: 0o600 });
  try {
    fs.renameSync(temporary, file);
  } catch {
    // Windows 上文件偶尔被杀毒软件占着，改名失败：直接写。
    fs.writeFileSync(file, text, { encoding: 'utf8', mode: 0o600 });
    try { fs.unlinkSync(temporary); } catch { /* 无所谓 */ }
  }
  try { fs.chmodSync(file, 0o600); } catch { /* Windows 上没有这个 */ }
}

// ---------------------------------------------------------------------------
// 服务器接口

const isNum = (x) => typeof x === 'number' && isFinite(x);
const isStr = (x) => typeof x === 'string';
const SHAPES = {
  health: (r) => typeof r.ok === 'boolean' && isNum(r.protocol) && typeof r.open === 'boolean',
  joined: (r) => isStr(r.space) && isStr(r.device) && isStr(r.token),
  batches: (r) => typeof r.reset === 'boolean' && isNum(r.snapshot_upto) && isNum(r.latest) && typeof r.more === 'boolean'
    && Array.isArray(r.batches) && r.batches.every((b) => b && Number.isSafeInteger(b.seq) && isStr(b.device) && isStr(b.blob)),
  snapshot: (r) => Number.isSafeInteger(r.upto) && (r.blob == null || isStr(r.blob)),
  pairing: (r) => isStr(r.code) && isNum(r.expires),
  devices: (r) => Array.isArray(r.devices) && r.devices.every((d) => d && isStr(d.id) && isStr(d.name) && isNum(d.created) && isNum(d.last_seen)),
  pushed: (r) => Number.isSafeInteger(r.seq),
  saved: (r) => r.ok === true && Number.isSafeInteger(r.upto),
  done: (r) => typeof r.ok === 'boolean',
};

class SyncAPI {
  constructor(base, token, fetch) {
    this.base = base;
    this.token = token;
    this.fetch = fetch;
  }

  /** 发一个请求，读回 JSON。shape：回答应该长什么样（SHAPES 里的名字）。 */
  async call(method, route, shape, { query = null, body = null, timeout = 20000, signal = null } = {}) {
    let url = this.base + route;
    if (query) {
      url += '?' + Object.keys(query).sort().map((k) => `${encodeURIComponent(k)}=${encodeURIComponent(query[k])}`).join('&');
    }
    const headers = { Accept: 'application/json', 'Cache-Control': 'no-store' };
    if (this.token) headers.Authorization = 'Bearer ' + this.token;
    let payload;
    if (body) payload = JSON.stringify(body);
    else if (method !== 'GET') payload = '{}';
    if (payload !== undefined) headers['Content-Type'] = 'application/json';
    const timer = AbortSignal.timeout(timeout);
    const combined = signal ? AbortSignal.any([signal, timer]) : timer;
    let status = 0;
    let text = '';
    try {
      const response = await this.fetch(url, { method, headers, body: payload, signal: combined, cache: 'no-store', redirect: 'error' });
      status = response.status;
      text = await response.text();
    } catch (error) {
      if (signal && signal.aborted) throw new Cancelled();
      if (timer.aborted) throw new SyncError('network', { text: '等了太久没有回应' });
      throw new SyncError('network', { text: networkText(error) });
    }
    let value = null;
    try { value = JSON.parse(text); } catch { /* 不是 JSON */ }
    const ok = status >= 200 && status < 300;
    if (ok && value && typeof value === 'object' && SHAPES[shape](value)) return value;
    const failure = value && typeof value === 'object' && isStr(value.error) ? value : null;
    if (status === 401) throw new SyncError('unauthorized');
    if (status === 403 && failure && failure.error === 'closed') throw new SyncError('closed');
    if (ok || !failure) {
      // 不是这个服务的回答（比如中间的代理挡住了、或者地址不对）
      throw new SyncError('server', { status, error: 'unexpected', text: status === 0 ? '没有回应' : '回答看不懂，这个地址可能不是同步服务' });
    }
    throw new SyncError('server', { status, error: failure.error, text: isStr(failure.message) ? failure.message : failure.error });
  }
}

// ---------------------------------------------------------------------------
// 同步

/** 一次最多传多少个改动（防止一个包太大）。 */
const OPS_PER_BATCH = 4000;

const PHASE_LABELS = { off: '', connecting: '连接中', ok: '已连上', offline: '暂时连不上', failed: '需要处理', revoked: '需要处理' };

class SyncEngine extends EventEmitter {
  /**
   * store：TodoStore；secrets：放 token 和 key 的地方；fetch：发请求用的函数；deviceName：这台电脑叫什么。
   * pollWait：长轮询一次等多久（秒）；debounce：清单改了以后等多久再记改动（毫秒）。
   */
  constructor({ store, secrets, fetch, deviceName = '', now = () => new Date(), pollWait = 25, debounce = 500 }) {
    super();
    this.store = store;
    this.secrets = secrets;
    this.fetch = fetch;
    this.deviceName = deviceName;
    this.now = now;
    this.pollWait = pollWait;
    this.debounce = debounce;

    // 界面看得到的
    this.config = null;
    this.phase = { kind: 'off', text: '' };
    this.lastSync = null;
    this.devices = [];
    this.pairing = null;
    this.pendingCount = 0;
    this.isDemo = false;

    this.replica = null;
    this.key = null;
    this.token = null;
    this.generation = 0;
    this.life = new AbortController();
    this.pollAbort = null;
    this.pushTask = null;
    this.pushAgain = false;
    this.setupTask = null;
    this.unwatch = null;
    this.watchTimer = null;
    this.saveTimer = null;
    this.retryDelay = 2;
    this.lastCompact = null;
    this.changeQueued = false;
  }

  get configFile() { return path.join(this.store.directory, 'sync.json'); }
  get stateFile() { return path.join(this.store.directory, 'sync-state.json'); }
  get isConnected() { return !!this.config; }

  /** 界面用的样子（没有密钥和凭证）。 */
  view() {
    return {
      connected: !!this.config,
      server: this.config ? this.config.server : '',
      deviceName: this.config ? this.config.deviceName : this.deviceName,
      device: this.config ? this.config.device : '',
      phase: this.phase,
      label: PHASE_LABELS[this.phase.kind] || '',
      lastSync: this.lastSync ? this.lastSync.getTime() : null,
      devices: this.devices.map((d) => ({ id: d.id, name: d.name, created: d.created, lastSeen: d.last_seen, current: !!d.current })),
      pairing: this.pairing ? { link: this.pairing.link, expires: this.pairing.expires } : null,
      pendingCount: this.pendingCount,
      demo: this.isDemo,
    };
  }

  /** 菜单上的一两个字。 */
  get shortLabel() { return PHASE_LABELS[this.phase.kind] || ''; }

  changed() {
    if (this.changeQueued) return;
    this.changeQueued = true;
    setImmediate(() => {
      this.changeQueued = false;
      this.emit('change');
    });
  }

  setPhase(kind, text = '') {
    if (this.phase.kind === kind && this.phase.text === text) return;
    this.phase = { kind, text };
    this.changed();
  }

  // 启动和停止

  /** 读上次的设置；连着同步的话开始工作。 */
  start() {
    if (this.isDemo || this.config) return;
    let saved;
    try { saved = JSON.parse(fs.readFileSync(this.configFile, 'utf8')); } catch { return; }
    if (!saved || !isStr(saved.server) || !isStr(saved.space) || !isStr(saved.device)) return;
    const token = this.secrets.read('token');
    const key = this.secrets.read('key');
    if (!token || !key || key.length !== 32) return;
    this.config = { server: saved.server, space: saved.space, device: saved.device, deviceName: isStr(saved.deviceName) ? saved.deviceName : '' };
    this.token = token.toString('utf8');
    this.key = key;
    let state = null;
    try { state = SyncReplica.fromJSON(JSON.parse(fs.readFileSync(this.stateFile, 'utf8'))); } catch { /* 没有或者坏了：重新来一遍 */ }
    this.changed();
    if (state && state.device === this.config.device) {
      this.replica = state;
      this.pendingCount = state.pending.length;
      this.begin();
    } else {
      this.setUp(true);
    }
  }

  /** 退出前：把还没记下的改动记下来、存盘。 */
  stop() {
    if (this.replica && !this.isDemo) this.captureLocal();
    this.halt();
    this.saveNow();
  }

  /** 停下所有正在等的、正在传的。 */
  halt() {
    this.generation += 1;
    this.life.abort();
    this.life = new AbortController();
    if (this.pollAbort) this.pollAbort.abort();
    this.pollAbort = null;
    this.pushTask = null;
    this.setupTask = null;
    if (this.unwatch) this.unwatch();
    this.unwatch = null;
    clearTimeout(this.watchTimer);
    this.watchTimer = null;
  }

  begin() {
    this.setPhase('connecting');
    if (this.unwatch) this.unwatch();
    this.unwatch = this.store.onChange(() => {
      clearTimeout(this.watchTimer);
      this.watchTimer = setTimeout(() => this.localChanged(), this.debounce);
    });
    this.captureLocal();
    this.startPolling();
    this.requestPush();
  }

  // 连接

  async checkServer(address) {
    const server = SyncServerAddress.normalize(address);
    if (!server) throw new SyncError('badServer');
    return new SyncAPI(server, null, this.fetch).call('GET', '/v1/health', 'health');
  }

  /** 在这台设备上新建同步（服务器上的第一台设备）。本机的清单原样传上去。 */
  async create(address, deviceName = this.deviceName) {
    const server = SyncServerAddress.normalize(address);
    if (!server) throw new SyncError('badServer');
    const api = new SyncAPI(server, null, this.fetch);
    const joined = await api.call('POST', '/v1/spaces', 'joined', { body: { name: '浮窗待办', device_name: deviceName } });
    await this.connect({ server, space: joined.space, device: joined.device, deviceName }, joined.token, SyncCrypto.newKey(), false);
  }

  /** 用配对链接加入：先读服务器上已有的，再把本机独有的并进去。text：粘贴进来的链接。 */
  async join(text, deviceName = this.deviceName) {
    const link = SyncLink.parse(text);
    if (!link) throw new SyncError('badLink');
    const api = new SyncAPI(link.server, null, this.fetch);
    const joined = await api.call('POST', '/v1/pairings/claim', 'joined', { body: { code: link.code, device_name: deviceName } });
    if (joined.space !== link.space) throw new SyncError('badLink');
    await this.connect({ server: link.server, space: joined.space, device: joined.device, deviceName }, joined.token, link.key, true);
  }

  async connect(config, token, key, joining) {
    this.halt();
    this.secrets.write('token', Buffer.from(token, 'utf8'));
    this.secrets.write('key', key);
    this.config = config;
    this.token = token;
    this.key = key;
    this.replica = null;
    this.pendingCount = 0;
    fs.rmSync(this.stateFile, { force: true });
    this.saveConfig();
    this.setPhase('connecting');
    this.changed();
    try {
      await this.initialSync(joining, this.generation);
    } catch (error) {
      if (error.cancelled) return;
      if (error.code === 'wrongKey') {
        await this.disconnect();
        throw error;
      }
      // 服务器那边已经认了这台设备，只是第一次合并没做完：在后台接着试。
      this.report(error);
      this.setUp(joining);
    }
  }

  /** 连上了但还没做过第一次合并（比如上次做到一半断网了）：稍后再试。 */
  setUp(joining) {
    const gen = this.generation;
    const task = {};
    this.setupTask = task;
    const signal = this.life.signal;
    (async () => {
      while (this.setupTask === task && gen === this.generation && !this.replica && this.config) {
        try {
          await this.initialSync(joining, gen);
          return;
        } catch (error) {
          if (error.cancelled || gen !== this.generation) return;
          this.report(error);
          if (error.code === 'unauthorized' || error.code === 'wrongKey') return;
          await sleep(this.retryDelay * 1000, signal);
          this.retryDelay = Math.min(this.retryDelay * 2, 60);
        }
      }
    })();
  }

  async initialSync(joining, gen) {
    const { config, key, token } = this;
    if (!config || !key || !token) throw new SyncError('notConnected');
    const signal = this.life.signal;
    const api = new SyncAPI(config.server, token, this.fetch);
    const fresh = new SyncReplica(config.device);
    fresh.day = this.store.day;
    let after = 0;
    for (;;) {
      const reply = await api.call('GET', '/v1/batches', 'batches', { query: { after: String(after) }, signal });
      if (reply.reset) {
        const snap = await api.call('GET', '/v1/snapshot', 'snapshot', { signal });
        if (snap.blob != null) fresh.applyAll(this.open(snap.blob, config));
        after = snap.upto;
        continue;
      }
      for (const batch of reply.batches) fresh.applyAll(this.open(batch.blob, config));
      if (reply.batches.length) after = reply.batches[reply.batches.length - 1].seq;
      if (!reply.more) break;
    }
    if (this.config !== config || gen !== this.generation) throw new Cancelled();
    fresh.cursor = after;
    this.ensureIds();
    const defaults = joining ? new Set(DEFAULT_CATEGORIES.map((c) => c.id)) : new Set();
    fresh.importLocal({ items: this.store.items, categories: this.store.categories }, defaults);
    this.replica = fresh;
    this.rebuildStore();
    this.saveNow();
    this.retryDelay = 2;
    this.begin();
  }

  open(blob, config) {
    try { return SyncCrypto.openOps(blob, this.key, config.space); } catch { throw new SyncError('wrongKey'); }
  }

  /** 断开同步：本机清单留着，服务器上把这台设备移掉（连不上就算了）。 */
  async disconnect() {
    const { config, token } = this;
    if (config && token && !this.isDemo) {
      try { await new SyncAPI(config.server, token, this.fetch).call('DELETE', `/v1/devices/${encodeURIComponent(config.device)}`, 'done', { timeout: 8000 }); } catch { /* 连不上就算了 */ }
    }
    this.forget();
  }

  forget() {
    this.halt();
    clearTimeout(this.saveTimer);
    this.saveTimer = null;
    if (!this.isDemo) {
      this.secrets.write('token', null);
      this.secrets.write('key', null);
      fs.rmSync(this.configFile, { force: true });
      fs.rmSync(this.stateFile, { force: true });
    }
    this.config = null;
    this.token = null;
    this.key = null;
    this.replica = null;
    this.devices = [];
    this.pairing = null;
    this.pendingCount = 0;
    this.lastSync = null;
    this.isDemo = false;
    this.phase = { kind: 'off', text: '' };
    this.changed();
  }

  // 设备

  api() {
    if (!this.config || !this.token) throw new SyncError('notConnected');
    return new SyncAPI(this.config.server, this.token, this.fetch);
  }

  async offerPairing() {
    if (this.isDemo) return;
    const { config, key } = this;
    if (!config || !key) throw new SyncError('notConnected');
    const reply = await this.api().call('POST', '/v1/pairings', 'pairing', { signal: this.life.signal });
    if (this.config !== config) return;
    this.pairing = { link: SyncLink.url({ server: config.server, space: config.space, code: reply.code, key }), expires: reply.expires * 1000 };
    this.changed();
  }

  closePairing() {
    if (!this.pairing || this.isDemo) return;
    this.pairing = null;
    this.changed();
  }

  async refreshDevices() {
    if (!this.config || !this.token || this.isDemo) return;
    try {
      const reply = await this.api().call('GET', '/v1/devices', 'devices', { signal: this.life.signal });
      this.devices = reply.devices;
      this.changed();
    } catch (error) {
      if (!error.cancelled) this.report(error);
    }
  }

  async remove(id) {
    await this.api().call('DELETE', `/v1/devices/${encodeURIComponent(id)}`, 'done', { signal: this.life.signal });
    await this.refreshDevices();
  }

  // 平时的同步

  /** 马上同步一次（比如从睡眠醒来、点了「立即同步」）。 */
  syncNow() {
    if (!this.replica || this.isDemo) return;
    this.captureLocal();
    this.requestPush();
    this.retryDelay = 2;
    this.startPolling();
  }

  localChanged() {
    if (!this.replica) return;
    this.captureLocal();
    this.requestPush();
  }

  /** 清单里的编号都得是 UUID（Mac 版是这样存的）：手改文件改坏了的，换一个新的。 */
  ensureIds() {
    let fixed = false;
    const fix = (node) => {
      if (!SyncMap.isUUID(node.id)) { node.id = crypto.randomUUID().toUpperCase(); fixed = true; } else if (node.id !== node.id.toUpperCase()) { node.id = node.id.toUpperCase(); fixed = true; }
      for (const child of node.children || []) fix(child);
    };
    for (const item of this.store.items) fix(item);
    if (fixed) this.store.save();
  }

  /** 本机清单和合并好的样子比一比，不一样的记成改动。
   * 刚过零点整理过（日期变了），这次记下的改动算作零点那一刻的：比别的设备今天的改动旧。 */
  captureLocal() {
    const replica = this.replica;
    if (!replica) return;
    this.ensureIds();
    const local = { items: this.store.items, categories: this.store.categories };
    let stamp;
    const start = startOfDay(this.store.day);
    if (replica.day && replica.day !== this.store.day && start) stamp = Math.max(start.getTime(), 2);
    else stamp = replica.nextStamp(this.now());
    replica.day = this.store.day;
    const count = replica.capture(local, stamp);
    if (this.pendingCount !== replica.pending.length) { this.pendingCount = replica.pending.length; this.changed(); }
    if (count > 0) this.scheduleSave();
    // 有的改动输给了别的设备更新的改动：清单要按合并好的样子改回来。
    this.rebuildStore();
  }

  rebuildStore() {
    if (!this.replica) return;
    const current = { items: this.store.items, categories: this.store.categories };
    const built = this.replica.build(SyncMap.foldedFlags(this.store.items), this.now());
    if (!SyncMap.same(built, current)) this.store.replaceAll(built);
  }

  /** 收到别的设备的改动：先记下本机的改动，再合并，再拼回清单。 */
  ingest(ops, cursor) {
    if (!this.replica) return;
    this.captureLocal();
    const replica = this.replica;
    if (!replica) return;
    replica.applyAll(ops);
    if (cursor != null) replica.cursor = Math.max(replica.cursor, cursor);
    this.rebuildStore();
    // 拼回去的时候整理过（比如子项都勾完了，上一级自动勾上），这些也要传出去
    this.captureLocal();
    this.scheduleSave();
    if (this.replica && this.replica.pending.length) this.requestPush();
  }

  requestPush() {
    if (!this.replica || !this.replica.pending.length || this.isDemo) return;
    if (this.pushTask && this.pushTask.gen === this.generation) {
      this.pushAgain = true;
      return;
    }
    const task = { gen: this.generation };
    this.pushTask = task;
    this.pushLoop(task).finally(() => { if (this.pushTask === task) this.pushTask = null; });
  }

  async pushLoop(task) {
    const signal = this.life.signal;
    do {
      this.pushAgain = false;
      try {
        await this.pushPending(task.gen, signal);
        if (this.phase.kind === 'offline') this.setPhase('ok');
      } catch (error) {
        if (error.cancelled || task.gen !== this.generation) break;
        this.report(error);
        if (error.code === 'unauthorized') break;
        await sleep(this.retryDelay * 1000, signal);
        this.retryDelay = Math.min(this.retryDelay * 2, 60);
        this.pushAgain = !!(this.replica && this.replica.pending.length && this.config && task.gen === this.generation);
      }
    } while (this.pushAgain && task.gen === this.generation);
  }

  async pushPending(gen, signal) {
    while (gen === this.generation && this.replica && this.replica.pending.length && this.config && this.key && this.token) {
      const { config, replica } = this;
      const ops = replica.pending.slice(0, OPS_PER_BATCH);
      const blob = SyncCrypto.sealOps(ops, this.key, config.space);
      await this.api().call('POST', '/v1/batches', 'pushed', { body: { blob }, signal, timeout: 60000 });
      if (this.config !== config || this.replica !== replica || gen !== this.generation) return;
      replica.pending.splice(0, Math.min(ops.length, replica.pending.length));
      this.pendingCount = replica.pending.length;
      this.lastSync = this.now();
      this.scheduleSave();
      this.changed();
    }
  }

  startPolling() {
    if (this.pollAbort) this.pollAbort.abort();
    const abort = new AbortController();
    this.pollAbort = abort;
    const signal = AbortSignal.any([abort.signal, this.life.signal]);
    (async () => {
      while (!signal.aborted && this.replica) {
        const ok = await this.pollOnce(signal);
        if (!ok && !signal.aborted) {
          await sleep(this.retryDelay * 1000, signal);
          this.retryDelay = Math.min(this.retryDelay * 2, 60);
        }
      }
    })();
  }

  async pollOnce(signal) {
    try {
      await this.pull(this.phase.kind === 'ok' ? this.pollWait : 0, signal);
      if (signal.aborted) return true;
      this.setPhase('ok');
      this.lastSync = this.now();
      this.retryDelay = 2;
      this.changed();
      return true;
    } catch (error) {
      if (error.cancelled || signal.aborted) return true;
      this.report(error);
      return false;
    }
  }

  async pull(wait, signal) {
    const { config, key, token, replica } = this;
    if (!config || !key || !token || !replica) throw new SyncError('notConnected');
    const api = new SyncAPI(config.server, token, this.fetch);
    let after = replica.cursor;
    let waiting = wait;
    for (;;) {
      const reply = await api.call('GET', '/v1/batches', 'batches', {
        query: { after: String(after), wait: String(waiting) }, timeout: (waiting + 20) * 1000, signal,
      });
      if (this.config !== config || signal.aborted) throw new Cancelled();
      if (reply.reset) {
        const snap = await api.call('GET', '/v1/snapshot', 'snapshot', { signal });
        if (this.config !== config) throw new Cancelled();
        const ops = snap.blob != null ? this.open(snap.blob, config) : [];
        this.ingest(ops, snap.upto);
        after = snap.upto;
        waiting = 0;
        continue;
      }
      const others = reply.batches.filter((b) => b.device !== config.device);
      // 有新设备传来改动（刚配对好的那台）：设备列表跟着更新。
      if (this.devices.length && others.some((b) => !this.devices.some((d) => d.id === b.device))) this.refreshDevices();
      const ops = [];
      let failed = 0;
      for (const batch of others) {
        try { ops.push(...SyncCrypto.openOps(batch.blob, key, config.space)); } catch { failed += 1; }
      }
      if (failed > 0 && failed === others.length) throw new SyncError('wrongKey');
      if (reply.batches.length) {
        const last = reply.batches[reply.batches.length - 1].seq;
        this.ingest(ops, last);
        after = last;
      }
      if (reply.more) {
        waiting = 0;
        continue;
      }
      const now = this.now().getTime();
      if (reply.compact === true && this.replica && this.replica.cursor >= reply.latest
        && (this.lastCompact == null || now - this.lastCompact > 3600 * 1000)) {
        this.lastCompact = now;
        try { await this.uploadSnapshot(api, signal); } catch { /* 下次再说 */ }
      }
      return;
    }
  }

  /** 服务器上攒的改动包太多了：传一份整理好的全量（加密的），服务器就可以把旧的删掉。 */
  async uploadSnapshot(api, signal) {
    const { config, key, replica } = this;
    if (!config || !key || !replica || replica.pending.length) return;
    const blob = SyncCrypto.sealOps(replica.snapshotOps(), key, config.space);
    await api.call('PUT', '/v1/snapshot', 'saved', { body: { upto: replica.cursor, blob }, timeout: 60000, signal });
  }

  report(error) {
    if (!this.config) return;
    switch (error && error.code) {
      case 'unauthorized':
        this.setPhase('revoked', MESSAGES.unauthorized);
        if (this.pollAbort) this.pollAbort.abort();
        break;
      case 'wrongKey':
        this.setPhase('failed', MESSAGES.wrongKey);
        break;
      case 'network':
        this.setPhase('offline', error.text);
        break;
      default:
        this.setPhase('offline', error && error.message ? error.message : String(error));
    }
  }

  // 存盘

  saveConfig() {
    if (!this.config) return;
    try {
      fs.mkdirSync(this.store.directory, { recursive: true });
      writePrivate(this.configFile, JSON.stringify(this.config, null, 2));
    } catch (error) {
      console.error('FloatTodo: 保存同步设置失败：', error.message);
    }
  }

  scheduleSave() {
    if (this.saveTimer) return;
    this.saveTimer = setTimeout(() => this.saveNow(), 1000);
  }

  saveNow() {
    clearTimeout(this.saveTimer);
    this.saveTimer = null;
    if (!this.replica || !this.config || this.isDemo) return;
    try {
      writePrivate(this.stateFile, JSON.stringify(this.replica));
    } catch (error) {
      console.error('FloatTodo: 保存同步状态失败：', error.message);
    }
  }

  // 调试

  /** 截图用的示例：连着一台服务器、两台设备，可以正在添加第三台。 */
  loadDemo(showPairing) {
    this.isDemo = true;
    this.config = { server: 'https://todo.example.com', space: 'demo', device: 'pc1', deviceName: '我的 Windows 电脑' };
    this.phase = { kind: 'ok', text: '' };
    const t = this.now().getTime() / 1000;
    this.lastSync = new Date((t - 12) * 1000);
    this.devices = [
      { id: 'mac1', name: '我的 MacBook', created: t - 86400 * 9, last_seen: t - 40 },
      { id: 'pc1', name: '我的 Windows 电脑', created: t - 86400 * 2, last_seen: t, current: true },
      { id: 'phone1', name: 'iPhone', created: t - 86400, last_seen: t - 300 },
    ];
    if (showPairing) {
      this.pairing = {
        link: SyncLink.url({ server: 'https://todo.example.com', space: 'demo', code: 'K7Q2M9XR4T', key: Buffer.alloc(32, 7) }),
        expires: (t + 540) * 1000,
      };
    }
    this.changed();
  }
}

function startOfDay(day) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(day || '');
  if (!m) return null;
  const date = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
  return isNaN(date) ? null : date;
}

module.exports = { SyncEngine, SyncAPI, SyncError, FileSecretStore, ProtectedSecretStore, OPS_PER_BATCH, PHASE_LABELS, sleep };
