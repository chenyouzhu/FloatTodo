'use strict';
// 同步（和 Mac 版 Sync.swift 一模一样的规则和格式）：每台设备都存一份完整的清单，改动以「字段」为单位记下来，
// 加密后经服务器转给别的设备。
//
// 合并规则（每台设备算出来的结果都一样，不管改动以什么顺序、重复几次到达）：
// - 每条待办、子项、类型是一条「记录」，记录由几个字段组成（标题、做完没有、时间……）。
// - 每个字段记着最后是谁、在什么时候改的；两边都改了同一个字段，以后改的为准。
//   手机上改标题、电脑上打勾，两个改动都保留。
// - 删除也是一个字段（deleted）：删掉就是删掉，别的设备同时改了别的字段也不会让它复活。
// - 顺序用「位置字符串」表示（pos），插到两条中间时取两者之间的一个字符串，不用改别的记录。
//
// 和 Mac 版必须写出一字不差的东西：记录名（小写的 UUID）、日期（到秒的 UTC）、到期时间的文字、改动包的格式和加密方式。
// 差一点，两边就会以为对方改了东西，来回改个不停。

const crypto = require('crypto');
const zlib = require('zlib');
const { DueDate } = require('./due');
const { SubTree, isoDate } = require('./store');

// ---------------------------------------------------------------------------
// 值、时间戳、改动
//
// 字段的值只有三种：null、true/false、文字。一个字段在内存里是 {v, t, d}（值、毫秒时间戳、设备编号），
// 存盘时写成 [v, t, d]；一个改动是 {k, f, v, t, d}，传输时写成 [k, f, v, t, d]。

function isValue(v) { return v === null || typeof v === 'boolean' || typeof v === 'string'; }
const textOf = (v) => (typeof v === 'string' ? v : null);

/** 先比时间，一样时比设备编号，保证每台设备挑出来的「赢家」都一样。 */
function isNewer(a, b) { return a.t !== b.t ? a.t > b.t : a.d > b.d; }

function opFromJSON(raw) {
  if (!Array.isArray(raw) || raw.length !== 5) throw new SyncCryptoError('badData');
  const [k, f, v, t, d] = raw;
  if (typeof k !== 'string' || typeof f !== 'string' || !isValue(v) || !Number.isSafeInteger(t) || typeof d !== 'string') {
    throw new SyncCryptoError('badData');
  }
  return { k, f, v, t, d };
}
const opToJSON = (op) => [op.k, op.f, op.v, op.t, op.d];

/** 字符串比大小（和 Swift 一样按字符编码；记录名、位置、设备编号都是 ASCII）。 */
const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);

// ---------------------------------------------------------------------------
// 位置字符串

/** 顺序用字符串表示：0-9a-z 按字典序比大小。between(a, b) 取 a、b 之间的一个，不用动别的。
 * 字符串不会以 "0" 结尾，所以任何一个前面都还插得进去。（和 rocicorp/fractional-indexing 的做法一样。） */
const FracIndex = {
  digits: '0123456789abcdefghijklmnopqrstuvwxyz',

  /** 能不能当位置用：非空、只有 0-9a-z、不以 0 结尾。 */
  isValid(key) { return typeof key === 'string' && /^[0-9a-z]*[1-9a-z]$/.test(key); },

  /** a < b（null 表示最前 / 最后）。 */
  between(a, b) {
    const toDigits = (s) => [...s].map((c) => FracIndex.digits.indexOf(c));
    const left = FracIndex.isValid(a) ? toDigits(a) : [];
    const right = FracIndex.isValid(b) ? toDigits(b) : null;
    const text = (list) => list.map((n) => FracIndex.digits[n]).join('');
    if (right && !precedes(left, right)) {
      // 给的两个不是从小到大：放到 a 后面（调用方保证不会发生，这里只是不出错）
      return text(midpoint(left, null));
    }
    return text(midpoint(left, right));
  },

  /** 一串位置里最长的、严格从小到大的那些（下标）。这些不用动，其余的重新取位置。values: [{index, key}] */
  longestIncreasing(values) {
    const tails = [];
    const previous = new Array(values.length).fill(-1);
    values.forEach((value, i) => {
      let lo = 0;
      let hi = tails.length;
      while (lo < hi) {
        const mid = Math.floor((lo + hi) / 2);
        if (values[tails[mid]].key < value.key) lo = mid + 1; else hi = mid;
      }
      if (lo > 0) previous[i] = tails[lo - 1];
      if (lo === tails.length) tails.push(i); else tails[lo] = i;
    });
    const result = new Set();
    let i = tails.length ? tails[tails.length - 1] : -1;
    while (i >= 0) {
      result.add(values[i].index);
      i = previous[i];
    }
    return result;
  },
};

