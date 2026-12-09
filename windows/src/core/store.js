'use strict';
// 待办数据（和 Mac 版 Models.swift 一样）：保存在数据文件夹的 todos.json 里，未完成的排在前面，已完成的排在后面。
// 文件格式和 Mac 版完全相同，两边可以互相拷贝。

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { DueDate, parseParts, parseTimeRange, compose, dayString } = require('./due');

const DEFAULT_CATEGORIES = [
  { id: 'experiment', name: '实验', color: 'green' },
  { id: 'paper', name: '文章', color: 'blue' },
];
/** 类型可以选的颜色。红色留给「紧急」。 */
const PALETTE = ['green', 'blue', 'orange', 'purple', 'pink', 'teal', 'yellow', 'indigo', 'brown', 'gray'];
const PALETTE_NAMES = { green: '绿色', blue: '蓝色', orange: '橙色', purple: '紫色', pink: '粉色', teal: '青色',
  yellow: '黄色', indigo: '靛蓝', brown: '棕色', gray: '灰色' };
const MAX_CATEGORIES = 12;
const MAX_CATEGORY_NAME = 12;

function newId() { return crypto.randomUUID().toUpperCase(); }
function newCategoryId() { return crypto.randomUUID().slice(0, 8).toLowerCase(); }
/** Mac 版读得懂的时间写法（不带毫秒）。 */
function isoDate(date) { return date.toISOString().replace(/\.\d{3}Z$/, 'Z'); }

/** 键按字母排序的 JSON（和 Mac 版写出来的一样整齐，方便对比和手改）。 */
function sortedJSON(value, indent = 2) {
  const sort = (v) => {
    if (Array.isArray(v)) return v.map(sort);
    if (v && typeof v === 'object' && !(v instanceof Date)) {
      const out = {};
      for (const key of Object.keys(v).sort()) if (v[key] !== undefined) out[key] = sort(v[key]);
      return out;
    }
    return v;
  };
  return JSON.stringify(sort(value), null, indent);
}

// ---------------------------------------------------------------------------
// 一条待办

function makeItem(fields) {
  const kind = fields.dueKind === 'deadline' ? 'deadline' : 'plan';
  return {
    id: fields.id || newId(),
    title: fields.title,
    done: !!fields.done,
    daily: !!fields.daily,
    category: fields.category || null,
    urgent: !!fields.urgent,
    due: fields.due ? normalizedDue(fields.due, kind) : null,
    dueKind: kind,
    createdAt: fields.createdAt || new Date(),
    doneAt: fields.doneAt || null,
    children: Array.isArray(fields.children) ? fields.children : [],
    folded: !!fields.folded,
  };
}

/** 截止日期只有一个时刻，不带「到几点」。 */
function normalizedDue(due, kind) { return kind === 'deadline' && due.end != null ? due.withoutEnd() : due; }

/** 文件里的一条 → 内部的一条。缺字段用默认值；时间写错了当没定时间。 */
function decodeItem(raw) {
  if (!raw || typeof raw.title !== 'string') throw new Error('少了 title');
  const due = typeof raw.due === 'string' ? DueDate.parse(raw.due) : null;
  // 1.1 版只有「到期时间」，一直显示：老文件里带时间、没写 dueKind 的，照旧当截止日期。
  const dueKind = raw.dueKind === 'plan' || raw.dueKind === 'deadline' ? raw.dueKind : (due ? 'deadline' : 'plan');
  const created = raw.createdAt ? new Date(raw.createdAt) : new Date();
  const doneAt = raw.doneAt ? new Date(raw.doneAt) : null;
  return {
    id: typeof raw.id === 'string' ? raw.id : newId(),
    title: raw.title,
    done: !!raw.done,
    daily: !!raw.daily,
    category: typeof raw.category === 'string' ? raw.category : null,
    urgent: !!raw.urgent,
    due,
    dueKind,
    createdAt: isNaN(created) ? new Date() : created,
    doneAt: doneAt && !isNaN(doneAt) ? doneAt : null,
    // 子项写坏了的那几条跳过，不让整个文件读不出来。
    children: decodeSubs(raw.children),
    folded: raw.folded === true,
  };
}

function encodeItem(item) {
  const out = {
    createdAt: isoDate(item.createdAt), daily: item.daily, done: item.done, dueKind: item.dueKind,
    id: item.id, title: item.title, urgent: item.urgent,
  };
  if (item.category) out.category = item.category;
  if (item.doneAt) out.doneAt = isoDate(item.doneAt);
  if (item.due) out.due = item.due.string;
  // 没有子项的不写 children、没收起的不写 folded，文件和以前一样干净。
  if (item.children && item.children.length) out.children = encodeSubs(item.children);
  if (item.folded) out.folded = true;
  return out;
}

