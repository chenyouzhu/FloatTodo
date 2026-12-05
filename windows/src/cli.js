'use strict';
// 命令行：让别的程序（终端、脚本、Claude Code 这类 AI 助手）往浮窗里加待办、读清单。
// 在 Windows 上用安装文件夹里的 floattodo.cmd 运行（它用浮窗自带的 Node 跑这个文件）：
//
//   floattodo add "跑 Western #实验 @明天 9-12点" "回审稿意见 @周五前 !!"
//   floattodo add --file tasks.json
//   floattodo add '{"tasks":[{"title":"组会","kind":"plan","date":"2026-12-04","start":"14:00","end":"16:00"}]}'
//   floattodo list [--json]
//
// 加的待办不直接写进清单文件，而是放进数据文件夹的 inbox：开着的浮窗马上加进去；没开的话下次打开时加。

const fs = require('fs');
const path = require('path');
const os = require('os');
const { TodoStore, quickEntry, isAgenda, isLater, dueState, SubTree } = require('./core/store');
const { decodeEnvelope, dropIntoInbox, timeLabel, fromItem, inboxFolder, stepLines } = require('./core/plan');
const { dueText } = require('./core/view');

/** 默认的数据文件夹：Windows 上是 %APPDATA%\FloatTodo；别的系统（只在开发时用）是 ~/.floattodo-dev。 */
function defaultDirectory() {
  if (process.platform === 'win32' && process.env.APPDATA) return path.join(process.env.APPDATA, 'FloatTodo');
  return path.join(os.homedir(), '.floattodo-dev');
}

const USAGE = `浮窗待办 · 命令行

用法：
  floattodo add "文字" ["文字"…]   一条一条加，写法和浮窗输入栏一样：#类型 !! @明天 14:00-16:00 @周五前
  floattodo add --file <文件.json>  加一批整理好的待办（JSON，格式见下）
  floattodo add '<JSON>'            同上，直接写在命令里
  floattodo add                     从标准输入读（JSON，或每行一条文字；往里缩进的行是上一条的子项）
  floattodo list [--json]           看清单（--json 给程序读）
  floattodo selftest                自测：时间、清单、AI 请求（只用临时文件夹，不碰你的清单）
  floattodo uitest                  界面测试：在看不见的窗口里点一遍（不联网，也不碰你的清单）

JSON 格式（可以是 {"tasks":[…]}、一个数组，或者单独一条）：
  {"tasks": [
    {"title": "组会", "kind": "plan", "date": "2026-12-04", "start": "14:00", "end": "16:00"},
    {"title": "回复审稿意见", "kind": "deadline", "date": "2026-12-05", "category": "文章", "urgent": true},
    {"title": "订实验用品", "kind": "todo", "category": "实验",
     "children": [{"title": "抗体", "children": ["β-actin", "HRP 二抗"]}, "枪头", "离心管"]},
    {"title": "整理实验记录", "kind": "todo", "daily": true},
    {"text": "跑 Western #实验 @明天 9-12点"}
  ]}
  kind：todo 不定时间，一直显示；plan 安排在那天（那段时间）做，到那天才出现；deadline 截止日期，一直显示。
  date 写 yyyy-MM-dd（也认「明天」「周五」）；start / end 写 HH:mm；category 写已有的类型名。
  也可以只写 text，按浮窗输入栏的规则读。
  children 是子项：一句话，或者 {"title": …, "children": […]}；连同待办本身最多三级，再深的放到第三级。

文字的写法里，往里缩进（空格或 Tab，前面可以带「- 」）的行是上一条的子项，再缩进一层是子项的子项：
  订实验用品 #实验 @明天
    - 抗体
      - β-actin
    - 枪头

加的待办先放进数据文件夹的 inbox，浮窗开着时马上出现，没开的话下次打开时加进去。
选项：--data-dir <文件夹> 用另一份数据（调试用）。`;

/** 按缩进把几行拼成子项：比第一行缩进得多的，算前一行的子项。 */
function tree(lines) {
  const result = [];
  let k = 0;
  while (k < lines.length) {
    const first = lines[k];
    k += 1;
    const start = k;
    while (k < lines.length && lines[k].indent > first.indent) k += 1;
    const inner = lines.slice(start, k);
    result.push(inner.length ? { title: first.title, children: tree(inner) } : { title: first.title });
  }
  return result;
}