/** 数字串 a 是不是严格排在 b 前面（字典序）。 */
function precedes(a, b) {
  for (let i = 0; i < Math.min(a.length, b.length); i += 1) {
    if (a[i] !== b[i]) return a[i] < b[i];
  }
  return a.length < b.length;
}

function midpoint(a, b) {
  if (b) {
    let n = 0;
    while (n < b.length && (n < a.length ? a[n] : 0) === b[n]) n += 1;
    if (n > 0) return b.slice(0, n).concat(midpoint(a.slice(n), b.slice(n)));
  }
  const da = a.length ? a[0] : 0;
  const db = b && b.length ? b[0] : FracIndex.digits.length;
  if (db - da > 1) return [Math.floor((da + db + 1) / 2)];
  if (b && b.length > 1) return [b[0]];
  return [da].concat(midpoint(a.slice(1), null));
}

// ---------------------------------------------------------------------------
// 清单和记录互相转换
//
// 清单拆成记录：
//   待办 "i:<uuid>"：title done daily category urgent due dueKind createdAt doneAt
//   子项 "s:<uuid>"：title done parent（上一级的记录名） item（所属待办的记录名）
//   类型 "c:<id>"：name color
// 每条记录还有 pos（在同一级里的位置）和 deleted。收起/展开只在本机，不同步。

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const SyncMap = {
  rootContainer: 'root',
  categoryContainer: 'cats',

  itemKey(id) { return 'i:' + String(id).toLowerCase(); },
  subKey(id) { return 's:' + String(id).toLowerCase(); },
  categoryKey(id) { return 'c:' + id; },

  /** 记录名里的 UUID（清单里用大写，和 Mac 版写进文件的一样）；不是 UUID 的给 null。 */
  uuid(key) { const id = key.slice(2); return UUID.test(id) ? id.toUpperCase() : null; },
  isUUID(id) { return typeof id === 'string' && UUID.test(id); },

  /** 日期统一写成到秒的 UTC 时间（2026-12-06T08:30:00Z），每台设备写出来一字不差。 */
  dateText(date) { return isoDate(date); },

  date(text) {
    if (typeof text !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})$/.test(text)) return null;
    const d = new Date(text);
    return isNaN(d) ? null : d;
  },

  /** 记录的字段（不含 pos、deleted），和每一级里的先后顺序（容器名 → 记录名）。 */
  flatten(local) {
    const records = {};
    const order = {};
    const seen = new Set();
    const push = (container, k) => { (order[container] || (order[container] = [])).push(k); };

    for (const category of local.categories) {
      const k = SyncMap.categoryKey(category.id);
      if (seen.has(k)) continue;
      seen.add(k);
      records[k] = { name: category.name, color: category.color };
      push(SyncMap.categoryContainer, k);
    }

    const addSubs = (list, parent, item) => {
      for (const node of list) {
        const k = SyncMap.subKey(node.id);
        if (seen.has(k)) continue;
        seen.add(k);
        records[k] = { title: node.title, done: !!node.done, parent, item };
        push(parent, k);
        addSubs(node.children || [], k, item);
      }
    };

    for (const item of local.items) {
      const k = SyncMap.itemKey(item.id);
      if (seen.has(k)) continue;
      seen.add(k);
      records[k] = {
        title: item.title,
        done: !!item.done,
        daily: !!item.daily,
        category: item.category == null ? null : String(item.category),
        urgent: !!item.urgent,
        due: item.due ? item.due.string : null,
        dueKind: item.dueKind === 'deadline' ? 'deadline' : 'plan',
        createdAt: SyncMap.dateText(item.createdAt),
        doneAt: item.doneAt ? SyncMap.dateText(item.doneAt) : null,
      };
      push(SyncMap.rootContainer, k);
      addSubs(item.children || [], k, k);
    }
    return { records, order };
  },

  /** 记录拼回清单。folded 给的是本机现在每一条收没收起（id → true）。
   * 拼的时候顺手整理：有子项的那一级「做完没有」跟着子项走；未完成的排在已完成前面。 */
  build(records, folded = {}, now = new Date()) {
    const alive = (fields) => !(fields.deleted && fields.deleted.v === true);
    const pos = (k) => { const f = records[k] && records[k].pos; return f && typeof f.v === 'string' ? f.v : ''; };
    const sorted = (keys) => keys.slice().sort((x, y) => cmp(pos(x), pos(y)) || cmp(x, y));
    const text = (fields, name) => (fields[name] ? textOf(fields[name].v) : null);
    const flag = (fields, name) => (fields[name] && typeof fields[name].v === 'boolean' ? fields[name].v : false);

    const categories = [];
    const itemKeys = [];
    const children = {};
    const subsOfItem = {};
    const add = (map, key, value) => { (map[key] || (map[key] = [])).push(value); };
    for (const k of Object.keys(records)) {
      const fields = records[k];
      if (!alive(fields)) continue;
      if (k.startsWith('i:')) {
        if (!SyncMap.uuid(k) || text(fields, 'title') == null) continue;
        itemKeys.push(k);
      } else if (k.startsWith('s:')) {
        if (!SyncMap.uuid(k) || text(fields, 'title') == null) continue;
        const parent = text(fields, 'parent');
        if (parent != null) add(children, parent, k);
        const item = text(fields, 'item');
        if (item != null) add(subsOfItem, item, k);
      }
    }
    for (const k of sorted(Object.keys(records).filter((key) => key.startsWith('c:') && alive(records[key])))) {
      const fields = records[k];
      const name = text(fields, 'name');
      if (!name) continue;
      categories.push({ id: k.slice(2), name, color: text(fields, 'color') || 'gray' });
    }

    const items = [];
    for (const k of sorted(itemKeys)) {
      const fields = records[k];
      const used = new Set();
      const node = (sk, depth) => {
        const id = SyncMap.uuid(sk);
        const f = records[sk];
        return { id, title: text(f, 'title') || '', done: flag(f, 'done'), children: subtree(sk, depth + 1), folded: !!folded[id] };
      };
      const subtree = (parent, depth) => {
        if (depth >= 8) return [];
        const result = [];
        for (const sk of sorted(children[parent] || [])) {
          if (text(records[sk], 'item') !== k || used.has(sk) || !SyncMap.uuid(sk)) continue;
          used.add(sk);
          result.push(node(sk, depth));
        }
        return result;
      };
      const list = subtree(k, 0);
      // 上一级被删掉、或者两边同时挪动绕成了圈的子项：挂回这条待办的最外面，不丢。
      for (const sk of sorted(subsOfItem[k] || [])) {
        if (used.has(sk) || !SyncMap.uuid(sk)) continue;
        used.add(sk);
        list.push(node(sk, 0));
      }
      SubTree.settle(list);
      const kindText = text(fields, 'dueKind');
      const kind = kindText === 'deadline' ? 'deadline' : 'plan';
      let done = flag(fields, 'done');
      let doneAt = SyncMap.date(text(fields, 'doneAt'));
      if (list.length) {
        const all = list.every((n) => n.done);
        if (all !== done) {
          done = all;
          doneAt = all ? (doneAt || now) : null;
        }
      }
      const id = SyncMap.uuid(k);
      const dueText = text(fields, 'due');
      items.push({
        id,
        title: text(fields, 'title') || '',
        done,
        daily: flag(fields, 'daily'),
        category: text(fields, 'category'),
        urgent: flag(fields, 'urgent'),
        due: dueText != null ? DueDate.parse(dueText) : null,
        dueKind: kind,
        createdAt: SyncMap.date(text(fields, 'createdAt')) || now,
        doneAt: done ? doneAt : null,
        children: list,
        folded: !!folded[id],
      });
    }
    return { items: items.filter((i) => !i.done).concat(items.filter((i) => i.done)), categories };
  },

  /** 本机每一条（待办和子项）收没收起：id → true。 */
  foldedFlags(items) {
    const result = {};
    const walk = (list) => {
      for (const node of list) {
        if (node.folded) result[node.id] = true;
        walk(node.children || []);
      }
    };
    for (const item of items) {
      if (item.folded) result[item.id] = true;
      walk(item.children || []);
    }
    return result;
  },

  /** 两份清单在同步看来是不是一样（不管收起展开、不管秒以下的时间）。 */
  same(a, b) { return canonical(SyncMap.flatten(a)) === canonical(SyncMap.flatten(b)); },
};

