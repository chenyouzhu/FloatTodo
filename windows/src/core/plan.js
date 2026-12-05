'use strict';
// 一条整理好的待办（和 Mac 版 Plan.swift 一样）：AI 安排出来的，或者别的程序（比如 Claude Code）交过来的。
//   {"title": "组会", "category": "组会", "urgent": false, "kind": "plan",
//    "date": "2026-12-04", "start": "14:00", "end": "16:00", "daily": false}
// Windows 版另外认一种写法：{"text": "跑 Western #实验 @明天 9-12点"}，按浮窗输入栏的规则读。
// children 是子项：一句话（"抗体"），或者 {"title": "抗体", "children": [...], "done": true}；也认 subtasks。
//   {"title": "订实验用品", "children": [{"title": "抗体", "children": ["β-actin", "HRP 二抗"]}, "枪头"]}

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { DueDate, parseParts, parseTime, minuteOfClock, compose } = require('./due');
const { quickEntry, SubTree } = require('./store');

function cleanText(value) {
  if (typeof value !== 'string') return null;
  const t = value.trim();
  return t ? t : null;
}

/** 读子项：一句话或者 {title, children, done}。看不懂的那几个跳过。返回 null 表示没有。 */
function normalizeSteps(value) {
  if (!Array.isArray(value)) return null;
  const result = [];
  for (const raw of value) {
    if (typeof raw === 'string') { result.push({ title: raw }); continue; }
    if (!raw || typeof raw !== 'object' || typeof raw.title !== 'string') continue;
    const step = { title: raw.title };
    if (raw.done === true) step.done = true;
    const children = normalizeSteps(raw.children != null ? raw.children : raw.subtasks);
    if (children) step.children = children;
    result.push(step);
  }
  return result.length ? result : null;
}

/** 一共几个子项（算上下面的）。 */
function countSteps(list) {
  return (list || []).reduce((sum, step) => sum + 1 + countSteps(step.children), 0);
}

/** 子项摊成一行一行：[{title, depth}]（预览、命令行里列出来用）。 */
function stepLines(list, depth = 0) {
  return (list || []).flatMap((step) => [{ title: step.title, depth, done: step.done === true }].concat(stepLines(step.children, depth + 1)));
}

/** 读一条（容忍多余的空白、null、大小写）。没有 title（也没有 text）就报错。 */
function normalizeTask(raw) {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) throw new Error('每一条都要是一个对象');
  const title = typeof raw.title === 'string' ? raw.title : null;
  const text = cleanText(raw.text);
  if (title == null && !text) throw new Error('少了「title」');
  const kind = cleanText(raw.kind);
  return {
    title: title == null ? '' : title,
    text: title == null ? text : null,
    category: cleanText(raw.category),
    urgent: typeof raw.urgent === 'boolean' ? raw.urgent : null,
    kind: kind ? kind.toLowerCase() : null,
    date: cleanText(raw.date),
    start: cleanText(raw.start),
    end: cleanText(raw.end),
    daily: typeof raw.daily === 'boolean' ? raw.daily : null,
    children: normalizeSteps(raw.children != null ? raw.children : raw.subtasks),
  };
}

/** 换算成清单里的时间：{due, kind}。看不懂的日期、时间就当没写。 */
function resolveTime(task, now) {
  const kind = task.kind === 'deadline' ? 'deadline' : 'plan';
  if (task.kind === 'todo') return { due: null, kind: 'plan' };
  let day = null;
  if (task.date) {
    const exact = DueDate.parse(task.date);
    if (exact) day = new DueDate(exact.year, exact.month, exact.day);
    else {
      const parts = parseParts(task.date, now);
      day = parts && parts.date ? parts.date : null;
    }
  }
  const minute = (raw) => {
    if (!raw) return null;
    const exact = minuteOfClock(raw);
    return exact != null ? exact : parseTime(raw);
  };
  const start = minute(task.start);
  const end = start == null ? null : minute(task.end);
  if (!day && start == null) return { due: null, kind: 'plan' };
  const due = compose({ date: day, minute: start, endMinute: end }, now);
  // 截止的只有一个时刻，不带「到几点」。
  return { due: due && kind === 'deadline' ? due.withoutEnd() : due, kind };
}

/** 给人看的一行：「周四 14:00–16:00」「截止 周五」「不定时间」。 */
function timeLabel(task, now) {
  const { due, kind } = resolveTime(task, now);
  if (!due) return '不定时间';
  return (kind === 'deadline' ? '截止 ' : '') + due.label(now);
}