// ---------------------------------------------------------------------------
// 子项（和 Mac 版 SubTree 一样）：待办下面的小清单，子项下面还可以再有一层。待办本身算第 1 级，最多 3 级。
// 有子项的那一级「做完没有」跟着子项走：子项都勾完了它就勾上；勾它等于把下面的都勾上。
// 位置用「路径」表示：[2, 0] 是第 3 个子项下面的第 1 个。

function makeSub(title, { id = null, done = false, children = [], folded = false } = {}) {
  return { id: id || newId(), title, done: !!done, children, folded: !!folded };
}

function decodeSubs(raw) {
  if (!Array.isArray(raw)) return [];
  const result = [];
  for (const node of raw) {
    if (!node || typeof node.title !== 'string') continue;
    result.push(makeSub(node.title, {
      id: typeof node.id === 'string' ? node.id : null,
      done: node.done === true,
      children: decodeSubs(node.children),
      folded: node.folded === true,
    }));
  }
  return result;
}

function encodeSubs(list) {
  return list.map((node) => {
    const out = { done: node.done, id: node.id, title: node.title };
    if (node.children.length) out.children = encodeSubs(node.children);
    if (node.folded) out.folded = true;
    return out;
  });
}

const SubTree = {
  /** 待办本身算第 1 级，子项第 2 级，子项的子项第 3 级。 */
  maxLevel: 3,

  path(id, list) {
    for (let i = 0; i < list.length; i += 1) {
      if (list[i].id === id) return [i];
      const rest = SubTree.path(id, list[i].children);
      if (rest) return [i, ...rest];
    }
    return null;
  },

  node(path, list) {
    let node = null;
    let current = list;
    for (const k of path) {
      if (!current || k < 0 || k >= current.length) return null;
      node = current[k];
      current = node.children;
    }
    return node;
  },

  /** 某个子项下面的那一串（parent 是空路径时是最上面那一串）。 */
  siblings(list, parent) {
    if (!parent.length) return list;
    const node = SubTree.node(parent, list);
    return node ? node.children : null;
  },

  setAll(list, done) {
    for (const node of list) {
      node.done = !!done;
      SubTree.setAll(node.children, done);
    }
  },

  /** 从下往上整理：有子项的那一级，子项都做完了才算做完。 */
  settle(list) {
    for (const node of list) {
      if (!node.children.length) continue;
      SubTree.settle(node.children);
      node.done = node.children.every((n) => n.done);
    }
  },

  /** 最末一级的子项做完了几条、一共几条（「订实验用品 2/5」）。 */
  leafProgress(list) {
    let done = 0;
    let total = 0;
    for (const node of list || []) {
      if (!node.children.length) {
        total += 1;
        if (node.done) done += 1;
      } else {
        const inner = SubTree.leafProgress(node.children);
        done += inner.done;
        total += inner.total;
      }
    }
    return { done, total };
  },

  /** 这一串最深有几层（空的是 0）。 */
  height(list) {
    return list.reduce((best, node) => Math.max(best, 1 + SubTree.height(node.children)), 0);
  },

  /** 子项的标题：换行换成空格，去掉前后空白。 */
  clean(raw) {
    return String(raw == null ? '' : raw).split(/[\r\n\u0085\u2028\u2029\v\f]+/).join(' ').trim();
  },

  /** 整理好的子项（AI 或命令行给的：{title, done?, children?}）换成清单里的子项。超过三级的不丢，摊平放到第三级里。 */
  make(steps, level = 2) {
    const result = [];
    for (const step of steps || []) {
      const title = SubTree.clean(step && step.title);
      if (!title) continue;
      const children = step.children || [];
      if (level >= SubTree.maxLevel) {
        result.push(makeSub(title, { done: step.done === true }));
        result.push(...SubTree.make(children, level));
      } else {
        result.push(makeSub(title, { done: step.done === true, children: SubTree.make(children, level + 1) }));
      }
    }
    SubTree.settle(result);
    return result;
  },

  /** 清单里的子项 → 整理好的写法（list --json 用）。 */
  steps(list) {
    return list.map((node) => {
      const out = { title: node.title };
      if (node.done) out.done = true;
      if (node.children.length) out.children = SubTree.steps(node.children);
      return out;
    });
  },
};

function dueState(item, now) {
  if (!item.due) return null;
  return item.dueKind === 'deadline' ? item.due.state(now) : item.due.planState(now);
}
function isOverdue(item, now) { return !item.done && dueState(item, now) === 'overdue'; }
/** 安排在以后某一天的（还没到那天，先不在清单里显示）。 */
function isLater(item, now) { return item.dueKind === 'plan' && !!item.due && item.due.dayOffset(now) > 0; }
/** 安排在今天的，或者安排在以前、还没做完的：排在清单最上面的「今天的安排」里。 */
function isAgenda(item, now) { return item.dueKind === 'plan' && !!item.due && item.due.dayOffset(now) <= 0; }
/** 普通待办：不定时间的，或者带截止日期的。 */
function isRegular(item) { return !item.due || item.dueKind === 'deadline'; }