/** 键排好序的 JSON：比较用。 */
function canonical(value) {
  if (Array.isArray(value)) return '[' + value.map(canonical).join(',') + ']';
  if (value && typeof value === 'object') {
    return '{' + Object.keys(value).sort().map((k) => JSON.stringify(k) + ':' + canonical(value[k])).join(',') + '}';
  }
  return JSON.stringify(value);
}

// ---------------------------------------------------------------------------
// 一台设备上的同步状态

/** 合并好的所有记录，加上还没传上去的改动、读到服务器的第几号。存在数据文件夹的 sync-state.json 里。 */
class SyncReplica {
  constructor(device) {
    /** 本机在服务器上的设备编号（写进每个改动里）。 */
    this.device = device;
    /** 发过、见过的最大时间戳（毫秒）：本机新的改动总比这个大。 */
    this.clock = 0;
    /** 读到服务器的第几号改动包。 */
    this.cursor = 0;
    /** 记录名 → { 字段名 → {v, t, d} } */
    this.records = {};
    /** 本机的改动，还没确认传上去。 */
    this.pending = [];
    /** 上次记改动时清单是哪一天：日期变了说明中间有过「每日整理」。 */
    this.day = null;
  }

  isAlive(k) {
    const fields = this.records[k];
    return !!fields && !(fields.deleted && fields.deleted.v === true);
  }