/**
 * 一行一条的文字 → 整理好的待办（按浮窗输入栏的规则读）。往里缩进的行是上一条的子项（缩进得更多是子项的子项）；
 * 行首的「- 」「* 」「• 」可写可不写。
 */
function parseText(text, categories, now = new Date()) {
  const tasks = [];
  let steps = [];
  const flush = () => {
    if (tasks.length && steps.length) tasks[tasks.length - 1].children = tree(steps);
    steps = [];
  };
  for (const raw of String(text).split(/\r\n|[\n\r\u0085\u2028\u2029\v\f]/)) {
    let indent = 0;
    let body = raw;
    while (body && (body[0] === ' ' || body[0] === '\t' || body[0] === '\u3000')) {
      indent += body[0] === '\t' ? 4 : (body[0] === '\u3000' ? 2 : 1);
      body = body.slice(1);
    }
    for (const bullet of ['- ', '* ', '• ', '· ', '+ ']) {
      if (body.startsWith(bullet)) { body = body.slice(bullet.length); break; }
    }
    const line = body.trim();
    if (!line) continue;
    if (indent > 0 && tasks.length) { steps.push({ indent, title: line }); continue; }
    flush();
    const parsed = quickEntry(line, categories, now);
    if (!parsed.title.trim()) continue;
    tasks.push({ title: '', text: line, category: null, urgent: null, kind: null, date: null, start: null, end: null, daily: null, children: null });
  }
  flush();
  return tasks;
}

/** 子项一行一行打出来（前面空几格）。 */
function printSteps(list, depth, out) {
  for (const line of stepLines(list)) out('  '.repeat(depth + line.depth) + (line.done ? '☑ ' : '☐ ') + line.title);
}

function readStdin() {
  try { return fs.readFileSync(0, 'utf8'); } catch { return ''; }
}

function add(args, directory, out, err) {
  let inputs = [];
  for (let i = 0; i < args.length; i += 1) {
    if (args[i] === '--file' && i + 1 < args.length) {
      try { inputs.push(fs.readFileSync(args[i + 1], 'utf8')); } catch (e) { err(`读不了文件：${args[i + 1]}（${e.message}）`); return 2; }
      i += 1;
    } else if (args[i] !== '-') {
      inputs.push(args[i]);
    }
  }
  if (!inputs.length) {
    if (!args.includes('-') && process.stdin.isTTY) { err('没有要加的内容。\n\n' + USAGE); return 2; }
    inputs = [readStdin()];
  }
  const { categories } = TodoStore.peek(directory);
  const now = new Date();
  let tasks = [];
  let note = null;
  for (const input of inputs) {
    const clean = String(input).replace(/^﻿/, '').trim();
    if (!clean) continue;
    if (clean.startsWith('{') || clean.startsWith('[')) {
      try {
        const envelope = decodeEnvelope(clean);
        tasks = tasks.concat(envelope.tasks);
        note = note || envelope.note;
      } catch (e) {
        err('看不懂这段 JSON：' + e.message);
        return 2;
      }
    } else {
      tasks = tasks.concat(parseText(String(input).replace(/^﻿/, ''), categories, now));
    }
  }
  tasks = tasks.filter((t) => (t.title && t.title.trim()) || t.text);
  if (!tasks.length) { err('没有要加的待办（标题都是空的）。'); return 2; }
  try {
    dropIntoInbox({ tasks, note }, directory);
  } catch (e) {
    err('没能交给浮窗：' + e.message);
    return 1;
  }
  out(`已交给浮窗 ${tasks.length} 条：`);
  for (const task of tasks) {
    if (task.text && !task.title) {
      const p = quickEntry(task.text, categories, now);
      const cat = categories.find((c) => c.id === p.category);
      const time = p.due ? (p.deadline ? '截止 ' : '') + p.due.label(now) : '不定时间';
      out(`  · ${p.title}  [${time}]${cat ? ' #' + cat.name : ''}${p.urgent ? ' !!' : ''}`);
    } else {
      out(`  · ${task.title.trim()}  [${timeLabel(task, now)}]${task.category ? ' #' + task.category : ''}${task.urgent ? ' !!' : ''}${task.daily ? ' 每天' : ''}`);
    }
    printSteps(SubTree.steps(SubTree.make(task.children || [])), 2, out);
  }
  out(`放在 ${inboxFolder(directory)}：浮窗开着的话马上就会出现，没开的话下次打开时加进去。`);
  return 0;
}