// ---------------------------------------------------------------------------
// 输入时顺手写的标记：开头或结尾的「#类型名」归类，「!!」标为紧急，
// 「@明天」「@周五 14:00-16:00」安排时间，「@周五前」定截止日期。

const MARKS = new Set(['!', '！']);
const HASHES = new Set(['#', '＃']);
const ATS = new Set(['@', '＠']);
const DEADLINE_SUFFIXES = ['截止前', '截止', '之前', '以前', '前'];

function quickEntry(raw, categories, now = new Date()) {
  const original = String(raw).trim();
  let text = original;
  let category = null;
  let urgent = false;
  let dueDay = null;
  let dueMinute = null;
  let dueEnd = null;
  let deadline = false;

  const dueParts = (word) => {
    if (!word || !ATS.has(word[0])) return null;
    const body = word.slice(1);
    const parts = parseParts(body, now);
    if (parts) return { parts, deadline: false };
    for (const suffix of DEADLINE_SUFFIXES) {
      if (body.endsWith(suffix) && body.length > suffix.length) {
        const p = parseParts(body.slice(0, -suffix.length), now);
        if (p) return { parts: p, deadline: true };
      }
    }
    return null;
  };
  const consume = (word) => {
    if (!word) return false;
    if ([...word].every((c) => MARKS.has(c))) { urgent = true; return true; }
    if (HASHES.has(word[0])) {
      const name = word.slice(1).toLowerCase();
      const hit = categories.find((c) => c.name.toLowerCase() === name);
      if (hit) { category = hit.id; return true; }
    }
    const found = dueParts(word);
    if (found) {
      if (found.parts.date) dueDay = found.parts.date;
      if (found.parts.minute != null) { dueMinute = found.parts.minute; dueEnd = found.parts.endMinute; }
      if (found.deadline) deadline = true;
      return true;
    }
    return false;
  };

  let changed = true;
  while (changed && text) {
    changed = false;
    text = text.trim();
    const head = /^\S*/.exec(text)[0];
    if (consume(head)) {
      text = text.slice(head.length);
      // 「@明天 15:00 开会」：日期后面紧跟着的时间也算进来。
      const found = dueParts(head);
      if (found && found.parts.date && found.parts.minute == null) {
        text = text.trim();
        const next = /^\S*/.exec(text)[0];
        const range = next ? parseTimeRange(next) : null;
        if (range) { dueMinute = range.start; dueEnd = range.end; text = text.slice(next.length); }
      }
      changed = true;
      continue;
    }
    const tail = /\S*$/.exec(text)[0];
    if (consume(tail)) {
      text = text.slice(0, text.length - tail.length);
      changed = true;
      continue;
    }
    // 结尾是「@明天 15:00」：时间前面那个词是日期。
    const range = tail ? parseTimeRange(tail) : null;
    if (range) {
      const rest = text.slice(0, text.length - tail.length).replace(/\s+$/, '');
      const previous = /\S*$/.exec(rest)[0];
      const found = dueParts(previous);
      if (found && found.parts.date && found.parts.minute == null) {
        dueDay = found.parts.date;
        dueMinute = range.start;
        dueEnd = range.end;
        if (found.deadline) deadline = true;
        text = rest.slice(0, rest.length - previous.length);
        changed = true;
      }
    }
  }
  text = text.trim();
  // 紧贴在文字前后的「!!」。单个感叹号当作普通标点。
  const leading = /^[!！]*/.exec(text)[0].length;
  if (leading >= 2) { text = text.slice(leading); urgent = true; }
  const trailing = /[!！]*$/.exec(text)[0].length;
  if (trailing >= 2) { text = text.slice(0, text.length - trailing); urgent = true; }
  text = text.trim();
  if (!text) return { title: original, category: null, urgent: false, due: null, deadline: false };
  const due = compose({ date: dueDay, minute: dueMinute, endMinute: dueEnd }, now);
  return { title: text, category, urgent, due, deadline: !!due && deadline };
}

// ---------------------------------------------------------------------------

class TodoStore {
  /** directory：数据文件夹；clock：现在几点（测试时可以换掉）。 */
  constructor(directory, clock = () => new Date()) {
    this.directory = directory;
    this.clock = clock;
    this.items = [];
    this.categories = DEFAULT_CATEGORIES.map((c) => ({ ...c }));
    this.day = '';
    this.listeners = new Set();
    this.load();
    this.rolloverIfNeeded();
  }

  get fileURL() { return path.join(this.directory, 'todos.json'); }
  get historyURL() { return path.join(this.directory, 'history.md'); }

  onChange(fn) { this.listeners.add(fn); return () => this.listeners.delete(fn); }

  // 读写

  /** 只读：看一眼文件夹里的清单和类型，不整理、不保存（命令行用）。 */
  static peek(directory) {
    try {
      const file = JSON.parse(fs.readFileSync(path.join(directory, 'todos.json'), 'utf8'));
      const items = [];
      for (const raw of file.items || []) { try { items.push(decodeItem(raw)); } catch { /* 跳过坏的一条 */ } }
      return { items, categories: Array.isArray(file.categories) ? file.categories : DEFAULT_CATEGORIES.map((c) => ({ ...c })) };
    } catch {
      return { items: [], categories: DEFAULT_CATEGORIES.map((c) => ({ ...c })) };
    }
  }