  field(k, f) { return this.records[k] ? this.records[k][f] || null : null; }

  /** 合并一个改动：比现有的新才算数。返回有没有改变。 */
  apply(op) {
    this.clock = Math.max(this.clock, op.t);
    const current = this.field(op.k, op.f);
    if (current && !isNewer(op, current)) return false;
    (this.records[op.k] || (this.records[op.k] = {}))[op.f] = { v: op.v, t: op.t, d: op.d };
    return true;
  }

  applyAll(ops) {
    let changed = false;
    for (const op of ops) if (this.apply(op)) changed = true;
    return changed;
  }

  nextStamp(now) {
    this.clock = Math.max(this.clock + 1, Math.round(now.getTime()));
    return this.clock;
  }

  /** 合并好的样子拼回清单。 */
  build(folded = {}, now = new Date()) { return SyncMap.build(this.records, folded, now); }

  /** 比较本机清单和合并好的样子，把不一样的地方记成本机的改动（时间戳都是 stamp）。
   * 返回记下了几个改动（输给更新的改动的不算）。 */
  capture(local, stamp) {
    const { records: current, order } = SyncMap.flatten(local);
    const ops = [];
    const set = (k, f, v) => ops.push({ k, f, v, t: stamp, d: this.device });

    for (const k of Object.keys(current)) {
      const existing = this.records[k];
      if (existing && !this.isAlive(k)) set(k, 'deleted', false);
      for (const f of Object.keys(current[k])) {
        const v = current[k][f];
        if (!existing || !existing[f] || existing[f].v !== v) set(k, f, v);
      }
    }
    for (const k of Object.keys(this.records)) {
      if (!(k in current) && this.isAlive(k)) set(k, 'deleted', true);
    }
    ops.push(...this.positionOps(order, stamp));

    const kept = ops.filter((op) => this.apply(op));
    this.pending.push(...kept);
    return kept.length;
  }