/** 加进清单时用：整理好的一条 → 清单里一条的字段（类型按名字对上；text 写法按输入栏的规则读）。 */
function toItemFields(task, now, categories) {
  if (task.text && !task.title) {
    const parsed = quickEntry(task.text, categories, now);
    return {
      title: parsed.title, category: parsed.category, urgent: parsed.urgent || task.urgent === true,
      due: parsed.due, dueKind: parsed.deadline ? 'deadline' : 'plan', daily: task.daily === true,
      children: SubTree.make(task.children || []),
    };
  }
  const { due, kind } = resolveTime(task, now);
  const name = task.category ? task.category.toLowerCase() : null;
  const hit = name ? categories.find((c) => c.name.toLowerCase() === name) : null;
  return {
    title: task.title, category: hit ? hit.id : null, urgent: task.urgent === true,
    due, dueKind: kind, daily: task.daily === true,
    children: SubTree.make(task.children || []),
  };
}

/** 清单里的一条 → 同样的写法（list --json 用）。 */
function fromItem(item, categoryName) {
  const out = { title: item.title };
  if (categoryName) out.category = categoryName;
  if (item.urgent) out.urgent = true;
  if (item.daily) out.daily = true;
  if (!item.due) {
    out.kind = 'todo';
  } else {
    out.kind = item.dueKind;
    out.date = item.due.dateString;
    if (item.due.minute != null) out.start = item.due.string.split(' ')[1].split('-')[0];
    if (item.dueKind === 'plan' && item.due.end != null) out.end = item.due.string.split('-').pop();
  }
  if (item.children && item.children.length) out.children = SubTree.steps(item.children);
  return out;
}

/** 认三种写法：{"tasks": [...], "note": "..."}、一个数组、单独一条。返回 {tasks, note}；看不懂报错（中文说明）。 */
function decodeEnvelope(input) {
  let value = input;
  if (typeof input === 'string' || Buffer.isBuffer(input)) {
    let text = String(input).replace(/^﻿/, '');
    try { value = JSON.parse(text); } catch (error) { throw new Error('不是有效的 JSON：' + error.message); }
  }
  let list;
  let note = null;
  if (Array.isArray(value)) list = value;
  else if (value && typeof value === 'object' && Array.isArray(value.tasks)) {
    list = value.tasks;
    note = cleanText(value.note);
  } else if (value && typeof value === 'object' && ('title' in value || 'text' in value)) list = [value];
  else throw new Error('要么是 {"tasks": [...]}，要么是一个数组，要么是单独一条');
  return { tasks: list.map(normalizeTask), note };
}

// ---------------------------------------------------------------------------
// 别的程序把待办交给浮窗：往数据文件夹的 inbox 里放一个 JSON 文件，浮窗看到以后加进清单、删掉文件。

function inboxFolder(directory) { return path.join(directory, 'inbox'); }

/** 写一个文件。先写到临时名字再改名，浮窗不会读到写了一半的文件。 */
function dropIntoInbox(envelope, directory) {
  const folder = inboxFolder(directory);
  fs.mkdirSync(folder, { recursive: true });
  const name = `${Date.now()}-${crypto.randomUUID().slice(0, 8).toUpperCase()}`;
  const temporary = path.join(folder, `.${name}.tmp`);
  const final = path.join(folder, `${name}.json`);
  const clean = (t) => Object.fromEntries(Object.entries(t).filter(([, v]) => v != null && v !== ''));
  fs.writeFileSync(temporary, JSON.stringify({ tasks: envelope.tasks.map(clean), note: envelope.note || undefined }, null, 2), 'utf8');
  fs.renameSync(temporary, final);
  return final;
}

/** inbox 里还有没有没读的文件。 */
function inboxWaiting(directory) {
  try { return fs.readdirSync(inboxFolder(directory)).some((n) => n.endsWith('.json') && !n.startsWith('.')); } catch { return false; }
}

/**
 * 把 inbox 里的文件都读出来加进清单，读完删掉。看不懂的改名成 .bad 留着。
 * grace（毫秒）：刚写出来不到这么久的文件读不懂时先不动，可能还没写完（别的程序直接往这里写文件时）。
 */
function collectInbox(store, { grace = 0 } = {}) {
  const folder = inboxFolder(store.directory);
  let names;
  try { names = fs.readdirSync(folder); } catch { return []; }
  let added = [];
  for (const name of names.sort()) {
    if (!name.endsWith('.json') || name.startsWith('.')) continue;
    const file = path.join(folder, name);
    try {
      const envelope = decodeEnvelope(fs.readFileSync(file, 'utf8'));
      added = added.concat(store.addPlanned(envelope.tasks, toItemFields));
      try { fs.unlinkSync(file); } catch { /* 下次再说 */ }
    } catch (error) {
      let fresh = false;
      try { fresh = grace > 0 && Date.now() - fs.statSync(file).mtimeMs < grace; } catch { continue; }
      if (fresh) continue;
      console.error(`FloatTodo: 看不懂 inbox 里的 ${name}：${error.message}`);
      try { fs.renameSync(file, file + '.bad'); } catch { /* 留着 */ }
    }
  }
  return added;
}

module.exports = {
  normalizeTask, normalizeSteps, countSteps, stepLines, resolveTime, timeLabel, toItemFields, fromItem, decodeEnvelope,
  inboxFolder, inboxWaiting, dropIntoInbox, collectInbox,
};