  load() {
    if (!fs.existsSync(this.fileURL)) return;
    try {
      const file = JSON.parse(fs.readFileSync(this.fileURL, 'utf8'));
      if (!file || !Array.isArray(file.items)) throw new Error('没有 items');
      const items = file.items.map(decodeItem);
      this.day = typeof file.day === 'string' ? file.day : '';
      this.items = items.filter((i) => !i.done).concat(items.filter((i) => i.done));
      if (Array.isArray(file.categories)) {
        const seen = new Set();
        this.categories = file.categories
          .filter((c) => c && typeof c.name === 'string')
          .map((c) => ({ id: typeof c.id === 'string' ? c.id : newCategoryId(), name: c.name, color: typeof c.color === 'string' ? c.color : 'gray' }))
          .filter((c) => !seen.has(c.id) && seen.add(c.id));
      }
    } catch (error) {
      // 文件坏了也不覆盖它：改个名字留着，再从空清单开始。
      const backup = path.join(this.directory, `todos.corrupt-${Math.floor(this.clock().getTime() / 1000)}.json`);
      try { fs.renameSync(this.fileURL, backup); } catch { /* 留着原文件 */ }
      console.error(`FloatTodo: 读取 todos.json 失败（${error.message}），原文件已改名为 ${path.basename(backup)}`);
    }
  }

  save() {
    try {
      fs.mkdirSync(this.directory, { recursive: true });
      const data = sortedJSON({ version: 1, day: this.day, categories: this.categories, items: this.items.map(encodeItem) });
      const temporary = this.fileURL + '.tmp';
      fs.writeFileSync(temporary, data, 'utf8');
      try {
        fs.renameSync(temporary, this.fileURL);
      } catch {
        // Windows 上文件偶尔被杀毒软件占着，改名失败：直接写。
        fs.writeFileSync(this.fileURL, data, 'utf8');
        try { fs.unlinkSync(temporary); } catch { /* 无所谓 */ }
      }
    } catch (error) {
      console.error('FloatTodo: 保存失败：', error);
    }
    for (const fn of this.listeners) fn();
  }

  appendHistory(day, finished) {
    if (!finished.length) return;
    try {
      fs.mkdirSync(this.directory, { recursive: true });
      let text = fs.existsSync(this.historyURL) ? fs.readFileSync(this.historyURL, 'utf8') : '# 已完成记录\n';
      const header = `## ${day}`;
      const lastHeader = text.split('\n').filter((l) => l.startsWith('## ')).pop();
      if (lastHeader !== header) {
        if (!text.endsWith('\n')) text += '\n';
        text += `\n${header}\n`;
      } else if (!text.endsWith('\n')) {
        text += '\n';
      }
      for (const item of finished) {
        let line = item.title.replace(/\n/g, ' ');
        const cat = this.category(item.category);
        const tag = cat ? `[${cat.name}] ` : '';
        if (!tag && line.startsWith('[')) line = '\\' + line;
        text += `- [x] ${tag}${line}${item.daily ? '（每天）' : ''}\n`;
        // 子项缩进写在下面。
        const write = (list, depth) => {
          for (const node of list) {
            text += '  '.repeat(depth) + `- [${node.done ? 'x' : ' '}] ` + node.title.replace(/\n/g, ' ') + '\n';
            write(node.children, depth + 1);
          }
        };
        write(item.children || [], 1);
      }
      fs.writeFileSync(this.historyURL, text, 'utf8');
    } catch (error) {
      console.error('FloatTodo: 写入历史记录失败：', error);
    }
  }

  // 查

  category(id) { return id ? this.categories.find((c) => c.id === id) || null : null; }
  categoryID(item) { const c = this.category(item.category); return c ? c.id : null; }
  find(id) { return this.items.find((i) => i.id === id) || null; }
  index(id) { return this.items.findIndex((i) => i.id === id); }
  get firstDoneIndex() { const i = this.items.findIndex((x) => x.done); return i < 0 ? this.items.length : i; }
  get doneCount() { return this.items.filter((i) => i.done).length; }

  /** filter：'all' | 'urgent' | 'schedule' | 'cat:<类型 id>' */
  matches(item, filter = 'all') {
    if (filter === 'urgent') return item.urgent;
    if (filter === 'schedule') return !!item.due;
    if (filter.startsWith('cat:')) return this.categoryID(item) === filter.slice(4);
    return true;
  }

  isShown(item, filter = 'all') {
    return this.matches(item, filter) && (filter === 'schedule' || item.done || !isLater(item, this.clock()));
  }