  /** 每一级里谁挪了位置：最长的一串从小到大排着的不动，其余的取新位置。 */
  positionOps(order, stamp) {
    const ops = [];
    for (const container of Object.keys(order)) {
      const keys = order[container];
      const candidates = [];
      keys.forEach((k, i) => {
        const pos = this.field(k, 'pos');
        if (!this.isAlive(k) || !pos || !FracIndex.isValid(pos.v)) return;
        // 换了上一级的子项，原来的位置没有意义
        if (k.startsWith('s:')) {
          const parent = this.field(k, 'parent');
          if (!parent || parent.v !== container) return;
        }
        candidates.push({ index: i, key: pos.v });
      });
      const kept = FracIndex.longestIncreasing(candidates);
      const positions = keys.map((k, i) => (kept.has(i) ? this.field(k, 'pos').v : null));
      let previous = null;
      keys.forEach((k, i) => {
        if (positions[i] != null) {
          previous = positions[i];
          return;
        }
        let next = null;
        for (let j = i + 1; j < keys.length; j += 1) if (positions[j] != null) { next = positions[j]; break; }
        const pos = FracIndex.between(previous, next);
        positions[i] = pos;
        previous = pos;
        const old = this.field(k, 'pos');
        if (!old || old.v !== pos) ops.push({ k, f: 'pos', v: pos, t: stamp, d: this.device });
      });
    }
    return ops;
  }

  /** 刚连上同步时，把本机原有的清单并进来（先已经读完了服务器上的）：
   * 服务器上已经有的记录以服务器为准；本机独有的待办加在后面。
   * 本机的类型和服务器上的同名，就并到服务器那个；没人用的默认类型不带过去（免得别的设备删掉的又冒出来）。
   * 这些改动的时间戳是 1（比任何真正的改动都旧）。返回并进来几条。 */
  importLocal(local, defaultCategoryIDs = new Set()) {
    const remap = {};
    const categories = [];
    const used = new Set(local.items.map((i) => i.category).filter(Boolean));
    const serverCategories = Object.keys(this.records).sort().filter((k) => k.startsWith('c:') && this.isAlive(k));
    for (const category of local.categories) {
      const k = SyncMap.categoryKey(category.id);
      if (this.records[k]) continue;
      const same = serverCategories.find((key) => {
        const name = this.field(key, 'name');
        return name && typeof name.v === 'string' && name.v.toLowerCase() === category.name.toLowerCase();
      });
      if (same) {
        remap[category.id] = same.slice(2);
        continue;
      }
      if (defaultCategoryIDs.has(category.id) && !used.has(category.id)) continue;
      categories.push(category);
    }
    const items = [];
    for (const item of local.items) {
      if (this.records[SyncMap.itemKey(item.id)]) continue;
      items.push(item.category && remap[item.category] ? { ...item, category: remap[item.category] } : item);
    }
    const { records: fresh, order } = SyncMap.flatten({ items, categories });
    const ops = [];
    for (const k of Object.keys(fresh)) {
      if (this.records[k]) continue;
      for (const f of Object.keys(fresh[k])) ops.push({ k, f, v: fresh[k][f], t: 1, d: this.device });
    }
    // 位置：接在每一级已有的最后面，保持本机原来的先后。
    for (const container of Object.keys(order)) {
      let last = null;
      for (const key of Object.keys(this.records)) {
        if (!this.isAlive(key)) continue;
        let member;
        if (container === SyncMap.rootContainer) member = key.startsWith('i:');
        else if (container === SyncMap.categoryContainer) member = key.startsWith('c:');
        else { const p = this.field(key, 'parent'); member = key.startsWith('s:') && !!p && p.v === container; }
        if (!member) continue;
        const pos = this.field(key, 'pos');
        if (pos && FracIndex.isValid(pos.v) && (last == null || pos.v > last)) last = pos.v;
      }
      for (const k of order[container]) {
        if (this.records[k]) continue;
        const pos = FracIndex.between(last, null);
        ops.push({ k, f: 'pos', v: pos, t: 1, d: this.device });
        last = pos;
      }
    }
    for (const op of ops) if (this.apply(op)) this.pending.push(op);
    return Object.keys(fresh).filter((k) => k.startsWith('i:')).length;
  }

