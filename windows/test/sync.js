'use strict';
// 同步的检查（和 Mac 版 SelfTestSync.swift 同一批）：位置字符串、清单和记录、两台设备合并、加密、配对链接、二维码；
// 还有 Mac 版写出来的东西（加密包、链接、记录）这边读得懂、写出来一字不差；
// 找得到同步服务的脚本（在代码目录里跑）时，再在本机起一个真的服务，两台设备真的同步一遍。

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');
const { spawn, spawnSync } = require('child_process');
const { FracIndex, SyncMap, SyncReplica, SyncCrypto, SyncLink, SyncServerAddress, canonical } = require('../src/core/sync');
const { SyncEngine, FileSecretStore } = require('../src/core/syncengine');
const { TodoStore, DEFAULT_CATEGORIES } = require('../src/core/store');
const { DueDate } = require('../src/core/due');
const qr = require('../src/core/qr');

/** Mac 版（Sync.swift）写出来的：密钥是 0、1、2……31，同步空间 space-vector。 */
const MAC = {
  blob: 'MEAU57kD32jQ8cRtczKkJrUPERfL+z5bfFFvqIer0O3yMoN4RdCaXi8HxtAvnupuKywgl6rcygkuRrVlD33WgDIcjqipvYNcWx2NXtV5Fnz60mI3Q4ubIp2re32SRwjaigvOyq/dIBdljuedkpabaJHlAbyGgn2aGyif2axCIEsrSaOxNhQALyU6pCysnNDRe+C3Bl8qZeFCaDA8HGmJeP8xm10neWLQIGW8eaeO6HQkRHJ/9m0oSIfTkQ0izuqmlmOi8ssD',
  ops: [
    ['i:0a1b2c3d-0000-4000-8000-00000000000a', 'title', '订抗体 🧪 "引号" / 斜杠', 1796600000123, 'dev-mac'],
    ['i:0a1b2c3d-0000-4000-8000-00000000000a', 'done', true, 1796600000124, 'dev-mac'],
    ['i:0a1b2c3d-0000-4000-8000-00000000000a', 'doneAt', null, 1, 'dev-mac'],
    ['c:experiment', 'pos', 'i', 2, 'dev-mac'],
  ],
  link: 'floattodo://pair?u=https://todo.example.com&s=space-vector&c=K7Q2M9XR4T&k=AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8',
  records: {
    'c:experiment': { color: 'green', name: '实验' },
    'c:paper': { color: 'blue', name: '文章' },
    'i:0a1b2c3d-0000-4000-8000-00000000000a': {
      category: 'paper', createdAt: '2026-12-06T23:33:20Z', daily: true, done: false, doneAt: null, due: '2026-12-11 15:00',
      dueKind: 'deadline', title: '写引言', urgent: true,
    },
    's:0a1b2c3d-0000-4000-8000-00000000000b': {
      done: true, item: 'i:0a1b2c3d-0000-4000-8000-00000000000a', parent: 'i:0a1b2c3d-0000-4000-8000-00000000000a', title: '子项',
    },
  },
  order: {
    cats: ['c:experiment', 'c:paper'],
    'i:0a1b2c3d-0000-4000-8000-00000000000a': ['s:0a1b2c3d-0000-4000-8000-00000000000b'],
    root: ['i:0a1b2c3d-0000-4000-8000-00000000000a'],
  },
};
const VECTOR_KEY = Buffer.from([...Array(32).keys()]);

const date = (day, hour) => new Date(2026, 11, day, hour);

/** 不联网的一台「设备」：一份清单加一份同步状态，规则和 SyncEngine 一样。 */
class Device {
  constructor(dir, device, now) {
    this.now = now;
    this.store = new TodoStore(dir, () => this.now);
    this.replica = new SyncReplica(device);
    this.replica.day = this.store.day;
  }

  get local() { return { items: this.store.items, categories: this.store.categories }; }

  capture() {
    let stamp;
    if (this.replica.day && this.replica.day !== this.store.day) {
      stamp = new Date(this.now.getFullYear(), this.now.getMonth(), this.now.getDate()).getTime();
    } else {
      stamp = this.replica.nextStamp(this.now);
    }
    this.replica.day = this.store.day;
    this.replica.capture(this.local, stamp);
    this.rebuild();
  }

  rebuild() {
    const built = this.replica.build(SyncMap.foldedFlags(this.store.items), this.now);
    if (!SyncMap.same(built, this.local)) this.store.replaceAll(built);
  }