  /** 按时间先后排（同一时刻的保持原来的顺序）。 */
  byTime(list) {
    const key = (item) => item.due ? [item.due.startOfDay().getTime(), item.due.minute == null ? 24 * 60 : item.due.minute] : [Infinity, 0];
    return list.map((item, offset) => ({ item, offset, key: key(item) }))
      .sort((a, b) => (a.key[0] - b.key[0]) || (a.key[1] - b.key[1]) || (a.offset - b.offset))
      .map((x) => x.item);
  }

  /** 清单最上面「今天的安排」。 */
  agenda(filter = 'all') {
    if (filter === 'schedule') return [];
    const now = this.clock();
    return this.byTime(this.items.filter((i) => !i.done && isAgenda(i, now) && this.matches(i, filter)));
  }

  /** 未完成的普通待办：紧急的在前，其余保持手动排的顺序。「日程」时列出所有定了时间的，按时间排。 */
  pending(filter = 'all') {
    if (filter === 'schedule') return this.byTime(this.items.filter((i) => !i.done && this.matches(i, filter)));
    const open = this.items.filter((i) => !i.done && isRegular(i) && this.matches(i, filter));
    return open.filter((i) => i.urgent).concat(open.filter((i) => !i.urgent));
  }

  finished(filter = 'all') { return this.items.filter((i) => i.done && this.matches(i, filter)); }

  /** 按类型分组：顺序同类型列表，未分类的在最后。 */
  groups(list) {
    const result = [];
    for (const category of this.categories) {
      const members = list.filter((i) => this.categoryID(i) === category.id);
      if (members.length) result.push({ id: category.id, category, items: members });
    }
    const rest = list.filter((i) => this.categoryID(i) == null);
    if (rest.length) result.push({ id: '', category: null, items: rest });
    return result;
  }

  /** 「日程」：所有定了时间、还没做完的，按日子分开。已经过期的放在最前面一组。 */
  scheduleDays(list = null) {
    const now = this.clock();
    const items = list || this.pending('schedule');
    const result = [];
    const late = items.filter((i) => isOverdue(i, now));
    if (late.length) result.push({ id: 'overdue', title: '已过期', overdue: true, items: late });
    for (const item of items) {
      if (isOverdue(item, now) || !item.due) continue;
      const key = item.due.dateString;
      let day = result.find((d) => d.id === key);
      if (!day) {
        day = { id: key, title: TodoStore.scheduleTitle(item.due, now), overdue: false, items: [] };
        result.push(day);
      }
      day.items.push(item);
    }
    return result;
  }

  static scheduleTitle(due, now) {
    const date = `${due.month}月${due.day}日 ${due.weekdayName()}`;
    switch (due.dayOffset(now)) {
      case 0: return '今天 · ' + date;
      case 1: return '明天 · ' + date;
      case 2: return '后天 · ' + date;
      default: return due.year === now.getFullYear() ? date : `${due.year}年` + date;
    }
  }

  get scheduleCount() { return this.items.filter((i) => !i.done && i.due).length; }
  get laterCount() { const now = this.clock(); return this.items.filter((i) => !i.done && isLater(i, now)).length; }
  get shownItems() { const now = this.clock(); return this.items.filter((i) => i.done || !isLater(i, now)); }
  pendingCount(categoryId) { return this.items.filter((i) => !i.done && this.categoryID(i) === categoryId).length; }
  get urgentCount() { return this.items.filter((i) => !i.done && i.urgent).length; }

  overdue(now) { return this.byTime(this.items.filter((i) => isOverdue(i, now))); }

  /** 写了几点的待办里，在 (after, upTo] 这段时间内到点的。 */
  becameDue(after, upTo) {
    return this.items.filter((i) => {
      if (i.done || !i.due || !i.due.hasTime) return false;
      const t = i.due.moment().getTime();
      return t > after.getTime() && t <= upTo.getTime();
    });
  }

  nextDueMoment(now) {
    let best = null;
    for (const i of this.items) {
      if (i.done || !i.due || !i.due.hasTime) continue;
      const t = i.due.moment();
      if (t > now && (!best || t < best)) best = t;
    }
    return best;
  }

  // 改

  /** 添加一条。标题开头或结尾的「#类型名」「!!」「@明天」「@周五前」会被当作标记。 */
  add(rawTitle, { category = null, urgent = false, due = null, dueKind = 'plan' } = {}) {
    const parsed = quickEntry(rawTitle, this.categories, this.clock());
    if (!parsed.title) return null;
    const cat = this.category(parsed.category || category);
    const item = makeItem({
      title: parsed.title,
      category: cat ? cat.id : null,
      urgent: parsed.urgent || urgent,
      due: parsed.due || due,
      dueKind: parsed.due ? (parsed.deadline ? 'deadline' : 'plan') : dueKind,
      createdAt: this.clock(),
    });
    this.items.splice(this.firstDoneIndex, 0, item);
    this.save();
    return item;
  }