  /** 整份状态写成改动（上传快照用）。 */
  snapshotOps() {
    const ops = [];
    for (const k of Object.keys(this.records).sort()) {
      const fields = this.records[k];
      for (const f of Object.keys(fields).sort()) ops.push({ k, f, v: fields[f].v, t: fields[f].t, d: fields[f].d });
    }
    return ops;
  }

  /** 存盘的样子（和 Mac 版的 sync-state.json 一样：字段写成 [v, t, d]，改动写成 [k, f, v, t, d]）。 */
  toJSON() {
    const records = {};
    for (const k of Object.keys(this.records)) {
      records[k] = {};
      for (const f of Object.keys(this.records[k])) {
        const x = this.records[k][f];
        records[k][f] = [x.v, x.t, x.d];
      }
    }
    const out = { device: this.device, clock: this.clock, cursor: this.cursor, records, pending: this.pending.map(opToJSON) };
    if (this.day != null) out.day = this.day;
    return out;
  }

  static fromJSON(raw) {
    if (!raw || typeof raw.device !== 'string') return null;
    const replica = new SyncReplica(raw.device);
    replica.clock = Number.isSafeInteger(raw.clock) ? raw.clock : 0;
    replica.cursor = Number.isSafeInteger(raw.cursor) ? raw.cursor : 0;
    replica.day = typeof raw.day === 'string' ? raw.day : null;
    try {
      for (const k of Object.keys(raw.records || {})) {
        for (const f of Object.keys(raw.records[k])) {
          const [v, t, d] = raw.records[k][f];
          if (!isValue(v) || !Number.isSafeInteger(t) || typeof d !== 'string') return null;
          (replica.records[k] || (replica.records[k] = {}))[f] = { v, t, d };
        }
      }
      replica.pending = (raw.pending || []).map(opFromJSON);
    } catch {
      return null;
    }
    return replica;
  }
}

// ---------------------------------------------------------------------------
// 加密

class SyncCryptoError extends Error {
  constructor(code) {
    super(code === 'badKey' ? '密钥格式不对' : '改动包解不开（数据坏了，或者密钥不对）');
    this.code = code;
  }
}

/** AES-GCM（256 位）。密文 = base64(12 字节随机数 + 密文 + 16 字节校验)。
 * 加密前：1 个字节的格式（0 原文，1 压缩过的：不带头的 DEFLATE，和 Mac 版 NSData 的 zlib 压缩一样）+ 内容。
 * 附加数据绑定同步空间，换一个空间解不开。 */
const SyncCrypto = {
  /** 解压后最多多大（防止一个坏包把内存吃光）。 */
  maxPlain: 64 * 1024 * 1024,

  newKey() { return crypto.randomBytes(32); },

  aad(space) { return Buffer.from('floattodo-sync-v1:' + space, 'utf8'); },

  seal(plain, key, space) {
    if (!Buffer.isBuffer(key) || key.length !== 32) throw new SyncCryptoError('badKey');
    const body = Buffer.concat([Buffer.from([1]), zlib.deflateRawSync(plain)]);
    const nonce = crypto.randomBytes(12);
    const cipher = crypto.createCipheriv('aes-256-gcm', key, nonce);
    cipher.setAAD(SyncCrypto.aad(space));
    const sealed = Buffer.concat([cipher.update(body), cipher.final()]);
    return Buffer.concat([nonce, sealed, cipher.getAuthTag()]).toString('base64');
  },

  open(text, key, space) {
    if (!Buffer.isBuffer(key) || key.length !== 32) throw new SyncCryptoError('badKey');
    if (typeof text !== 'string' || !/^[A-Za-z0-9+/]*={0,2}$/.test(text)) throw new SyncCryptoError('badData');
    const data = Buffer.from(text, 'base64');
    if (data.length <= 28) throw new SyncCryptoError('badData');
    let body;
    try {
      const decipher = crypto.createDecipheriv('aes-256-gcm', key, data.subarray(0, 12));
      decipher.setAAD(SyncCrypto.aad(space));
      decipher.setAuthTag(data.subarray(data.length - 16));
      body = Buffer.concat([decipher.update(data.subarray(12, data.length - 16)), decipher.final()]);
    } catch {
      throw new SyncCryptoError('badData');
    }
    if (!body.length) throw new SyncCryptoError('badData');
    const rest = body.subarray(1);
    if (body[0] === 0) return rest;
    if (body[0] === 1) {
      try { return zlib.inflateRawSync(rest, { maxOutputLength: SyncCrypto.maxPlain }); } catch { throw new SyncCryptoError('badData'); }
    }
    throw new SyncCryptoError('badData');
  },

  sealOps(ops, key, space) {
    return SyncCrypto.seal(Buffer.from(JSON.stringify({ v: 1, ops: ops.map(opToJSON) }), 'utf8'), key, space);
  },

  openOps(text, key, space) {
    const data = SyncCrypto.open(text, key, space);
    let payload;
    try { payload = JSON.parse(data.toString('utf8')); } catch { throw new SyncCryptoError('badData'); }
    if (!payload || !Array.isArray(payload.ops) || !Number.isSafeInteger(payload.v)) throw new SyncCryptoError('badData');
    return payload.ops.map(opFromJSON);
  },
};