function list(json, directory, out) {
  const { items, categories } = TodoStore.peek(directory);
  const now = new Date();
  const open = items.filter((i) => !i.done);
  const name = (item) => { const c = categories.find((x) => x.id === item.category); return c ? c.name : null; };
  const byTime = (a, b) => (a.due ? a.due.moment().getTime() : Infinity) - (b.due ? b.due.moment().getTime() : Infinity);
  const agenda = open.filter((i) => isAgenda(i, now)).sort(byTime);
  const later = open.filter((i) => isLater(i, now)).sort(byTime);
  const regular = open.filter((i) => !isAgenda(i, now) && !isLater(i, now));
  if (json) {
    out(JSON.stringify({ tasks: agenda.concat(regular, later).map((i) => fromItem(i, name(i))) }, null, 2));
    return 0;
  }
  const line = (item) => {
    let text = `  ☐ ${item.title}`;
    if (item.due) text += `  [${dueText(item.due, item.dueKind, dueState(item, now) || 'upcoming', now, false)}]`;
    if (name(item)) text += ` #${name(item)}`;
    if (item.urgent) text += ' !!';
    if (item.daily) text += ' 每天';
    return text;
  };
  const show = (item) => {
    let text = line(item);
    const progress = SubTree.leafProgress(item.children);
    if (progress.total) text += `  （子项 ${progress.done}/${progress.total}）`;
    out(text);
    printSteps(SubTree.steps(item.children || []), 3, out);
  };
  if (!open.length) out('清单是空的。');
  if (agenda.length) { out(`今天的安排（${agenda.length}）`); agenda.forEach(show); }
  if (regular.length) { out(`待办（${regular.length}）`); regular.forEach(show); }
  if (later.length) { out(`以后的安排（${later.length}）`); later.forEach(show); }
  const done = items.length - open.length;
  if (done) out(`已完成 ${done} 条`);
  return 0;
}

/** 界面测试要用真正的窗口（不能在命令行模式里跑）：另开一个浮窗进程跑，把结果打出来。 */
function uitest(out, err) {
  const { spawnSync } = require('child_process');
  const env = { ...process.env };
  delete env.ELECTRON_RUN_AS_NODE;
  const result = spawnSync(process.execPath, [path.join(__dirname, '..'), '--uitest'], { env, encoding: 'utf8', timeout: 180000 });
  if (result.error) { err('没能启动界面测试：' + result.error.message); return 1; }
  for (const line of String(result.stdout || '').split(/\r?\n/)) if (line.trim()) out(line);
  return result.status == null ? 1 : result.status;
}

/** 跑一个命令，返回退出码。out / err 是输出一行的函数（测试时可以换掉）。 */
function run(argv, out = (s) => process.stdout.write(s + '\n'), err = (s) => process.stderr.write(s + '\n')) {
  const args = argv.slice();
  let directory = defaultDirectory();
  const d = args.indexOf('--data-dir');
  if (d >= 0 && d + 1 < args.length) {
    directory = path.resolve(args[d + 1]);
    args.splice(d, 2);
  }
  const command = args.shift();
  if (command === 'add') return add(args, directory, out, err);
  if (command === 'selftest') { require('../test/run.js'); return null; }
  if (command === 'uitest') return uitest(out, err);
  if (command === 'list') return list(args.includes('--json'), directory, out);
  out(USAGE);
  return command && !['help', '--help', '-h', '/?'].includes(command) ? 2 : 0;
}

module.exports = { run, defaultDirectory, parseText, USAGE };

if (require.main === module) {
  const code = run(process.argv.slice(2));
  if (code != null) process.exitCode = code;
}