  /** 一次加好几条整理好的待办（AI 安排的、命令行交过来的）。 */
  addPlanned(list, resolve) {
    const now = this.clock();
    const added = [];
    for (const task of list) {
      let fields = resolve(task, now, this.categories);
      if (!fields) continue;
      const title = String(fields.title || '').trim();
      if (!title) continue;
      added.push(makeItem({ ...fields, title, createdAt: now }));
    }
    if (!added.length) return [];
    this.items.splice(this.firstDoneIndex, 0, ...added);
    this.save();
    return added;
  }

  toggle(id) {
    const i = this.index(id);
    if (i < 0) return;
    const [item] = this.items.splice(i, 1);
    item.done = !item.done;
    item.doneAt = item.done ? this.clock() : null;
    // 勾上一条等于把它的子项都勾上；取消勾选时子项也都恢复成没做完。
    SubTree.setAll(item.children, item.done);
    // 刚完成的放到「已完成」最上面；取消完成的放回「未完成」最后。
    this.items.splice(this.firstDoneIndex, 0, item);
    this.save();
  }

  // 子项

  /** 子项在哪一条待办下面、路径是什么：{i, path}。找不到是 null。 */
  locate(id) {
    for (let i = 0; i < this.items.length; i += 1) {
      const path = SubTree.path(id, this.items[i].children);
      if (path) return { i, path };
    }
    return null;
  }

  /** 这一条（待办或子项）在第几级：待办是 1，子项是 2，子项的子项是 3。找不到是 null。 */
  level(id) {
    if (this.index(id) >= 0) return 1;
    const at = this.locate(id);
    return at ? at.path.length + 1 : null;
  }

  /** 这一条下面还能不能加子项（第三级的不能再加）。 */
  canAddChild(id) {
    const level = this.level(id);
    return level != null && level < SubTree.maxLevel;
  }

  subItem(id) {
    const at = this.locate(id);
    return at ? SubTree.node(at.path, this.items[at.i].children) : null;
  }

  /** 一条待办或子项下面的子项。 */
  subChildren(id) {
    const i = this.index(id);
    if (i >= 0) return this.items[i].children;
    const node = this.subItem(id);
    return node ? node.children : [];
  }

  /** 子项的上一级（待办或子项）。 */
  parentID(id) {
    const at = this.locate(id);
    if (!at) return null;
    if (at.path.length === 1) return this.items[at.i].id;
    const parent = SubTree.node(at.path.slice(0, -1), this.items[at.i].children);
    return parent ? parent.id : null;
  }

  /** 改第 i 条的子项，然后重新算「做完没有」：子项都做完了这一条就自动勾上，有没做完的就恢复成没做完。 */
  updateTree(i, body) {
    const item = this.items[i];
    body(item);
    SubTree.settle(item.children);
    const done = item.children.length ? item.children.every((n) => n.done) : item.done;
    if (done !== item.done) {
      item.done = done;
      item.doneAt = done ? this.clock() : null;
      this.items.splice(i, 1);
      this.items.splice(this.firstDoneIndex, 0, item);
    }
    this.save();
  }

  /** 在一条待办或子项下面加一个子项，放在最后（或者 afterId 那一条的后面）。 */
  addSubItem(rawTitle, parentId, afterId = null) {
    const title = SubTree.clean(rawTitle);
    if (!title || !this.canAddChild(parentId)) return null;
    const node = makeSub(title);
    const insert = (owner) => {
      owner.folded = false;
      const k = afterId ? owner.children.findIndex((n) => n.id === afterId) : -1;
      owner.children.splice(k >= 0 ? k + 1 : owner.children.length, 0, node);
    };
    const i = this.index(parentId);
    if (i >= 0) {
      this.updateTree(i, insert);
    } else {
      const at = this.locate(parentId);
      this.updateTree(at.i, (item) => insert(SubTree.node(at.path, item.children)));
    }
    return node;
  }

  /** 勾上或取消一个子项。下面的子项跟着一起变；上面几级跟着重新算（都做完了就自动勾上）。 */
  toggleSub(id) {
    const at = this.locate(id);
    if (!at) return;
    this.updateTree(at.i, (item) => {
      const node = SubTree.node(at.path, item.children);
      node.done = !node.done;
      SubTree.setAll(node.children, node.done);
    });
  }

  /** 改子项的标题；改成空白等于删除。 */
  renameSub(id, rawTitle) {
    const title = SubTree.clean(rawTitle);
    if (!title) { this.deleteSub(id); return; }
    const at = this.locate(id);
    if (!at) return;
    const node = SubTree.node(at.path, this.items[at.i].children);
    if (node.title === title) return;
    this.updateTree(at.i, () => { node.title = title; });
  }

  deleteSub(id) {
    const at = this.locate(id);
    if (!at) return;
    this.updateTree(at.i, (item) => {
      SubTree.siblings(item.children, at.path.slice(0, -1)).splice(at.path[at.path.length - 1], 1);
    });
  }