  receive(ops) {
    this.capture();
    this.replica.applyAll(ops);
    this.rebuild();
    this.capture();
  }

  take() {
    this.capture();
    const ops = this.replica.pending;
    this.replica.pending = [];
    return ops;
  }

  titles() {
    const subs = (list) => list.map((n) => (n.done ? '✓' : '') + n.title + (n.children.length ? `(${subs(n.children)})` : '')).join(',');
    return this.store.items.map((i) => (i.done ? '✓' : '') + i.title + (i.children.length ? `(${subs(i.children)})` : ''));
  }

  id(title) { return this.store.items.find((i) => i.title === title).id; }
}

async function run({ check, eq, root, sleep }) {
  // ---------------------------------------------------------------- 位置字符串
  process.stdout.write('同步·位置\n');
  check(FracIndex.between(null, null) === 'i', '位置：空清单里第一条在正中间（i）');
  const keys = [FracIndex.between(null, null)];
  let ok = true;
  for (let step = 0; step < 400; step += 1) {
    const at = step % 3 === 0 ? 0 : step % 3 === 1 ? keys.length : Math.floor(Math.random() * (keys.length + 1));
    const key = FracIndex.between(at === 0 ? null : keys[at - 1], at === keys.length ? null : keys[at]);
    if (!FracIndex.isValid(key) || (at > 0 && !(keys[at - 1] < key)) || (at < keys.length && !(key < keys[at]))) ok = false;
    keys.splice(at, 0, key);
  }
  check(ok && eq(keys, keys.slice().sort()) && keys.every((k) => k.length < 40),
    `位置：前、后、中间插 400 次，始终从小到大、不以 0 结尾（最长 ${Math.max(...keys.map((k) => k.length))} 个字）`);
  check(FracIndex.between('1', '2') > '1' && FracIndex.between('1', '2') < '2' && FracIndex.between(null, '1') < '1' && FracIndex.between('z', null) > 'z',
    '位置：相邻的两个之间、最前、最后都插得进去');
  check(!FracIndex.isValid('a0') && !FracIndex.isValid('') && !FracIndex.isValid('A') && FracIndex.isValid('a1'), '位置：以 0 结尾、空的、大写的都不算');
  const lis = FracIndex.longestIncreasing([{ index: 0, key: 'c' }, { index: 1, key: 'a' }, { index: 2, key: 'b' }, { index: 3, key: 'd' }, { index: 4, key: 'b' }]);
  check(eq([...lis].sort(), [1, 2, 3]), '位置：找最长的一串从小到大（不用动的那些）');
  // 和 Mac 版算出来的一样（这几个是 Mac 版的结果）
  check(eq([FracIndex.between('a', 'b'), FracIndex.between('az', 'b'), FracIndex.between(null, '1'), FracIndex.between('zz', null), FracIndex.between('1', '11')],
    ['ai', 'azi', '0i', 'zzi', '10i']), '位置：和 Mac 版取出来的一模一样');

  // ---------------------------------------------------------------- 清单和记录
  process.stdout.write('同步·记录\n');
  {
    const now = date(6, 9);
    const store = new TodoStore(path.join(root, 'sync-map'), () => now);
    store.add('订试剂 #实验 !!');
    store.add('写引言 #文章 @周五前');
    const order = store.items[0].id;
    store.addSubItem('抗体', order);
    const sub = store.addSubItem('引物', order);
    store.addSubItem('F1', sub.id);
    store.toggleSub(store.subChildren(sub.id)[0].id);
    store.setFolded(order, true);
    store.add('周会');
    store.toggle(store.items.find((i) => i.title === '周会').id);
    store.addCategory('组会');

    const replica = new SyncReplica('a');
    const original = { items: store.items, categories: store.categories };
    replica.capture(original, 5);
    const built = replica.build(SyncMap.foldedFlags(store.items), now);
    check(SyncMap.same(built, original), '记录：清单拆成记录再拼回来，一模一样');
    check(built.items[0].folded === true && built.items[0].children[1].children[0].done === true, '记录：本机的收起状态保留，三级子项也在');
    check(eq(built.items.map((i) => i.title), original.items.map((i) => i.title)) && eq(built.categories.map((c) => c.name), original.categories.map((c) => c.name)),
      '记录：顺序也一样（待办、类型）');
    check(built.items[0].id === original.items[0].id && /^[0-9A-F-]{36}$/.test(built.items[0].id), '记录：拼回来的编号还是原来的（大写，和 Mac 版存的一样）');
    check(replica.capture({ items: store.items, categories: store.categories }, 6) === 0, '记录：没改动时再比一次，记不出改动');
    const { records } = SyncMap.flatten(original);
    check(Object.keys(records).every((k) => k === k.toLowerCase() || k.startsWith('c:')), '记录：记录名里的编号一律小写（和 Mac 版一样）');
    check(Object.values(records).filter((r) => r.createdAt).every((r) => /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(r.createdAt)), '记录：日期写成到秒的 UTC 时间');
    const text = JSON.stringify(replica);
    const decoded = SyncReplica.fromJSON(JSON.parse(text));
    check(decoded && canonical(decoded.records) === canonical(replica.records) && eq(decoded.pending, replica.pending), '记录：同步状态存盘再读回来不变');
    check(text.includes('["订试剂",5,"a"]'), '记录：字段存成 [值, 时间, 设备]（和 Mac 版的 sync-state.json 一样）');
  }

  // Mac 版写出来的记录：一字不差
  {
    const item = {
      id: '0A1B2C3D-0000-4000-8000-00000000000A', title: '写引言', done: false, daily: true, category: 'paper', urgent: true,
      due: DueDate.parse('2026-12-11 15:00'), dueKind: 'deadline', createdAt: new Date(1796600000789), doneAt: null, folded: true,
      children: [{ id: '0A1B2C3D-0000-4000-8000-00000000000B', title: '子项', done: true, children: [], folded: false }],
    };
    const flat = SyncMap.flatten({ items: [item], categories: DEFAULT_CATEGORIES });
    check(canonical(flat.records) === canonical(MAC.records) && canonical(flat.order) === canonical(MAC.order),
      '和 Mac 版一样：同一条待办拆出来的记录一字不差（编号、日期到秒、到期时间、子项）');
    const fields = {};
    for (const [k, rec] of Object.entries(MAC.records)) {
      fields[k] = {};
      for (const [f, v] of Object.entries(rec)) fields[k][f] = { v, t: 1, d: 'm' };
    }
    fields['i:0a1b2c3d-0000-4000-8000-00000000000a'].pos = { v: 'i', t: 1, d: 'm' };
    const back = SyncMap.build(fields, { '0A1B2C3D-0000-4000-8000-00000000000A': true }, new Date());
    check(back.items.length === 1 && back.items[0].due.string === '2026-12-11 15:00' && back.items[0].dueKind === 'deadline'
      && back.items[0].createdAt.getTime() === 1796600000000 && back.items[0].children[0].title === '子项' && back.items[0].folded === true,
    '和 Mac 版一样：Mac 的记录拼成这边的待办');
  }

  // ---------------------------------------------------------------- 两台设备合并
  process.stdout.write('同步·合并\n');
  {
    const a = new Device(path.join(root, 'sync-a'), 'a', date(6, 9));
    const b = new Device(path.join(root, 'sync-b'), 'b', date(6, 9));
    a.store.add('X');
    a.store.add('Y #实验');
    a.store.deleteCategory('paper');
    a.replica.importLocal(a.local, new Set());
    const created = a.take();
    b.store.add('B 自己的');
    const group = b.store.addCategory('实验2');
    b.store.renameCategory(group.id, '组会');
    a.store.addCategory('组会');
    const aGroup = a.take();
    b.store.setCategory(b.id('B 自己的'), group.id);
    b.replica.applyAll(created.concat(aGroup));
    b.replica.importLocal(b.local, new Set(DEFAULT_CATEGORIES.map((c) => c.id)));
    b.rebuild();
    a.receive(b.take());
    check(eq(a.titles(), ['X', 'Y', 'B 自己的']) && eq(b.titles(), a.titles()), '加入：服务器上的在前，新设备自己的接在后面');
    check(eq(b.store.categories.map((c) => c.name), ['实验', '组会']) && eq(a.store.categories.map((c) => c.name), ['实验', '组会']),
      '加入：a 删掉的默认类型「文章」没有因为新设备又冒出来；同名的类型并成一个');
    check(b.store.items[b.store.items.length - 1].category === a.store.categories.find((c) => c.name === '组会').id, '加入：新设备的待办改用并过去的那个类型');

    a.now = date(6, 10);
    b.now = date(6, 10);
    a.store.rename(a.id('X'), 'X1');
    b.store.toggle(b.id('X'));
    let fromA = a.take();
    let fromB = b.take();
    a.receive(fromB);
    b.receive(fromA);
    check(eq(a.titles(), b.titles()) && a.titles().includes('✓X1'), '同时改：一边改标题、一边打勾，两个都保留');

    a.now = date(6, 11);
    a.store.rename(a.id('Y'), 'Y-a');
    b.now = new Date(date(6, 11).getTime() + 30000);
    b.store.rename(b.id('Y'), 'Y-b');
    fromA = a.take();
    fromB = b.take();
    b.receive(fromA);
    a.receive(fromB);
    check(eq(a.titles(), b.titles()) && a.titles().includes('Y-b'), '同时改同一个地方：以后改的为准');

    a.store.add('Z');
    b.receive(a.take());
    a.now = date(6, 12);
    b.now = date(6, 12);
    a.store.delete(a.id('Z'));
    b.store.rename(b.id('Z'), 'Z 改过');
    fromA = a.take();
    fromB = b.take();
    a.receive(fromB);
    b.receive(fromA);
    check(!a.titles().some((t) => t.startsWith('Z')) && eq(a.titles(), b.titles()), '一边删、一边改：删掉的不会复活');

    a.store.move(a.id('B 自己的'), a.store.items[0].id);
    b.store.add('W');
    fromA = a.take();
    fromB = b.take();
    a.receive(fromB);
    b.receive(fromA);
    check(eq(a.titles(), b.titles()) && a.titles()[0] === 'B 自己的' && a.titles().includes('W'), `一边挪位置、一边新加：两边排出来一样（${a.titles().join(' ')}）`);

    a.store.add('订试剂');
    const parent = a.id('订试剂');
    const s1 = a.store.addSubItem('抗体', parent);
    const s2 = a.store.addSubItem('引物', parent);
    b.receive(a.take());
    a.store.toggleSub(s1.id);
    b.store.toggleSub(s2.id);
    fromA = a.take();
    fromB = b.take();
    a.receive(fromB);
    b.receive(fromA);
    check(a.titles().includes('✓订试剂(✓抗体,✓引物)') && eq(b.titles(), a.titles()), '子项：两边各勾一个，合起来都勾完了，这一条自动勾上');
    a.store.addSubItem('F1', parent);
    b.receive(a.take());
    const f1 = a.store.subChildren(parent).find((n) => n.title === 'F1').id;
    a.store.indentSub(f1);
    b.receive(a.take());
    check(eq(b.store.subChildren(s2.id).map((n) => n.title), ['F1']), '子项：降一级（挪到别的子项下面）也同步过去');

    const c = new Device(path.join(root, 'sync-c'), 'c', date(6, 12));
    const everything = a.replica.snapshotOps();
    c.replica.applyAll(everything.slice().reverse());
    c.replica.applyAll(everything);
    c.rebuild();
    check(eq(c.titles(), a.titles()), '整份状态倒着、重复合并一遍，结果还是一样（快照可以这样用）');

    a.store.add('打卡');
    a.store.setDaily(a.id('打卡'), true);
    a.store.toggle(a.id('打卡'));
    a.store.add('报销');
    a.store.toggle(a.id('报销'));
    b.receive(a.take());
    b.now = date(7, 7);
    b.store.rolloverIfNeeded();
    b.capture();
    b.store.toggle(b.id('打卡'));
    const morning = b.take();
    a.now = date(7, 9);
    a.receive(morning);
    a.store.rolloverIfNeeded();
    b.receive(a.take());
    a.receive(b.take());
    check(a.titles().includes('✓打卡') && b.titles().includes('✓打卡'), '过零点：别的设备今天早上勾的「每天」待办，不会被晚整理的设备改回没做');
    check(!a.titles().includes('✓报销') && eq(a.titles(), b.titles()), '过零点：昨天做完的一次性待办两边都清掉了');
    const history = fs.readFileSync(a.store.historyURL, 'utf8');
    check(history.includes('- [x] 报销'), '过零点：别的设备先清掉的，本机的 history.md 里也记上了');
  }

  // 每日整理：今天才做完的留着（和 Mac 版一样）
  {
    let now = date(8, 22);
    const store = new TodoStore(path.join(root, 'sync-rollover'), () => now);
    store.add('昨晚做完的');
    store.toggle(store.items[0].id);
    store.add('每天的 @12-08 08:00');
    store.setDaily(store.items[0].id, true);
    now = new Date(2026, 11, 9, 0, 15);
    store.add('今天刚做完的');
    store.toggle(store.items.find((i) => i.title === '今天刚做完的').id);
    store.day = '2026-12-08';
    store.rolloverIfNeeded();
    const titles = store.items.map((i) => (i.done ? '✓' : '') + i.title);
    check(eq(titles, ['每天的', '✓今天刚做完的']) && store.items[0].due.string === '2026-12-09 08:00',
      `每日整理：昨天做完的清掉，今天刚做完的留着；每天的挪到今天（${titles}）`);
  }

  // ---------------------------------------------------------------- 加密、链接、二维码
  process.stdout.write('同步·加密\n');
  {
    const key = SyncCrypto.newKey();
    const ops = Array.from({ length: 300 }, (_, i) => ({ k: `i:${i}`, f: 'title', v: `第 ${i} 条待办`, t: i, d: 'a' }));
    const sealed = SyncCrypto.sealOps(ops, key, 's1');
    check(eq(SyncCrypto.openOps(sealed, key, 's1'), ops), '加密：封起来再打开，内容不变');
    const plain = JSON.stringify({ v: 1, ops: ops.map((o) => [o.k, o.f, o.v, o.t, o.d]) }).length;
    check(sealed.length < plain / 2, `加密：先压缩（${plain} 字节 → ${sealed.length} 个字符）`);
    check(!sealed.includes('待办') && !Buffer.from(sealed, 'base64').toString('utf8').includes('title'), '加密：密文里看不到任何内容');
    const fails = (fn) => { try { fn(); return false; } catch { return true; } };
    check(fails(() => SyncCrypto.openOps(sealed, SyncCrypto.newKey(), 's1')), '加密：换一把钥匙打不开');
    check(fails(() => SyncCrypto.openOps(sealed, key, 's2')), '加密：换一个同步空间打不开');
    const bytes = Buffer.from(sealed, 'base64');
    bytes[20] ^= 1;
    check(fails(() => SyncCrypto.openOps(bytes.toString('base64'), key, 's1')), '加密：改了一个字节就打不开');
    check(SyncCrypto.sealOps(ops, key, 's1') !== sealed, '加密：同样的内容每次密文都不一样');
    const fromMac = SyncCrypto.openOps(MAC.blob, VECTOR_KEY, 'space-vector');
    check(eq(fromMac.map((o) => [o.k, o.f, o.v, o.t, o.d]), MAC.ops), '和 Mac 版一样：打得开 Mac 加密的改动包（压缩、中文、表情、引号都对）');
    check(fails(() => SyncCrypto.openOps(MAC.blob, VECTOR_KEY, 'space-other')), '和 Mac 版一样：绑定的同步空间对不上就打不开');
  }
  {
    const key = SyncCrypto.newKey();
    const link = { server: 'https://todo.example.com', space: 'abc123', code: 'K7Q2M9XR4T', key };
    const url = SyncLink.url(link);
    const back = SyncLink.parse(url);
    check(back && back.server === link.server && back.space === link.space && back.code === link.code && back.key.equals(key) && url.startsWith('floattodo://pair?'),
      '配对链接：写出来再读回来一样');
    check(!!SyncLink.parse('  ' + url + '\n'), '配对链接：前后多了空格、换行也认');
    check(SyncLink.parse('https://x.com') === null && SyncLink.parse('floattodo://pair?u=https://a.com&s=x&c=y&k=short') === null,
      '配对链接：不是配对链接、密钥长度不对的不认');
    const mac = SyncLink.parse(MAC.link);
    check(mac && mac.key.equals(VECTOR_KEY) && mac.space === 'space-vector'
      && SyncLink.url({ server: 'https://todo.example.com', space: 'space-vector', code: 'K7Q2M9XR4T', key: VECTOR_KEY }) === MAC.link,
    '和 Mac 版一样：读得懂 Mac 的配对链接，写出来的一字不差');
    check(SyncServerAddress.normalize('todo.example.com/') === 'https://todo.example.com' && SyncServerAddress.normalize('http://todo.example.com') === null
      && SyncServerAddress.normalize('http://127.0.0.1:8790') === 'http://127.0.0.1:8790' && SyncServerAddress.normalize('https://') === null
      && SyncServerAddress.normalize('https://a.com/?x=1') === null && SyncServerAddress.normalize(' https://todo.example.com:8443/sync ') === 'https://todo.example.com:8443/sync',
    '服务器地址：自动补 https://；外面的地址必须 https，本机测试可以 http');
    const rows = qr.encode(MAC.link);
    const digest = crypto.createHash('sha256').update(rows.join('\n')).digest('hex');
    check(rows.length === 45 && rows.every((r) => r.length === 45) && digest === '40a0a25a98b62544b8746989f9f716239d17e0b806c3068e1a9f05774d4546e3',
      '二维码：配对链接画成 45×45 的二维码（和用 macOS 自带的识别验证过的一样）');
    check(qr.svg(rows).startsWith('<svg') && qr.encode('x'.repeat(3000)) === null, '二维码：画成 SVG；太长的放不下就不画');
  }

  // ---------------------------------------------------------------- 真的服务器
  await endToEnd({ check, eq, root, sleep });
}