// ---------------------------------------------------------------------------
// 配对链接

const base64url = (buffer) => buffer.toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
function fromBase64url(text) {
  if (typeof text !== 'string' || !/^[A-Za-z0-9_-]*$/.test(text)) return null;
  return Buffer.from(text.replace(/-/g, '+').replace(/_/g, '/'), 'base64');
}

/** 查询参数里的值：和 Mac 版（URLComponents）一样，只转义必须转义的，冒号和斜杠原样留着。 */
const queryValue = (s) => encodeURIComponent(s).replace(/%3A/gi, ':').replace(/%2F/gi, '/');

/** 配对链接：floattodo://pair?u=服务器&s=空间&c=配对码&k=密钥。
 * 新设备扫二维码（或者粘贴这串文字）就能加入：配对码一次有效、10 分钟过期，密钥只在设备之间传。 */
const SyncLink = {
  url({ server, space, code, key }) {
    return `floattodo://pair?u=${queryValue(server)}&s=${queryValue(space)}&c=${queryValue(code)}&k=${base64url(key)}`;
  },

  /** 粘贴进来的文字 → {server, space, code, key}；不对的给 null。 */
  parse(text) {
    const trimmed = String(text == null ? '' : text).trim();
    const match = /^floattodo:\/\/pair\/?\?([^#\s]*)$/.exec(trimmed);
    if (!match) return null;
    const values = {};
    for (const part of match[1].split('&')) {
      const eq = part.indexOf('=');
      if (eq < 0) continue;
      const name = part.slice(0, eq);
      if (name in values) continue;
      try { values[name] = decodeURIComponent(part.slice(eq + 1)); } catch { return null; }
    }
    const server = values.u != null ? SyncServerAddress.normalize(values.u) : null;
    const key = fromBase64url(values.k);
    if (!server || !values.s || !values.c || !key || key.length !== 32) return null;
    return { server, space: values.s, code: values.c, key };
  },

  base64url,
  fromBase64url,
};

const SyncServerAddress = {
  /** 服务器地址：要 https（本机测试的 http://127.0.0.1、localhost 除外），去掉结尾的斜杠。 */
  normalize(raw) {
    let text = String(raw == null ? '' : raw).trim();
    if (!text.includes('://')) text = 'https://' + text;
    while (text.endsWith('/')) text = text.slice(0, -1);
    if (/[\s?#]/.test(text)) return null;
    let url;
    try { url = new URL(text); } catch { return null; }
    const scheme = url.protocol.replace(/:$/, '').toLowerCase();
    const host = url.hostname.toLowerCase().replace(/^\[|\]$/g, '');
    if (!host || url.username || url.password) return null;
    const local = host === '127.0.0.1' || host === 'localhost' || host === '::1';
    if (!(scheme === 'https' || (scheme === 'http' && local))) return null;
    return text;
  },
};

module.exports = {
  FracIndex, SyncMap, SyncReplica, SyncCrypto, SyncCryptoError, SyncLink, SyncServerAddress, isNewer, canonical, opToJSON, opFromJSON,
};