  /** 在同一级里上移（-1）或下移（+1）。 */
  moveSub(id, offset) {
    const at = this.locate(id);
    if (!at) return;
    const j = at.path[at.path.length - 1];
    const list = SubTree.siblings(this.items[at.i].children, at.path.slice(0, -1));
    if (!list || j + offset < 0 || j + offset >= list.length) return;
    this.updateTree(at.i, () => { [list[j], list[j + offset]] = [list[j + offset], list[j]]; });
  }

  /** 降一级：变成上面那一条（同一级的）的子项，放在它的子项最后。放不下（会超过三级）就不动。 */
  indentSub(id) {
    const at = this.locate(id);
    if (!at) return false;
    const j = at.path[at.path.length - 1];
    const node = SubTree.node(at.path, this.items[at.i].children);
    if (j <= 0 || !node || at.path.length + 2 + SubTree.height(node.children) > SubTree.maxLevel) return false;
    this.updateTree(at.i, (item) => {
      const list = SubTree.siblings(item.children, at.path.slice(0, -1));
      const [moved] = list.splice(j, 1);
      list[j - 1].folded = false;
      list[j - 1].children.push(moved);
    });
    return true;
  }

  /** 升一级：从上一级的子项里拿出来，放在上一级的后面（已经是第二级的不动）。 */
  outdentSub(id) {
    const at = this.locate(id);
    if (!at || at.path.length < 2) return false;
    this.updateTree(at.i, (item) => {
      const [moved] = SubTree.siblings(item.children, at.path.slice(0, -1)).splice(at.path[at.path.length - 1], 1);
      SubTree.siblings(item.children, at.path.slice(0, -2)).splice(at.path[at.path.length - 2] + 1, 0, moved);
    });
    return true;
  }

  /** 收起或展开一条待办（或子项）下面的子项。 */
  setFolded(id, folded) {
    const owner = this.find(id) || this.subItem(id);
    if (!owner || owner.folded === !!folded) return;
    owner.folded = !!folded;
    this.save();
  }

  /** 改标题；改成空白等于删除。标题里写了标记的话顺便改类型、标紧急、定时间。 */
  rename(id, rawTitle) {
    const i = this.index(id);
    if (i < 0) return;
    const parsed = quickEntry(rawTitle, this.categories, this.clock());
    if (!parsed.title) {
      this.items.splice(i, 1);
    } else {
      const item = this.items[i];
      item.title = parsed.title;
      if (parsed.category) item.category = parsed.category;
      if (parsed.urgent) item.urgent = true;
      if (parsed.due) {
        item.dueKind = parsed.deadline ? 'deadline' : 'plan';
        item.due = normalizedDue(parsed.due, item.dueKind);
      }
    }
    this.save();
  }

  update(id, fn) {
    const item = this.find(id);
    if (!item) return;
    fn(item);
    this.save();
  }

  setDaily(id, daily) { this.update(id, (i) => { i.daily = !!daily; }); }
  setUrgent(id, urgent) { this.update(id, (i) => { i.urgent = !!urgent; }); }
  setCategory(id, categoryId) { this.update(id, (i) => { const c = this.category(categoryId); i.category = c ? c.id : null; }); }
  setDue(id, due) { this.update(id, (i) => { i.due = due ? normalizedDue(due, i.dueKind) : null; }); }
  /** 改成「安排」或「截止」。改成截止时去掉「到几点」。 */
  setDueKind(id, kind) {
    this.update(id, (i) => {
      i.dueKind = kind === 'deadline' ? 'deadline' : 'plan';
      if (i.due) i.due = normalizedDue(i.due, i.dueKind);
    });
  }

  delete(id) {
    const i = this.index(id);
    if (i < 0) return;
    this.items.splice(i, 1);
    this.save();
  }

  /** 界面上和第 i 条排在同一段里的那些（只在这些之间调整顺序）。 */
  peers(i, grouped) {
    const item = this.items[i];
    if (!item.done && !isRegular(item)) return [i];
    const result = [];
    this.items.forEach((other, j) => {
      if (other.done !== item.done) return;
      if (item.done) { result.push(j); return; }
      if (!isRegular(other) || other.urgent !== item.urgent) return;
      if (!grouped || this.categoryID(other) === this.categoryID(item)) result.push(j);
    });
    return result;
  }

  /** 把一条拖到另一条的位置上。 */
  move(id, targetId, grouped = false) {
    const from = this.index(id);
    const to = this.index(targetId);
    if (from < 0 || to < 0 || from === to || !this.peers(from, grouped).includes(to)) return;
    const [item] = this.items.splice(from, 1);
    this.items.splice(to, 0, item);
    this.save();
  }

  /** 清掉已完成的一次性待办（写进历史记录）；每天重复的会保留。 */
  clearCompleted() {
    const cleared = this.items.filter((i) => i.done && !i.daily);
    if (!cleared.length) return;
    this.appendHistory(this.day, cleared);
    this.items = this.items.filter((i) => !(i.done && !i.daily));
    this.save();
  }