/** 等到条件成立（最多 seconds 秒）。 */
async function until(seconds, condition, sleep) {
  const deadline = Date.now() + seconds * 1000;
  while (Date.now() < deadline) {
    if (condition()) return true;
    await sleep(50);
  }
  return condition();
}

function python() {
  const candidates = process.platform === 'win32' ? ['python', 'py'] : ['/usr/bin/python3', 'python3'];
  for (const p of candidates) {
    const r = spawnSync(p, ['-c', 'print(1)'], { encoding: 'utf8' });
    if (r.status === 0) return p;
  }
  return null;
}

async function endToEnd({ check, eq, root, sleep }) {
  const script = path.join(__dirname, '..', '..', 'server', 'floattodo_sync.py');
  const py = fs.existsSync(script) ? python() : null;
  if (!py) {
    process.stdout.write('  skip  同步服务：没找到 server/floattodo_sync.py 或 Python，跳过和真服务器的测试\n');
    return;
  }
  process.stdout.write('同步·真的服务器\n');
  const data = path.join(root, 'sync-server');
  const port = 18000 + Math.floor(Math.random() * 2000);
  spawnSync(py, ['-I', script, 'allow-spaces', '--data', data, '1']);
  let server = null;
  const startServer = () => { server = spawn(py, ['-I', script, 'serve', '--data', data, '--port', String(port)], { stdio: 'ignore' }); };
  const stopServer = () => new Promise((resolve) => {
    if (!server || server.exitCode != null) { resolve(); return; }
    server.once('exit', resolve);
    server.kill();
  });
  startServer();
  const base = `http://127.0.0.1:${port}`;
  const engines = [];
  const engine = (store, name) => {
    const e = new SyncEngine({
      store, secrets: new FileSecretStore(path.join(store.directory, 'sync-secrets.json')), fetch: globalThis.fetch,
      deviceName: name, pollWait: 3, debounce: 100,
    });
    engines.push(e);
    return e;
  };
  const attempt = async (fn) => { try { await fn(); return true; } catch (error) { return error; } };
  try {
    const storeA = new TodoStore(path.join(root, 'e2e-a'));
    const storeB = new TodoStore(path.join(root, 'e2e-b'));
    storeA.add('Windows 上的待办 #实验');
    storeB.add('手机上的待办');
    const a = engine(storeA, 'Windows');
    const b = engine(storeB, 'iPhone');

    let up = false;
    for (let i = 0; i < 60 && !up; i += 1) {
      up = (await attempt(async () => { if (!(await a.checkServer(base)).ok) throw new Error('no'); })) === true;
      if (!up) await sleep(100);
    }
    check(up, '同步服务：本机起来了');
    if (!up) return;
    check((await attempt(() => a.create(base))) === true && a.isConnected, '同步服务：Windows 新建同步');
    const second = await attempt(() => b.create(base));
    check(second !== true && second.code === 'closed', '同步服务：第二台不能再新建，只能配对');
    check((await attempt(() => a.offerPairing())) === true && !!a.pairing, '同步服务：拿到配对链接');
    if (!a.pairing) return;
    check((await attempt(() => b.join(a.pairing.link))) === true && b.isConnected, '同步服务：手机用配对链接加入');
    const titles = (s) => s.items.map((i) => i.title);
    check(await until(10, () => eq(titles(storeB), ['Windows 上的待办', '手机上的待办']), sleep), `同步服务：手机收到 Windows 的待办，自己的也留着（${titles(storeB)}）`);
    check(await until(10, () => eq(titles(storeA), ['Windows 上的待办', '手机上的待办']), sleep), '同步服务：Windows 也收到了手机的待办');
    storeB.toggle(storeB.items[0].id);
    check(await until(10, () => storeA.items.length === 2 && storeA.items[1].done && storeA.items[1].title === 'Windows 上的待办', sleep),
      '同步服务：手机上打勾，Windows 几秒内就看到');
    const onDisk = ['sync.db', 'sync.db-wal'].map((f) => { try { return fs.readFileSync(path.join(data, f)).toString('utf8'); } catch { return ''; } }).join('');
    check(onDisk.includes('iPhone') && !onDisk.includes('手机上的待办') && !onDisk.includes('Windows 上的待办'), '同步服务：服务器的数据库里只有设备名，找不到待办的文字');
    check(fs.existsSync(path.join(storeA.directory, 'sync-secrets.json')) && fs.existsSync(path.join(storeA.directory, 'sync.json')),
      '同步服务：测试时密钥放在数据文件夹里');

    // 像退出再打开应用一样：换一个新的 SyncEngine，从文件里读回设置和同步状态
    a.stop();
    storeB.add('重开以后手机加的');
    const reopened = engine(storeA, 'Windows');
    reopened.start();
    check(reopened.isConnected && !!reopened.replica && Object.keys(reopened.replica.records).length > 0, '重新打开：读回上次的设置和同步状态');
    check(await until(10, () => titles(storeA).includes('重开以后手机加的'), sleep), '重新打开：关着时手机加的也收到了');
    storeA.add('重开以后 Windows 加的');
    check(await until(10, () => titles(storeB).includes('重开以后 Windows 加的'), sleep), '重新打开：Windows 的改动照样传过去');

    // 服务器停了一会儿
    await stopServer();
    storeA.add('服务器停的时候加的');
    check(await until(15, () => reopened.phase.kind === 'offline' && reopened.pendingCount > 0, sleep),
      `断网：连不上时显示「暂时连不上」，改动先存着（${reopened.phase.kind} ${reopened.phase.text}）`);
    check(/[\u4e00-\u9fff]/.test(reopened.phase.text), `断网：原因说成中文（${reopened.phase.text}）`);
    startServer();
    reopened.syncNow();
    check(await until(15, () => titles(storeB).includes('服务器停的时候加的') && reopened.pendingCount === 0, sleep), '断网：服务器回来以后自动补传');

    // 快照：服务器删掉旧的改动包以后，新设备从快照开始
    check((await attempt(() => reopened.uploadSnapshot(reopened.api(), reopened.life.signal))) === true, '快照：传一份加密的全量上去');
    await reopened.offerPairing();
    const storeC = new TodoStore(path.join(root, 'e2e-c'));
    const c = engine(storeC, '第三台');
    check((await attempt(() => c.join(reopened.pairing.link))) === true && await until(10, () => eq(titles(storeC), titles(storeA)), sleep),
      '快照：新加入的设备从快照拿到全部待办');

    await reopened.refreshDevices();
    check(eq(reopened.devices.map((d) => d.name), ['Windows', 'iPhone', '第三台']) && reopened.devices.find((d) => d.current).name === 'Windows', '同步服务：设备列表');
    const phone = reopened.devices.find((d) => d.name === 'iPhone').id;
    await reopened.remove(phone);
    storeB.add('被移除以后加的');
    check(await until(10, () => b.phase.kind === 'revoked', sleep), '同步服务：被移除的设备马上知道');
    check(!titles(storeA).includes('被移除以后加的'), '同步服务：被移除的设备传不上来');

    await c.disconnect();
    check(!c.isConnected && !fs.existsSync(path.join(storeC.directory, 'sync.json')) && !fs.existsSync(path.join(storeC.directory, 'sync-secrets.json'))
      && titles(storeC).length > 0, '断开同步：本机的待办留着，设置和密钥都删掉');
    await reopened.refreshDevices();
    check(!reopened.devices.some((d) => d.name === '第三台'), '断开同步：服务器上也把这台移掉了');
  } finally {
    for (const e of engines) e.stop();
    await stopServer();
  }
}

module.exports = { run, MAC };