  // 类型

  static cleanCategoryName(raw) {
    let name = String(raw).replace(/\s+/g, '');
    while (name.startsWith('#') || name.startsWith('＃')) name = name.slice(1);
    name = [...name].slice(0, MAX_CATEGORY_NAME).join('');
    return name || null;
  }

  nameTaken(name, exceptId) {
    return this.categories.some((c) => c.id !== exceptId && c.name.toLowerCase() === name.toLowerCase());
  }

  addCategory(rawName = null, color = null) {
    if (this.categories.length >= MAX_CATEGORIES) return null;
    let name;
    if (rawName != null) {
      name = TodoStore.cleanCategoryName(rawName);
      if (!name || this.nameTaken(name, null)) return null;
    } else {
      let n = 1;
      name = '新类型';
      while (this.nameTaken(name, null)) { n += 1; name = `新类型${n}`; }
    }
    const used = new Set(this.categories.map((c) => c.color));
    const pick = (color && PALETTE.includes(color) && color) || PALETTE.find((c) => !used.has(c)) || PALETTE[this.categories.length % PALETTE.length];
    const category = { id: newCategoryId(), name, color: pick };
    this.categories.push(category);
    this.save();
    return category;
  }

  renameCategory(id, rawName) {
    const c = this.category(id);
    const name = TodoStore.cleanCategoryName(rawName);
    if (!c || !name || this.nameTaken(name, id)) return false;
    if (c.name !== name) { c.name = name; this.save(); }
    return true;
  }

  setCategoryColor(id, color) {
    const c = this.category(id);
    if (!c || !PALETTE.includes(color) || c.color === color) return;
    c.color = color;
    this.save();
  }

  deleteCategory(id) {
    const i = this.categories.findIndex((c) => c.id === id);
    if (i < 0) return;
    this.categories.splice(i, 1);
    for (const item of this.items) if (item.category === id) item.category = null;
    this.save();
  }

  moveCategory(id, offset) {
    const i = this.categories.findIndex((c) => c.id === id);
    const j = i + offset;
    if (i < 0 || j < 0 || j >= this.categories.length) return;
    [this.categories[i], this.categories[j]] = [this.categories[j], this.categories[i]];
    this.save();
  }

  // 每日整理

  /** 日期变了就整理一次（和 Mac 版一样）：今天以前做完的记入历史；其中每天重复的恢复为未完成，一次性的移除；
   * 没做完的、今天才做完的留着（同步时别的设备今天已经勾掉的，不会被晚开机的这台改回去）。 */
  rolloverIfNeeded() {
    const now = this.clock();
    const today = dayString(now);
    if (today === this.day) return false;
    if (this.day) {
      const startOfToday = new Date(now.getFullYear(), now.getMonth(), now.getDate());
      const doneBefore = (item) => item.done && (item.doneAt ? item.doneAt.getTime() : -Infinity) < startOfToday.getTime();
      this.appendHistory(this.day, this.items.filter(doneBefore));
      const kept = [];
      for (const item of this.items) {
        if (!doneBefore(item)) {
          // 每天重复的待办如果定了到期时间，跟着挪到今天（几点不变）。
          if (item.daily && item.due) item.due = item.due.movedToDayOf(now);
          kept.push(item);
        } else if (item.daily) {
          item.done = false;
          item.doneAt = null;
          SubTree.setAll(item.children, false);
          if (item.due) item.due = item.due.movedToDayOf(now);
          kept.push(item);
        }
      }
      this.items = kept;
    }
    this.day = today;
    this.save();
    return true;
  }

  // 同步

  /** 同步合并好以后整份换掉（顺序、内容都以 local 为准）。
   * 别的设备清掉了本机还看得到的已完成待办，先记进本机的 history.md（按做完的那天），历史不漏。 */
  replaceAll(local) {
    const keep = new Set(local.items.map((i) => i.id));
    const cleared = this.items.filter((i) => i.done && !keep.has(i.id));
    if (cleared.length) {
      const byDay = new Map();
      for (const item of cleared) {
        const day = dayString(item.doneAt || this.clock());
        if (!byDay.has(day)) byDay.set(day, []);
        byDay.get(day).push(item);
      }
      for (const day of [...byDay.keys()].sort()) this.appendHistory(day, byDay.get(day));
    }
    this.items = local.items.filter((i) => !i.done).concat(local.items.filter((i) => i.done));
    const seen = new Set();
    this.categories = local.categories.filter((c) => !seen.has(c.id) && seen.add(c.id)).map((c) => ({ id: c.id, name: c.name, color: c.color }));
    this.save();
  }
}

module.exports = {
  TodoStore, quickEntry, makeItem, decodeItem, encodeItem, normalizedDue, sortedJSON, isoDate, SubTree, makeSub,
  dueState, isOverdue, isLater, isAgenda, isRegular,
  DEFAULT_CATEGORIES, PALETTE, PALETTE_NAMES, MAX_CATEGORIES,
};
