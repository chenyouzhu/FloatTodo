'use strict';
// 浮窗待办 Windows 版的自测：时间解析、清单、inbox、AI 请求、命令行、同步。和 Mac 版的自测是同一批检查。
// 只用临时文件夹，不碰真的数据。运行（不用装 Node，用浮窗自带的）：
//   Windows：  set ELECTRON_RUN_AS_NODE=1 && FloatTodo.exe resources\app\test\run.js
//   开发时：   ELECTRON_RUN_AS_NODE=1 <Electron> test/run.js

const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');
const due = require('../src/core/due');
const store = require('../src/core/store');
const plan = require('../src/core/plan');
const ai = require('../src/core/ai');
const view = require('../src/core/view');
const cli = require('../src/cli');
const system = require('../src/core/system');
const aiscan = require('../src/core/aiscan');
const mview = require('../src/core/monitorview');
const monitors = require('../src/monitors');

const { DueDate, parseDue, parseTimeRange, presets } = due;
const { TodoStore, quickEntry, DEFAULT_CATEGORIES, dueState } = store;

let passed = 0;
const failures = [];
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
function check(ok, message) {
  if (ok) passed += 1;
  else failures.push(message);
  process.stdout.write(`${ok ? '  ✓' : '  ✗'} ${message}\n`);
}
const eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'floattodo-test-'));
function at(month, day, hour = 0, minute = 0, year = 2026) { return new Date(year, month - 1, day, hour, minute); }
const D = (text) => DueDate.parse(text);

async function main() {
  // 测试里的「现在」：2026 年 12 月 2 日，周三，上午 10 点。
  let now = at(12, 2, 10);

  // ---------------------------------------------------------------- 到期时间
  process.stdout.write('到期时间\n');
  check(D('2026-12-05').string === '2026-12-05' && D('2026-12-05 15:00').string === '2026-12-05 15:00'
    && D('2026-12-05T09:05') && D('2026-12-05T09:05').minute === 545, '到期：文件里写成「2026-12-05」或「2026-12-05 15:00」');
  check(!D('2026-13-01') && !D('2026-02-30') && !D('明天') && !D('2026-12-05 25:00') && !D(''), '到期：不存在的日期和时间不认');
  const encoded = JSON.stringify(store.encodeItem(store.makeItem({ title: 'x', due: D('2026-12-05 15:00') })));
  check(encoded.includes('"due":"2026-12-05 15:00"'), '到期：存进文件的是一眼能看懂的文字');
  const broken = store.decodeItem({ title: '手写的', due: '下礼拜吧' });
  check(broken.title === '手写的' && broken.due == null, '到期：手动改文件时把日期写错了，只是当作没有期限，待办还在');

  check(D('2026-12-02').state(now) === 'today' && !D('2026-12-02').isOverdue(at(12, 2, 23, 59)) && D('2026-12-02').isOverdue(at(12, 3)),
    '到期：没写几点的，当天结束才算过期');
  check(D('2026-12-02 09:00').state(now) === 'overdue' && D('2026-12-02 15:00').state(now) === 'today' && D('2026-12-02 10:00').isOverdue(now),
    '到期：写了几点的，到点就算过期');
  check(D('2026-12-03').state(now) === 'upcoming' && D('2026-12-01').state(now) === 'overdue', '到期：明天的还早，昨天的已经过期');

  const labels = ['2026-12-02', '2026-12-03 15:00', '2026-12-04', '2026-12-01', '2026-11-30 09:30', '2026-12-05',
    '2026-12-08', '2026-12-15', '2027-01-03', '2026-11-20'].map((s) => D(s).label(now));
  check(eq(labels, ['今天', '明天 15:00', '后天', '昨天', '前天 09:30', '周六', '周二', '12月15日', '2027年1月3日', '11月20日']),
    `到期：显示成「今天」「明天 15:00」「周六」「12月15日」：${labels}`);

  const read = (text) => { const d = parseDue(text, now); return d ? d.string : '-'; };
  const days = ['今天', '明天', '后天', '大后天', '周五', '周三', '周一', '下周一', '下周五', '本周一', '星期天', '礼拜二'].map(read);
  check(eq(days, ['2026-12-02', '2026-12-03', '2026-12-04', '2026-12-05', '2026-12-04', '2026-12-02', '2026-12-07',
    '2026-12-07', '2026-12-11', '2026-11-30', '2026-12-06', '2026-12-08']), `读日期：今天、明天、周几、下周几：${days}`);
  const dates = ['12-5', '12/25', '12.31', '12月5日', '1-5', '2027-3-1', '2027年3月1号', '5号', '1号', '2-30', '13-1'].map(read);
  check(eq(dates, ['2026-12-05', '2026-12-25', '2026-12-31', '2026-12-05', '2027-01-05', '2027-03-01', '2027-03-01',
    '2026-12-05', '2027-01-01', '-', '-']), `读日期：几月几号；今年已经过了的算明年，这个月已经过了的算下个月：${dates}`);
  const times = ['15:00', '9:00', '3点', '下午3点', '下午3点半', '晚上8点20', '3pm', '11:30am', '中午12点', '１５：３０', '25:00', '下午'].map(read);
  check(eq(times, ['2026-12-02 15:00', '2026-12-03 09:00', '2026-12-03 03:00', '2026-12-02 15:00', '2026-12-02 15:30',
    '2026-12-02 20:20', '2026-12-02 15:00', '2026-12-02 11:30', '2026-12-02 12:00', '2026-12-02 15:30', '-', '-']),
  `读时间：只写几点的，今天还没到就是今天，已经过了就是明天：${times}`);
  const both = ['明天15:00', '周五下午3点', '12-515:00', '12-5 15:00', '明天 9点半', '12-25晚上8点', '明天见', '张三', ''].map(read);
  check(eq(both, ['2026-12-03 15:00', '2026-12-04 15:00', '2026-12-05 15:00', '2026-12-05 15:00', '2026-12-03 09:30',
    '2026-12-25 20:00', '-', '-', '-']), `读日期：日期和时间可以连着写，也可以空一格；读不懂的不认：${both}`);

  const cats = DEFAULT_CATEGORIES;
  const entry = (text) => {
    const r = quickEntry(text, cats, now);
    return `${r.title}|${r.category || '-'}|${r.urgent ? '!' : '-'}|${r.due ? r.due.string : '-'}`;
  };
  check(entry('交报告 @明天') === '交报告|-|-|2026-12-03' && entry('＠周五 交报告') === '交报告|-|-|2026-12-04',
    '标记：开头或结尾写「@明天」「@周五」定到期时间');
  check(entry('@周五 15:00 组会') === '组会|-|-|2026-12-04 15:00' && entry('组会 @周五 15:00') === '组会|-|-|2026-12-04 15:00'
    && entry('写总结 @12-5 @16:30') === '写总结|-|-|2026-12-05 16:30',
  `标记：「@周五 15:00」中间空一格也认：${entry('@周五 15:00 组会')} / ${entry('组会 @周五 15:00')}`);
  check(entry('跑胶 #实验 @明天 15:00 !!') === '跑胶|experiment|!|2026-12-03 15:00' && entry('!! @15:00 #文章 改图') === '改图|paper|!|2026-12-02 15:00',
    `标记：类型、紧急、到期时间可以一起写：${entry('跑胶 #实验 @明天 15:00 !!')}`);
  check(entry('发邮件给 @张三') === '发邮件给 @张三|-|-|-' && entry('开会 15:00') === '开会 15:00|-|-|-'
    && entry('@明天') === '@明天|-|-|-' && entry('周五 @ 开会') === '周五 @ 开会|-|-|-',
  '标记：不是日期的「@某某」、没带 @ 的时间都不动');

  const menu = presets(now, D('2026-12-20 16:00'));
  check(eq(menu.map((p) => p.title), ['今天', '明天 · 周四', '后天 · 周五', '下周一 · 12月7日', '一周后 · 12月9日'])
    && eq(menu.map((p) => p.due.string), ['2026-12-02 16:00', '2026-12-03 16:00', '2026-12-04 16:00', '2026-12-07 16:00', '2026-12-09 16:00']),
  '菜单：今天、明天、后天、下周一、一周后；原来定了几点的，换日期时几点不变');
  const sunday = presets(at(12, 6, 10)).map((p) => p.title);
  check(eq(sunday, ['今天', '明天 · 周一', '后天 · 周二', '一周后 · 12月13日']), `菜单：周日时「下周一」就是明天，不重复列：${sunday}`);

  check(D('2026-12-05 14:00-16:00').string === '2026-12-05 14:00-16:00' && D('2026-12-05 14:00-16:00').end === 960
    && D('2026-12-05 16:00-14:00').string === '2026-12-05 16:00' && !D('2026-12-05 14:00-'),
  '时间段：文件里写成「2026-12-05 14:00-16:00」；结束比开始早的当没写');
  check(D('2026-12-03 14:00-16:00').label(now) === '明天 14:00–16:00' && D('2026-12-02 09:00').timeText === '09:00', '时间段：显示成「明天 14:00–16:00」');
  const ranges = ['14:00-16:00', '下午2点到4点', '9-11点', '下午2-4点', '14:00~15:30', '15:00-14:00', '3点-5点', '14:00', '明天']
    .map((t) => { const r = parseTimeRange(t); return r ? `${r.start}-${r.end == null ? '' : r.end}` : 'x'; });
  check(eq(ranges, ['840-960', '840-960', '540-660', '840-960', '840-930', '900-', '180-300', '840-', 'x']),
    `时间段：「14:00-16:00」「下午2点到4点」「9-11点」都认：${ranges}`);
  const rangeDays = ['9-11点', '8-9点', '明天14:00-16:00', '周五 下午2点到4点', '12-5 9:00-10:30'].map(read);
  check(eq(rangeDays, ['2026-12-02 09:00-11:00', '2026-12-03 08:00-09:00', '2026-12-03 14:00-16:00', '2026-12-04 14:00-16:00', '2026-12-05 09:00-10:30']),
    `时间段：没写哪天的，这段时间还没过去就是今天，过去了就是明天：${rangeDays}`);
  check(D('2026-12-02 14:00-16:00').planState(now) === 'today' && D('2026-12-02 09:00-11:00').planState(now) === 'now'
    && D('2026-12-02 08:00-09:30').planState(now) === 'overdue' && D('2026-12-02 09:00').planState(now) === 'now'
    && D('2026-12-02').planState(now) === 'today' && D('2026-12-01').planState(now) === 'overdue'
    && D('2026-12-03 09:00').planState(now) === 'upcoming', '安排：今天还没到点、正在进行、已经过去、以后');

  const kindEntry = (text) => {
    const r = quickEntry(text, cats, now);
    return `${r.title}|${r.due ? r.due.string : '-'}|${r.deadline ? '截止' : '安排'}`;
  };
  const kinds = ['组会 @周四 14:00-16:00', '@明天 下午2点到4点 跑胶', '@周五前 交稿', '交稿 @12-10截止', '写总结 @明天之前', '看 @前天', '@9-11点 上课'].map(kindEntry);
  check(eq(kinds, ['组会|2026-12-03 14:00-16:00|安排', '跑胶|2026-12-03 14:00-16:00|安排', '交稿|2026-12-04|截止',
    '交稿|2026-12-10|截止', '写总结|2026-12-03|截止', '看 @前天|-|安排', '上课|2026-12-02 09:00-11:00|安排']),
  `标记：「@周四 14:00-16:00」是安排，「@周五前」「@12-10截止」是截止日期：${kinds}`);

  // ---------------------------------------------------------------- 标记
  process.stdout.write('标记和类型\n');
  const tag = (text) => { const r = quickEntry(text, cats, now); return `${r.title}|${r.category || '-'}|${r.urgent ? '!' : '-'}`; };
  check(eq(cats.map((c) => c.name), ['实验', '文章']) && cats[0].color !== cats[1].color, '类型：默认有「实验」「文章」两种，颜色不同');
  check(tag('跑胶 #实验') === '跑胶|experiment|-' && tag('#文章 改摘要') === '改摘要|paper|-', '标记：结尾写「#实验」归到实验');
  check(tag('＃实验 跑胶 ！！') === '跑胶|experiment|!' && tag('！！ 改图 ＃文章') === '改图|paper|!', '标记：全角的＃和！！也认，开头结尾都可以');
  check(tag('交报告!!') === '交报告|-|!' && tag('!!交报告') === '交报告|-|!', '标记：紧贴着写「!!」标为紧急');
  check(tag('交报告 !') === '交报告|-|!', '标记：单独的一个「!」也算紧急');
  check(tag('太好了!') === '太好了!|-|-', '标记：句尾普通的一个感叹号不动');
  check(tag('把 #实验 的结果发给老师') === '把 #实验 的结果发给老师|-|-', '标记：写在句子中间的不算，文字原样保留');
  check(tag('读文献 #综述') === '读文献 #综述|-|-', '标记：没有这个类型时不动文字');
  check(tag('#实验 !!') === '#实验 !!|-|-', '标记：去掉标记就什么都不剩时，当作普通文字');

  // ---------------------------------------------------------------- 清单
  process.stdout.write('清单\n');
  const clock = () => now;
  const item = (s, title) => s.items.find((i) => i.title === title);
  const id = (s, title) => item(s, title).id;
  const titles = (list) => list.map((i) => i.title);
  const dir = path.join(root, 'due');
  const s = new TodoStore(dir, clock);
  s.add('A');
  s.add('B', { due: D('2026-12-02 15:00') });
  s.add('C @明天');
  s.add('D @昨天的事', { due: D('2026-12-01') });
  s.add('E @9:00', { due: D('2026-12-20') });
  s.add('F', { urgent: true, due: D('2026-12-02 09:00') });
  s.add('G', { due: D('2026-12-02') });
  s.add('H @周五前');
  s.add('I', { due: D('2026-12-01'), dueKind: 'deadline' });
  s.add('J @14:00-16:00');
  const same = (a, b) => (a == null && b == null) || (a && b && a.equals(b));
  check(same(item(s, 'B').due, D('2026-12-02 15:00')) && same(item(s, 'C').due, D('2026-12-03')) && same(item(s, 'E').due, D('2026-12-03 09:00'))
    && item(s, 'H').dueKind === 'deadline' && item(s, 'C').dueKind === 'plan' && same(item(s, 'J').due, D('2026-12-02 14:00-16:00')),
  '清单：添加时可以带上时间；标题里写了「@…」的以写的为准；「@周五前」是截止');
  check(eq(titles(s.agenda()), ['D @昨天的事', 'F', 'J', 'B', 'G']), `清单：「今天的安排」按时间排，以前没做完的在最前，没定几点的在最后：${titles(s.agenda())}`);
  check(eq(titles(s.pending()), ['A', 'H', 'I']), `清单：普通待办是不定时间的和截止的，安排在以后的先不列：${titles(s.pending())}`);
  check(s.laterCount === 2 && !s.isShown(item(s, 'C')) && s.isShown(item(s, 'C'), 'schedule') && s.isShown(item(s, 'H')) && s.shownItems.length === 8,
    '清单：「C」「E」安排在明天，今天先不显示，在「日程」里看得到');
  const schedule = s.scheduleDays();
  check(eq(schedule.map((d) => d.id), ['overdue', '2026-12-02', '2026-12-03', '2026-12-04'])
    && eq(schedule.map((d) => d.title), ['已过期', '今天 · 12月2日 周三', '明天 · 12月3日 周四', '后天 · 12月4日 周五'])
    && eq(schedule.map((d) => titles(d.items)), [['D @昨天的事', 'I'], ['F', 'J', 'B', 'G'], ['E', 'C'], ['H']]) && s.scheduleCount === 9,
  `日程：按日子分开，已经过期的在最前面，每天里按时间排：${JSON.stringify(schedule.map((d) => titles(d.items)))}`);
  check(eq(titles(s.overdue(now)), ['D @昨天的事', 'I']), '清单：已过期的是昨天安排的那条和昨天截止的那条');
  check(dueState(item(s, 'F'), now) === 'now' && dueState(item(s, 'J'), now) === 'today' && dueState(item(s, 'J'), at(12, 2, 15, 30)) === 'now'
    && dueState(item(s, 'J'), at(12, 2, 16, 30)) === 'overdue' && dueState(item(s, 'H'), now) === 'upcoming' && dueState(item(s, 'I'), now) === 'overdue',
  '清单：每一条的状态（正在做、还没到点、已经过去、截止的倒数）');
  check(eq(titles(s.becameDue(at(12, 2, 9, 30), at(12, 2, 15))), ['B', 'J']) && s.becameDue(at(12, 2, 15), at(12, 2, 16)).length === 0
    && s.nextDueMoment(now).getTime() === at(12, 2, 14).getTime(), '到点提醒：定了几点的到点时提醒一次');
  s.toggle(id(s, 'J'));
  check(s.nextDueMoment(now).getTime() === at(12, 2, 15).getTime() && s.scheduleCount === 8, '到点提醒：做完的不再提醒，也不算在「日程」里');
  s.toggle(id(s, 'J'));

  s.setDue(id(s, 'A'), D('2026-12-10'));
  s.rename(id(s, 'G'), 'G2 @周五 18:00');
  s.rename(id(s, 'H'), 'H2 @12-10截止');
  s.setDue(id(s, 'C'), null);
  s.setDueKind(id(s, 'J'), 'deadline');
  check(same(item(s, 'A').due, D('2026-12-10')) && item(s, 'A').dueKind === 'plan' && same(item(s, 'G2').due, D('2026-12-04 18:00'))
    && item(s, 'G2').dueKind === 'plan' && same(item(s, 'H2').due, D('2026-12-10')) && item(s, 'H2').dueKind === 'deadline'
    && item(s, 'C').due == null && same(item(s, 'J').due, D('2026-12-02 14:00')) && item(s, 'J').dueKind === 'deadline',
  '清单：时间可以改、可以去掉；改成截止时去掉「到几点」；改标题时写「@周五 18:00」「@12-10截止」也能改');
  check(eq(titles(s.agenda()), ['D @昨天的事', 'F', 'B']) && eq(titles(s.pending()), ['C', 'H2', 'I', 'J']) && s.laterCount === 3,
    `清单：改完以后各归各位：${titles(s.agenda())} / ${titles(s.pending())}`);
  const reopened = new TodoStore(dir, clock);
  check(eq(reopened.items.map(store.encodeItem), s.items.map(store.encodeItem)), '清单：重新打开后时间和种类不变');

  s.setDaily(id(s, 'B'), true);
  s.toggle(id(s, 'B'));
  now = at(12, 4, 8);
  s.rolloverIfNeeded();
  check(same(item(s, 'B').due, D('2026-12-04 15:00')) && item(s, 'B').done === false && same(item(s, 'A').due, D('2026-12-10'))
    && same(item(s, 'F').due, D('2026-12-02 09:00')) && s.agenda()[0].title === 'D @昨天的事',
  '清单：每天重复的，时间每天跟着挪到当天，几点不变；没做完的安排留着，算已过期');
  const history = fs.readFileSync(path.join(dir, 'history.md'), 'utf8');
  check(history.includes('## 2026-12-02') && history.includes('B（每天）'), '历史：换天时做完的记进 history.md');

  const oldDir = path.join(root, 'due-old');
  fs.mkdirSync(oldDir, { recursive: true });
  fs.writeFileSync(path.join(oldDir, 'todos.json'), '{"version":1,"day":"2026-12-04","items":[{"title":"老的一条","urgent":true},{"title":"带期限的","due":"2026-12-24"},{"title":"新写的","due":"2026-12-24 14:00-15:00","dueKind":"plan"}]}');
  const loaded = new TodoStore(oldDir, clock);
  loaded.setUrgent(loaded.items[0].id, true);
  check(item(loaded, '老的一条').due == null && item(loaded, '老的一条').urgent === true && item(loaded, '带期限的').dueKind === 'deadline'
    && same(item(loaded, '带期限的').due, D('2026-12-24')) && item(loaded, '新写的').dueKind === 'plan'
    && same(item(loaded, '新写的').due, D('2026-12-24 14:00-15:00')) && loaded.isShown(item(loaded, '带期限的')) && !loaded.isShown(item(loaded, '新写的')),
  '老文件：1.1 版的到期时间照旧当截止日期，一直显示');
  const file = JSON.parse(fs.readFileSync(path.join(oldDir, 'todos.json'), 'utf8'));
  const raw = file.items.find((i) => i.title === '新写的');
  check(raw.dueKind === 'plan' && raw.due === '2026-12-24 14:00-15:00' && /^[0-9A-F-]{36}$/.test(raw.id) && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(raw.createdAt)
    && Object.keys(file)[0] === 'categories', '文件：和 Mac 版一样的格式（大写 UUID、不带毫秒的时间、键按字母排）');

  // 坏文件
  const badDir = path.join(root, 'bad');
  fs.mkdirSync(badDir, { recursive: true });
  fs.writeFileSync(path.join(badDir, 'todos.json'), '{这不是 JSON');
  const original = console.error; console.error = () => {};
  const bad = new TodoStore(badDir, clock);
  console.error = original;
  check(bad.items.length === 0 && fs.readdirSync(badDir).some((n) => n.startsWith('todos.corrupt-')), '坏文件：读不懂时改名留着，从空清单开始，不覆盖');

  // 排序、分组、类型
  const sortDir = path.join(root, 'sort');
  now = at(12, 2, 10);
  const t = new TodoStore(sortDir, clock);
  for (const title of ['一', '二 #实验', '三 !!', '四 #文章', '五 #实验 !!', '六']) t.add(title);
  check(eq(titles(t.items), ['一', '二', '三', '四', '五', '六']) && item(t, '二').category === 'experiment' && item(t, '五').urgent,
    '添加：标记不留在标题里，保存的顺序就是添加的顺序');
  check(eq(titles(t.pending()), ['三', '五', '一', '二', '四', '六']), `排序：紧急的排在前面，其余保持原来的顺序：${titles(t.pending())}`);
  const grouped = (x) => x.groups(x.pending()).map((g) => `${g.category ? g.category.name : '未分类'}:${titles(g.items).join(',')}`).join(' / ');
  check(grouped(t) === '实验:五,二 / 文章:四 / 未分类:三,一,六', `分组：按类型分组，组内紧急的在前，未分类放最后：${grouped(t)}`);
  check(eq(titles(t.pending('cat:experiment')), ['五', '二']) && eq(titles(t.pending('urgent')), ['三', '五']), '筛选：只看某个类型 / 只看紧急');
  t.move(id(t, '六'), id(t, '一'));
  check(eq(titles(t.pending()), ['三', '五', '六', '一', '二', '四']), `拖动排序：不分组时可以在不紧急的几条之间随意拖：${titles(t.pending())}`);
  t.move(id(t, '六'), id(t, '三'));
  check(eq(titles(t.pending()), ['三', '五', '六', '一', '二', '四']), '拖动排序：不会越过紧急 / 不紧急的分界');
  t.move(id(t, '一'), id(t, '二'), true);
  check(eq(titles(t.pending()), ['三', '五', '六', '一', '二', '四']), '拖动排序：分组时只在同类型的几条之间换');
  t.toggle(id(t, '一'));
  t.add('七');
  check(t.items[t.items.length - 1].title === '一' && t.items[t.items.length - 2].title === '七', '勾掉的放最后，新加的在没做完的最后');
  t.setDaily(id(t, '一'), true);
  t.toggle(id(t, '二'));
  t.clearCompleted();
  check(item(t, '一') && !item(t, '二') && fs.readFileSync(path.join(sortDir, 'history.md'), 'utf8').includes('[实验] 二'),
    '清除已完成：只清一次性的，每天重复的保留；记进 history.md，带上类型');

  const lab = t.addCategory('  #组 会 ');
  check(lab && lab.name === '组会' && !['green', 'blue'].includes(lab.color), '新建类型：名字去掉空格和 #，自动挑一个没用过的颜色');
  check(t.addCategory('组会') == null && t.addCategory('  ') == null && t.addCategory('#') == null, '新建类型：重名或空名字不建');
  const unnamed = t.addCategory();
  check(unnamed.name === '新类型' && t.addCategory().name === '新类型2', '新建类型：不给名字时先叫「新类型」');
  check(!t.renameCategory(unnamed.id, '实验') && t.renameCategory(unnamed.id, '读文献'), '改名：和别的类型重名时不改');
  t.setCategoryColor(lab.id, 'red');
  const colorBefore = t.category(lab.id).color;
  t.setCategoryColor(lab.id, 'pink');
  check(colorBefore !== 'red' && t.category(lab.id).color === 'pink', '换颜色：只能换成调色板里的颜色（红色留给紧急）');
  const count = t.items.length;
  t.deleteCategory('experiment');
  check(t.items.length === count && item(t, '五').category == null, '删除类型：待办一条都不删，原来属于它的变成未分类');
  t.moveCategory(lab.id, -1);
  check(t.categories.findIndex((c) => c.id === lab.id) === 0 || t.categories[0].id === lab.id || t.categories.findIndex((c) => c.id === lab.id) < 2,
    '类型可以调顺序');

  // ---------------------------------------------------------------- 整理好的待办、inbox
  process.stdout.write('整理好的待办和 inbox\n');
  now = at(12, 2, 10);
  const r = (task) => { const x = plan.resolveTime(plan.normalizeTask(task), now); return `${x.due ? x.due.string : '-'}|${x.kind}`; };
  check(r({ title: 'a', kind: 'plan', date: '2026-12-04', start: '14:00', end: '16:00' }) === '2026-12-04 14:00-16:00|plan'
    && r({ title: 'a', kind: 'deadline', date: '2026-12-05', start: '17:00', end: '18:00' }) === '2026-12-05 17:00|deadline'
    && r({ title: 'a', kind: 'todo', date: '2026-12-05' }) === '-|plan' && r({ title: 'a' }) === '-|plan'
    && r({ title: 'a', kind: 'plan', date: '明天' }) === '2026-12-03|plan' && r({ title: 'a', kind: 'plan', start: '9:00' }) === '2026-12-03 09:00|plan'
    && r({ title: 'a', kind: 'plan', date: '乱写的' }) === '-|plan' && r({ title: 'a', kind: 'PLAN', date: '2026-12-04', start: '下午3点' }) === '2026-12-04 15:00|plan',
  '整理好的待办：日期、开始、结束换算成清单里的时间；看不懂的当没写；截止不带「到几点」');
  check(plan.timeLabel(plan.normalizeTask({ title: 'a', kind: 'deadline', date: '2026-12-04' }), now) === '截止 后天'
    && plan.timeLabel(plan.normalizeTask({ title: 'a' }), now) === '不定时间', '整理好的待办：给人看的时间写法');
  let envelope;
  try { envelope = plan.decodeEnvelope('\uFEFF{"tasks":[{"title":" 组会 ","kind":"plan","date":"2026-12-04","start":"14:00","end":null,"urgent":"yes"}],"note":"好"}'); } catch (e) { envelope = null; }
  check(envelope && envelope.tasks.length === 1 && envelope.tasks[0].end == null && envelope.tasks[0].urgent == null && envelope.note === '好',
    'JSON：开头的 BOM、多余的 null、写错类型的字段都能容忍');
  const shapes = ['[{"title":"一"},{"title":"二"}]', '{"title":"一"}', '{"text":"跑胶 @明天"}'].map((x) => plan.decodeEnvelope(x).tasks.length);
  let errors = 0;
  for (const x of ['不是 JSON', '{"foo":1}', '{"tasks":[{"kind":"plan"}]}', '{"tasks":[1]}']) { try { plan.decodeEnvelope(x); } catch { errors += 1; } }
  check(eq(shapes, [2, 1, 1]) && errors === 4, 'JSON：认 {"tasks":[…]}、数组、单独一条；少了 title 的报错');

  const inboxDir = path.join(root, 'inbox-store');
  const u = new TodoStore(inboxDir, clock);
  u.addCategory('组会');
  const file1 = plan.dropIntoInbox(plan.decodeEnvelope('{"tasks":[{"title":"组会","kind":"plan","date":"2026-12-04","start":"14:00","end":"16:00","category":"组会"},'
    + '{"title":"回审稿意见","kind":"deadline","date":"2026-12-05","category":"文章","urgent":true},{"title":"订抗体","kind":"todo","category":"不存在的"},'
    + '{"title":"整理记录","daily":true},{"title":"   "}]}'), inboxDir);
  plan.dropIntoInbox(plan.decodeEnvelope('{"text":"跑 Western #实验 @明天 9-12点 !!"}'), inboxDir);
  fs.writeFileSync(path.join(plan.inboxFolder(inboxDir), '0-bad.json'), '这不是 JSON');
  fs.writeFileSync(path.join(plan.inboxFolder(inboxDir), '.half.tmp'), '{');
  console.error = () => {};
  const added = plan.collectInbox(u);
  console.error = original;
  const names = fs.readdirSync(plan.inboxFolder(inboxDir)).sort();
  check(path.basename(file1).endsWith('.json') && added.length === 5 && eq(names, ['.half.tmp', '0-bad.json.bad']),
    `inbox：读完的文件删掉，看不懂的改成 .bad 留着，写到一半的不读：${names}`);
  const meeting = item(u, '组会');
  const review = item(u, '回审稿意见');
  const western = item(u, '跑 Western');
  check(meeting && same(meeting.due, D('2026-12-04 14:00-16:00')) && meeting.dueKind === 'plan' && u.category(meeting.category).name === '组会'
    && review.dueKind === 'deadline' && review.category === 'paper' && review.urgent && item(u, '订抗体').category == null && item(u, '整理记录').daily
    && western && western.category === 'experiment' && western.urgent && same(western.due, D('2026-12-03 09:00-12:00')),
  'inbox：类型按名字对上（不分大小写），没有的当未分类；text 写法按输入栏的规则读');

  // ---------------------------------------------------------------- AI
  process.stdout.write('AI 安排\n');
  const ctx = ai.planContext(u, now, true);
  check(eq(ctx.categories, ['实验', '文章', '组会']) && ctx.scheduled.some((x) => x.startsWith('2026-12-04 14:00-16:00 组会')) && ctx.pending.includes('订抗体'),
    'AI：带上类型和清单里已有的安排');
  check(ai.planContext(u, now, false).scheduled.length === 0, 'AI：可以不带清单内容');
  const settings = ai.loadAISettings({});
  check(settings.provider === 'claude' && settings.model === 'claude-opus-5-5' && settings.baseURL === 'https://api.anthropic.com' && settings.includeContext,
    'AI 设置：默认用 Claude（claude-opus-5-5）');
  const savedSettings = ai.saveAISettings({}, { provider: 'compatible', model: 'qwen-max', baseURL: 'https://dashscope.example/v1', includeContext: false });
  const back = ai.loadAISettings(savedSettings);
  const backClaude = ai.loadAISettings(savedSettings, 'claude');
  check(back.provider === 'compatible' && back.model === 'qwen-max' && back.baseURL === 'https://dashscope.example/v1' && !back.includeContext
    && backClaude.model === 'claude-opus-5-5' && !('claude' in savedSettings.models), 'AI 设置：每种服务各记各的模型和地址，默认值不存');

  const req = ai.anthropicRequest(ai.loadAISettings({}), 'sk-test', '明天下午开组会', ctx);
  check(req.url === 'https://api.anthropic.com/v1/messages' && req.headers['x-api-key'] === 'sk-test' && req.headers['anthropic-version'] === '2026-10-21'
    && req.body.model === 'claude-opus-5-5' && req.body.output_config.format.type === 'json_schema' && req.body.output_config.effort === 'medium'
    && req.body.fallbacks === 'default' && req.headers['anthropic-beta'] === 'server-side-fallback-2026-07-01' && req.body.max_tokens === 16000
    && req.body.messages[0].content.includes('明天下午开组会') && req.body.messages[0].content.includes('2026-12-02'),
  'Claude：请求格式对（JSON Schema 回答、effort、服务器端换模型）');
  const oldModel = ai.anthropicRequest({ provider: 'claude', model: 'claude-3-5-haiku', baseURL: 'https://proxy.example/' }, 'k', 'x', ctx);
  check(oldModel.url === 'https://proxy.example/v1/messages' && !oldModel.body.output_config.effort && !oldModel.body.fallbacks && !oldModel.headers['anthropic-beta'],
    'Claude：老模型不带 effort，也不带换模型');
  const gpt = ai.openAIRequest(ai.loadAISettings({}, 'openai'), 'sk-o', '写周报', ctx, { strictSchema: true });
  check(gpt.url === 'https://api.openai.com/v1/chat/completions' && gpt.headers.authorization === 'Bearer sk-o'
    && gpt.body.response_format.type === 'json_schema' && gpt.body.response_format.json_schema.strict === true, 'GPT：用严格的 JSON Schema 回答');
  const compat = ai.openAIRequest(ai.loadAISettings({}, 'compatible'), '', '写周报', ctx, { strictSchema: false });
  check(compat.url === 'https://api.deepseek.com/chat/completions' && !compat.headers.authorization && compat.body.response_format.type === 'json_object'
    && compat.body.messages[0].content.includes('JSON Schema'), '兼容接口：json_object 加上写在说明里的格式；没有 Key 也能发（本地模型）');
  let schemaOK = false;
  try {
    const sc = ai.schema(['实验']);
    const req = sc.properties.tasks.items.required;
    const step = sc.properties.tasks.items.properties.children.items;
    schemaOK = req.includes('title') && req.includes('children') && req.length === 9 && sc.additionalProperties === false
      && eq(step.required, ['title', 'children']) && eq(step.properties.children.items.required, ['title']) && ai.INSTRUCTIONS.includes('children：');
  } catch { schemaOK = false; }
  check(schemaOK, 'AI：回答的格式（JSON Schema）对，子项最多两层');

  const reply = { tasks: [{ title: '组会', category: '组会', urgent: false, kind: 'plan', date: '2026-12-03', start: '14:00', end: '16:00', daily: false }], note: '排好了' };
  const anthropicBody = JSON.stringify({ content: [{ type: 'text', text: JSON.stringify(reply) }], stop_reason: 'end_turn' });
  const calls = [];
  const fakeFetch = (responses) => async (url, init) => {
    calls.push({ url, init });
    const next = responses.shift();
    if (next instanceof Error) throw next;
    return { status: next.status, text: async () => next.body };
  };
  const got = await ai.runPlanner(ai.loadAISettings({}), 'sk-test', '明天下午两点到四点组会', ctx, { fetch: fakeFetch([{ status: 200, body: anthropicBody }]) });
  check(got.tasks.length === 1 && got.tasks[0].title === '组会' && got.note === '排好了' && JSON.parse(calls[0].init.body).model === 'claude-opus-5-5',
    'Claude：读出安排好的待办');
  const codeOf = async (settingsX, key, responses) => {
    try { await ai.runPlanner(settingsX, key, '随便', ctx, { fetch: fakeFetch(responses) }); return 'ok'; } catch (e) { return `${e.code}${e.status ? e.status : ''}`; }
  };
  const claude = ai.loadAISettings({});
  const codes = [
    await codeOf(claude, '', []),
    await codeOf(claude, 'k', [{ status: 401, body: '{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}' }]),
    await codeOf(claude, 'k', [{ status: 200, body: '{"content":[],"stop_reason":"refusal","stop_details":{"explanation":"不行"}}' }]),
    await codeOf(claude, 'k', [{ status: 200, body: '{"content":[{"type":"text","text":"{\\"tasks\\":["}],"stop_reason":"max_tokens"}' }]),
    await codeOf(claude, 'k', [{ status: 200, body: '{"content":[{"type":"text","text":"我不知道"}],"stop_reason":"end_turn"}' }]),
    await codeOf(claude, 'k', [new TypeError('fetch failed')]),
  ];
  check(eq(codes, ['noKey', 'http401', 'refused', 'truncated', 'badReply', 'network']), `Claude：各种出错都给出中文说明：${codes}`);
  const e401 = new ai.AIPlanError('http', 'invalid x-api-key', 401);
  check(e401.message.includes('API Key 不对') && e401.message.includes('invalid x-api-key'), 'AI：出错时说清楚是哪里不对');
  const fenced = '好的：\n```json\n' + JSON.stringify(reply) + '\n```';
  const openaiBody = (content, extra = {}) => JSON.stringify({ choices: [{ message: { content, ...extra }, finish_reason: 'stop' }] });
  calls.length = 0;
  const compatSettings = ai.loadAISettings({}, 'compatible');
  const retried = await ai.runPlanner(compatSettings, 'k', '组会', ctx, { fetch: fakeFetch([{ status: 400, body: '{"error":{"message":"response_format not supported"}}' }, { status: 200, body: openaiBody(fenced) }]) });
  check(retried.tasks[0].title === '组会' && calls.length === 2 && JSON.parse(calls[0].init.body).response_format && !JSON.parse(calls[1].init.body).response_format,
    '兼容接口：不认 response_format 时去掉再试一次；回复带了 ```json 也能读');
  const openaiCodes = [
    await codeOf(ai.loadAISettings({}, 'openai'), 'k', [{ status: 200, body: openaiBody(null, { refusal: '不行' }) }]),
    await codeOf(ai.loadAISettings({}, 'openai'), 'k', [{ status: 429, body: '{"error":{"message":"quota"}}' }]),
    await codeOf(ai.loadAISettings({}, 'openai'), 'k', [{ status: 200, body: openaiBody(JSON.stringify(reply)) }]),
    await codeOf({ provider: 'openai', model: 'x', baseURL: 'ftp://x' }, 'k', []),
  ];
  check(eq(openaiCodes, ['refused', 'http429', 'ok', 'badURL']), `GPT：拒绝、额度、正常、地址写错：${openaiCodes}`);
  const controller = new AbortController();
  const slow = (url, init) => new Promise((resolve, reject) => { init.signal.addEventListener('abort', () => reject(new Error('aborted'))); });
  const pending = ai.runPlanner(claude, 'k', 'x', ctx, { fetch: slow, signal: controller.signal }).catch((e) => e.code);
  controller.abort();
  check(await pending === 'cancelled', 'AI：可以取消');

  // ---------------------------------------------------------------- 浮窗显示的内容
  process.stdout.write('浮窗显示\n');
  now = at(12, 2, 10);
  const vdir = path.join(root, 'view');
  const v = new TodoStore(vdir, clock);
  v.add('组会 @14:00-16:00 #实验');
  v.add('跑胶 @9-11点');
  v.add('交稿 @周五前 #文章 !!');
  v.add('订抗体');
  v.add('写总结 @明天');
  v.toggle(id(v, '订抗体'));
  const shown = view.buildView(v, { now });
  check(shown.headerDate === '12月2日 周三' && shown.total === 4 && shown.done === 1 && shown.laterCount === 1
    && eq(shown.agenda.map((x) => x.title), ['跑胶', '组会']) && shown.agenda[0].due.text === '进行中 · 09:00–11:00'
    && shown.agenda[1].due.text === '14:00–16:00' && shown.collapsedTitle.text === '现在：跑胶',
  `浮窗：今天的安排、进行中的、收起时的标题：${shown.agenda.map((x) => x.due.text)} / ${shown.collapsedTitle.text}`);
  check(shown.groups.length === 1 && shown.groups[0].category.name === '文章' && shown.groups[0].items[0].due.text === '截止 后天'
    && shown.groups[0].items[0].due.symbol === 'hourglass' && shown.groups[0].items[0].sortable && !shown.agenda[0].sortable
    && shown.finished[0].title === '订抗体', '浮窗：截止的写「截止 后天」；安排不能拖，普通待办可以拖');
  const sched = view.buildView(v, { now, filter: 'schedule' });
  check(sched.days.length === 3 && sched.days[1].title === '明天 · 12月3日 周四' && !sched.agenda, '浮窗：「日程」按天列');
  check(view.buildView(v, { now, filter: 'cat:不存在' }).filter === 'all', '浮窗：筛选的类型被删掉时回到「全部」');
  const late = view.buildView(v, { now: at(12, 2, 12) });
  check(late.collapsedTitle.text === '已过期：跑胶' && late.collapsedTitle.overdue && late.overdueCount === 1, '浮窗：有过期的时收起的标题提醒');
  const dp = view.duePresets(now, '2026-12-03 15:00');
  check(dp[1].checked && dp[1].due === '2026-12-03 15:00' && !dp[0].checked, '浮窗：时间菜单里勾上现在选的那天');

  // ---------------------------------------------------------------- 命令行
  process.stdout.write('命令行\n');
  const cdir = path.join(root, 'cli');
  const run = (...args) => {
    const out = []; const err = [];
    const code = cli.run(['--data-dir', cdir, ...args], (x) => out.push(x), (x) => err.push(x));
    return { code, out: out.join('\n'), err: err.join('\n') };
  };
  const help = run('help');
  check(help.code === 0 && help.out.includes('floattodo add') && run('乱写').code === 2, '命令行：help 有说明，不认识的命令返回 2');
  const a1 = run('add', '跑 Western #实验 @明天 9-12点', '回审稿意见 @周五前 !!');
  check(a1.code === 0 && a1.out.includes('已交给浮窗 2 条') && a1.out.includes('跑 Western  [明天 09:00–12:00] #实验') && /回审稿意见 {2}\[截止 [^\]]+\] !!/.test(a1.out),
    `命令行：add 写法和输入栏一样，交出去以前先说读成了什么：\n${a1.out}`);
  const a2 = run('add', '{"tasks":[{"title":"组会","kind":"plan","date":"2026-12-04","start":"14:00","end":"16:00"}]}');
  const jf = path.join(root, 'tasks.json');
  fs.writeFileSync(jf, '\uFEFF[{"title":"订抗体","kind":"todo","category":"实验"}]');
  const a3 = run('add', '--file', jf);
  const a4 = run('add', '{坏的');
  check(a2.code === 0 && a3.code === 0 && a3.out.includes('订抗体  [不定时间] #实验') && a4.code === 2 && a4.err.includes('看不懂'),
    '命令行：也收 JSON（直接写或 --file，带 BOM 也行）；JSON 写错时说明白');
  const inboxFiles = fs.readdirSync(plan.inboxFolder(cdir)).filter((n) => n.endsWith('.json'));
  const w = new TodoStore(cdir, () => new Date());
  plan.collectInbox(w);
  check(inboxFiles.length === 3 && w.items.length === 4 && fs.readdirSync(plan.inboxFolder(cdir)).length === 0, '命令行：交出去的待办浮窗收得到');
  const listed = run('list');
  const listedJSON = JSON.parse(run('list', '--json').out);
  check(listed.code === 0 && listed.out.includes('跑 Western') && listedJSON.tasks.length === 4
    && listedJSON.tasks.some((x) => x.title === '回审稿意见' && x.kind === 'deadline' && x.urgent === true)
    && listedJSON.tasks.some((x) => x.title === '订抗体' && x.kind === 'todo' && x.category === '实验'), '命令行：list 和 list --json');
  const empty = run('add', '   ');
  check(empty.code === 2, '命令行：空的不加');

  // ---------------------------------------------------------------- 子项
  process.stdout.write('子项\n');
  {
    let subNow = at(12, 7, 9);
    const sdir = path.join(root, 'sub');
    const st = new TodoStore(sdir, () => subNow);
    const it = (title) => st.items.find((i) => i.title === title);
    const node = (title) => {
      const find = (list) => {
        for (const n of list) {
          if (n.title === title) return n;
          const hit = find(n.children);
          if (hit) return hit;
        }
        return null;
      };
      for (const i of st.items) { const hit = find(i.children); if (hit) return hit; }
      return null;
    };
    const sid = (title) => (node(title) || it(title)).id;
    const tree = (list) => list.map((n) => (n.done ? '✓' : '') + n.title + (n.children.length ? `(${tree(n.children)})` : '')).join(',');
    const names = () => st.items.map((i) => (i.done ? '✓' : '') + i.title);
    const prog = (title) => store.SubTree.leafProgress(it(title).children);

    // 加子项、层级
    st.add('订实验用品 #实验');
    st.add('回邮件');
    const parent = it('订实验用品').id;
    st.addSubItem('抗体', parent);
    st.addSubItem('枪头', parent);
    st.addSubItem('β-actin', sid('抗体'));
    st.addSubItem('HRP 二抗', sid('抗体'));
    st.addSubItem('  离心管\n10 ml ', parent);
    check(tree(it('订实验用品').children) === '抗体(β-actin,HRP 二抗),枪头,离心管 10 ml',
      `子项：加在待办和子项下面，标题去掉首尾空格、换行变空格：${tree(it('订实验用品').children)}`);
    check(st.addSubItem('   ', parent) === null && st.addSubItem('x', 'NOPE') === null, '子项：空标题、找不到上一级时不加');
    check(st.level(parent) === 1 && st.level(sid('抗体')) === 2 && st.level(sid('β-actin')) === 3
      && !st.canAddChild(sid('β-actin')) && st.addSubItem('太深', sid('β-actin')) === null, '子项：连同待办最多三级，第三级下面不能再加');
    st.addSubItem('备用', parent, sid('抗体'));
    check(tree(it('订实验用品').children) === '抗体(β-actin,HRP 二抗),备用,枪头,离心管 10 ml', '子项：可以接在某一项后面加');
    st.deleteSub(sid('备用'));
    check(st.parentID(sid('β-actin')) === sid('抗体') && st.parentID(sid('抗体')) === parent && st.subChildren(sid('抗体')).length === 2,
      '子项：找得到上一级和下一级');
    check(eq(prog('订实验用品'), { done: 0, total: 4 }), '子项：进度只数最末一级（β-actin、HRP 二抗、枪头、离心管）');

    // 勾选：下面跟着变，上面跟着重新算
    st.toggleSub(sid('β-actin'));
    check(node('β-actin').done && !node('抗体').done, '勾选：勾一个子项，上一级还没做完');
    st.toggleSub(sid('HRP 二抗'));
    check(node('抗体').done && !it('订实验用品').done && prog('订实验用品').done === 2, '勾选：子项都勾完了，上一级自动勾上（待办本身还有没做完的）');
    st.toggleSub(sid('抗体'));
    check(!node('抗体').done && !node('β-actin').done && !node('HRP 二抗').done, '勾选：取消一项，它下面的也都恢复成没做完');
    st.toggleSub(sid('抗体'));
    check(node('β-actin').done && node('HRP 二抗').done, '勾选：勾上一项，它下面的都勾上');
    st.toggleSub(sid('枪头'));
    st.toggleSub(sid('离心管 10 ml'));
    check(it('订实验用品').done && it('订实验用品').doneAt === subNow && eq(names(), ['回邮件', '✓订实验用品']),
      '勾选：子项全部做完，待办自动勾上，排到已完成里');
    st.toggleSub(sid('枪头'));
    check(!it('订实验用品').done && it('订实验用品').doneAt === null && eq(names(), ['回邮件', '订实验用品']), '勾选：已完成的待办里取消一个子项，待办回到没做完');
    st.toggle(parent);
    check(it('订实验用品').done && prog('订实验用品').done === 4, '勾选：直接勾待办，子项全部勾上');
    st.toggle(parent);
    check(!it('订实验用品').done && prog('订实验用品').done === 0, '勾选：取消勾选待办，子项都恢复成没做完');
    st.toggle(parent);
    st.addSubItem('冻存盒', parent);
    check(!it('订实验用品').done && eq(prog('订实验用品'), { done: 4, total: 5 }), '勾选：给已完成的待办加一个子项，待办回到没做完');
    st.deleteSub(sid('冻存盒'));
    check(it('订实验用品').done, '勾选：删掉唯一没做完的子项，待办算做完了');
    st.toggle(parent);

    // 排序、层级调整、改名、删除
    st.moveSub(sid('枪头'), -1);
    check(tree(it('订实验用品').children) === '枪头,抗体(β-actin,HRP 二抗),离心管 10 ml', '调整：上移');
    st.moveSub(sid('枪头'), -1);
    check(tree(it('订实验用品').children) === '枪头,抗体(β-actin,HRP 二抗),离心管 10 ml', '调整：已经在最上面就不动');
    st.moveSub(sid('枪头'), 1);
    check(st.indentSub(sid('离心管 10 ml')) && tree(it('订实验用品').children) === '抗体(β-actin,HRP 二抗),枪头(离心管 10 ml)',
      `调整：降一级，放到紧挨着的上一项的子项最后：${tree(it('订实验用品').children)}`);
    check(!st.indentSub(sid('β-actin')), '调整：第三级不能再降');
    st.addSubItem('耗材', parent);
    check(st.indentSub(sid('耗材')) && tree(it('订实验用品').children) === '抗体(β-actin,HRP 二抗),枪头(离心管 10 ml,耗材)', '调整：降一级时排在上一项已有子项的后面');
    st.outdentSub(sid('耗材'));
    st.moveSub(sid('抗体'), 1);
    check(!st.indentSub(sid('抗体')) && tree(it('订实验用品').children).startsWith('枪头(离心管 10 ml),抗体('), '调整：带着子项的放不下（会超过三级）就不动');
    st.moveSub(sid('抗体'), -1);
    check(st.outdentSub(sid('离心管 10 ml')) && tree(it('订实验用品').children) === '抗体(β-actin,HRP 二抗),枪头,离心管 10 ml,耗材',
      `调整：升一级，放在原来上一级的后面：${tree(it('订实验用品').children)}`);
    check(!st.outdentSub(sid('抗体')), '调整：第二级不能再升');
    st.renameSub(sid('离心管 10 ml'), '  离心管  ');
    check(!!node('离心管'), '改名：去掉首尾空格');
    st.renameSub(sid('耗材'), '  ');
    check(!node('耗材'), '改名：改成空白等于删除');
    st.setFolded(sid('抗体'), true);
    st.setFolded(parent, true);
    check(node('抗体').folded && it('订实验用品').folded, '收起：待办和子项都可以收起');

    // 存文件、读回来（和 Mac 版的文件一样）
    const reloaded = new TodoStore(sdir, () => subNow);
    const back = reloaded.items.find((i) => i.title === '订实验用品');
    check(back && eq(back.children, it('订实验用品').children) && back.folded, '存文件：子项、收起状态都存下来，读回来一样');
    const raw = fs.readFileSync(st.fileURL, 'utf8');
    const otherJSON = JSON.stringify(store.encodeItem(it('回邮件')));
    check(raw.includes('"children"') && !otherJSON.includes('children') && !otherJSON.includes('folded'), '存文件：没有子项的待办不多写字段');
    const fileItem = JSON.parse(raw).items.find((i) => i.title === '订实验用品');
    check(fileItem.folded === true && Object.keys(fileItem.children[0]).sort().join() === 'children,done,folded,id,title'
      && !('folded' in fileItem.children[1]) && !('children' in fileItem.children[1]), '存文件：子项的字段和 Mac 版一样（id、title、done，有才写 children、folded）');
    const odir = path.join(root, 'sub-old');
    fs.mkdirSync(odir, { recursive: true });
    fs.writeFileSync(path.join(odir, 'todos.json'), '{"version":1,"day":"2026-12-07","items":[{"id":"6C8E2C3A-1B9F-4C1E-9D7A-1E2F3A4B5C6D","title":"老的一条","done":false}]}');
    const oldStore = new TodoStore(odir, () => subNow);
    check(oldStore.items.length === 1 && oldStore.items[0].children.length === 0 && !oldStore.items[0].folded, '存文件：以前的清单照常读，没有子项');
    fs.writeFileSync(path.join(odir, 'todos.json'), '{"version":1,"day":"2026-12-07","items":[{"title":"坏子项","children":"不是数组"},{"title":"半坏","children":[{"title":"好的"},{"oops":1},7]}]}');
    const brokenStore = new TodoStore(odir, () => subNow);
    check(eq(brokenStore.items.map((i) => i.title), ['坏子项', '半坏']) && brokenStore.items[0].children.length === 0
      && eq(brokenStore.items[1].children.map((n) => n.title), ['好的']), '存文件：子项写坏了就当没有（或跳过坏的那几个），清单照常读');

    // 每天重复、换一天、历史记录
    st.setFolded(parent, false);
    st.add('每天的检查');
    const daily = it('每天的检查').id;
    st.setDaily(daily, true);
    st.addSubItem('液氮', daily);
    st.addSubItem('培养箱', daily);
    st.toggleSub(sid('液氮'));
    st.toggleSub(sid('培养箱'));
    check(it('每天的检查').done, '每天重复：子项都做完就勾上');
    st.toggle(parent);
    subNow = at(12, 8, 9);
    st.rolloverIfNeeded();
    check(!it('每天的检查').done && prog('每天的检查').done === 0 && !it('订实验用品'), '换一天：每天重复的连子项一起恢复；做完的一次性待办移走');
    const history = fs.readFileSync(st.historyURL, 'utf8');
    check(history.includes('- [x] [实验] 订实验用品\n  - [x] 抗体\n    - [x] β-actin\n'), '历史记录：子项缩进写在待办下面（和 Mac 版一样）');

    // JSON：命令行、inbox、AI 安排交过来的子项
    const json = '{"tasks": ['
      + '{"title": "组会", "kind": "plan", "date": "2026-12-09", "start": "14:00", "children": ["准备幻灯片", {"title": "带数据", "children": ["Western", {"title": "qPCR", "done": true}]}]},'
      + '{"title": "别的写法", "subtasks": [{"title": "一", "subtasks": ["二"]}]},'
      + '{"title": "太深", "children": [{"title": "A", "children": [{"title": "B", "children": [{"title": "C", "children": ["D"]}]}]}]},'
      + '{"text": "带标记的 #实验", "children": ["x"]}'
      + ']}';
    const envelope = plan.decodeEnvelope(json);
    const tk = envelope.tasks;
    check(tk.length === 4 && tk[0].children.length === 2 && eq(tk[0].children[1].children[1], { title: 'qPCR', done: true })
      && tk[1].children[0].children[0].title === '二' && plan.countSteps(tk[0].children) === 4 && tk[3].children.length === 1,
    'JSON：子项可以是一句话或 {title, children}；也认 subtasks；数得出一共几个');
    const added = st.addPlanned(tk, plan.toItemFields);
    check(added.length === 4 && tree(added[0].children) === '准备幻灯片,带数据(Western,✓qPCR)' && !added[0].done,
      `JSON：加进清单，子项的勾选状态保留：${added[0] ? tree(added[0].children) : '-'}`);
    check(added.length === 4 && tree(added[2].children) === 'A(B,C,D)' && added[3].category === 'experiment' && tree(added[3].children) === 'x',
      `JSON：超过三级的不丢，摊平放到第三级；text 写法也能带子项：${added.length === 4 ? tree(added[2].children) : '-'}`);
    const listedTask = plan.fromItem(added[0], null);
    check(listedTask.children.length === 2 && listedTask.children[1].children[1].done === true && !('done' in listedTask.children[0]),
      '命令行 list --json：带上子项，做完的写 done: true');
    const idir = path.join(root, 'sub-inbox');
    plan.dropIntoInbox(envelope, idir);
    const ist = new TodoStore(idir, () => subNow);
    plan.collectInbox(ist);
    check(ist.items.length === 4 && tree(ist.items[0].children) === '准备幻灯片,带数据(Western,✓qPCR)', 'inbox：子项跟着待办一起交给浮窗');

    // 命令行的文字写法：缩进的行是子项
    const text = '订实验用品 #实验 @明天\n  - 抗体\n      β-actin\n      HRP 二抗\n  - 枪头\n回邮件\n\t离心管\n';
    const parsed = cli.parseText(text, st.categories, subNow);
    check(parsed.length === 2 && parsed[0].text === '订实验用品 #实验 @明天' && eq(parsed[0].children.map((c) => c.title), ['抗体', '枪头'])
      && eq(parsed[0].children[0].children.map((c) => c.title), ['β-actin', 'HRP 二抗']) && eq(parsed[1].children.map((c) => c.title), ['离心管']),
    '命令行：往里缩进的行是上一条的子项，行首的「- 」去掉，Tab 也算缩进');
    const flat = cli.parseText('  只有缩进\n- 带横线', st.categories, subNow);
    check(eq(flat.map((t) => t.text), ['只有缩进', '带横线']) && flat.every((t) => !t.children), '命令行：第一行就缩进的当普通待办；顶格写的「- 」也去掉');
    const cdir2 = path.join(root, 'sub-cli');
    const out = [];
    const code = cli.run(['--data-dir', cdir2, 'add', text], (x) => out.push(x), () => {});
    const cst = new TodoStore(cdir2, () => new Date());
    plan.collectInbox(cst);
    const supplies = cst.items.find((i) => i.title === '订实验用品');
    check(code === 0 && out.join('\n').includes('      ☐ β-actin') && supplies && tree(supplies.children) === '抗体(β-actin,HRP 二抗),枪头'
      && supplies.category === 'experiment', `命令行：add 一段缩进的文字，交出去以前列出子项：\n${out.join('\n')}`);
    const lout = [];
    cli.run(['--data-dir', cdir2, 'list'], (x) => lout.push(x), () => {});
    check(lout.some((l) => l.includes('订实验用品') && l.includes('（子项 0/3）')) && lout.includes('        ☐ β-actin'),
      `命令行：list 写出子项和进度：\n${lout.join('\n')}`);

    // 浮窗显示
    const rv = view.buildView(st, { filter: 'all', now: subNow });
    const meeting = [...(rv.agenda || []), ...rv.groups.flatMap((g) => g.items), ...rv.finished].find((r) => r.title === '别的写法');
    check(meeting && eq(meeting.progress, { done: 0, total: 1 }) && meeting.children[0].title === '一' && eq(meeting.children[0].progress, { done: 0, total: 1 })
      && meeting.children[0].children[0].progress === null && meeting.folded === false, '浮窗：每一行带着子项和「几/几」');
  }

  // ---------------------------------------------------------------- 资源监控
  process.stdout.write('资源监control\n'.replace('control', '控'));
  {
    const parser = new system.RemoteStatsParser();
    const first = [
      'cpu  1000 0 500 8000 500 0 0 0 0 0', '@tick 0', 'cpu  1300 0 600 8500 600 0 0 0 0 0', 'ncpu 144',
      'load 111.23 102.84 114.18 138/31193 1137044', 'MemTotal:       1584720808 kB', 'MemAvailable:   845382040 kB',
      'home /home', 'disk 1000000 900000 100000 /', 'disk 4000000 3920000 80000 /home', 'disk 2000 1000 1000 /mnt/my data',
      'gpu 35, 976, 12288', 'gpu [N/A], 100, 200', '@slow',
    ];
    check(first.every((line) => parser.feed(line) === null), '资源：一轮没收齐之前不出结果');
    const stats = parser.feed('@end');
    check(!!stats, '资源：收到结束标记后给出一份数据');
    if (stats) {
      check(Math.abs(stats.cpu - 0.4) < 0.0001, `资源：CPU 占用按两次计数之差算：${stats.cpu}`);
      check(stats.cores === 144 && stats.load === 111.23, '资源：核数和负载读对了');
      check(stats.memoryTotal === 1584720808 * 1024 && stats.memoryUsed === (1584720808 - 845382040) * 1024, '资源：内存 = 总量 − 可用');
      check(eq(stats.disks.map((d) => d.mount), ['/', '/home', '/mnt/my data']) && system.primaryDisk(stats).mount === '/home',
        '资源：磁盘列表读对了，一行里显示主目录所在的盘');
      check(Math.abs(system.diskFraction(system.primaryDisk(stats)) - 0.98) < 0.0001, '资源：磁盘占用和 df 的算法一致');
      check(stats.gpus.length === 2 && stats.gpus[0].utilization === 0.35 && stats.gpus[0].memoryTotal === 12288 * 1048576 && stats.gpus[1].utilization === 0,
        '资源：显卡占用和显存读对了（读不到占用率时按 0）');
    }
    ['@tick 1', 'cpu  1300 0 600 9500 600 0 0 0 0 0', 'MemTotal: 100 kB', 'MemAvailable: 25 kB'].forEach((l) => parser.feed(l));
    const second = parser.feed('@end\r');
    check(!!second && second.cpu === 0 && system.memoryFraction(second) === 0.75 && second.disks.length === 3 && second.gpus.length === 2,
      '资源：没有磁盘数据的那几轮沿用上一次的磁盘和显卡（Windows 的 \\r\\n 换行也认）');
    check(parser.feed('乱七八糟 的 一行') === null && parser.feed('') === null, '资源：看不懂的行直接跳过');

    // 各用户的用量：CPU / 内存 10 秒一报，显卡 30 秒一报，合在一起
    check(parser.feed('@end').consumers === null, '资源：还没报过各用户时，详情里显示「正在统计」');
    ['@tick 2', 'uu alice 63.50 398458880 12', 'uu bob 0.30 1048576 3', 'uu root 0.00 20480 210', 'uu 坏行 x 1 1', '@users',
      'gu alice 40960 180 0,1', 'gu ? 512 - 2', 'gu bob 0 - -', '@slow'].forEach((line) => parser.feed(line));
    const users = parser.feed('@end').consumers || [];
    const alice = users.find((u) => u.name === 'alice');
    check(users.length === 4 && alice && alice.cpu === 63.5 && alice.memory === 398458880 * 1024 && alice.processes === 12
      && alice.gpuMemory === 40960 * 1048576 && eq(alice.gpuCards, [0, 1]) && alice.gpu === 1.8, '资源：各用户的 CPU、内存、显卡读对了，按用户合到一起');
    check(users.some((u) => u.name === '未知用户' && u.gpuMemory === 512 * 1048576 && u.gpu === null && u.cpu === 0),
      '资源：显卡上找不到主人的进程算作「未知用户」，读不到占用率时不瞎写 0%');
    const us = { ...system.emptyStats(), consumers: users };
    check(eq(system.topConsumers(us, 'cpu').map((u) => u.name), ['alice', 'bob']), '资源：按 CPU 排，几乎不占的不列');
    check(eq(system.topConsumers(us, 'memory').map((u) => u.name), ['alice', 'bob', 'root']) && system.topConsumers(us, 'memory', 1).length === 1,
      '资源：按内存排，只列前几个');
    check(eq(system.topConsumers(us, 'gpu').map((u) => u.name), ['alice', '未知用户']), '资源：显卡按显存排');
    ['@tick 3', 'cpu  1400 0 600 9600 600 0 0 0 0 0'].forEach((line) => parser.feed(line));
    check((parser.feed('@end').consumers || []).length === 4, '资源：没报各用户的那几轮沿用上一次的');
    ['@tick 4', '@users'].forEach((line) => parser.feed(line));
    const after = (parser.feed('@end').consumers || []).find((u) => u.name === 'alice');
    check(!!after && after.cpu === 0 && after.gpuMemory > 0, '资源：新一轮各用户的 CPU 换掉旧的，显卡沿用到下次报');
    check(system.REMOTE_SCRIPT.includes('@users') && system.REMOTE_SCRIPT.includes('pmon') && !/\bdu\b/.test(system.REMOTE_SCRIPT)
      && system.REMOTE_SCRIPT.includes('sub(/^.*\\) /'), '资源：服务器脚本统计各用户，不按人算磁盘（反斜杠原样送过去）');

    // 本机各程序
    check(system.programName('/Applications/某某浏览器.app/Contents/Frameworks/X.framework/Helpers/Helper (Renderer).app/Contents/MacOS/Helper') === '某某浏览器'
      && system.programName('/usr/libexec/abcd') === 'abcd' && system.programName('chrome#12') === 'chrome' && system.programName('C:\\x\\Code.exe') === 'Code',
    '资源：应用里的辅助进程算到应用头上；Windows 的进程名去掉编号');
    const psRows = system.parsePS('  1   0.0  1234 /sbin/launchd\n123 12.5 2048 /Applications/A B.app/Contents/MacOS/A B\n坏 行\n');
    check(psRows.length === 2 && psRows[1].pid === 123 && psRows[1].cpu === 12.5 && psRows[1].file === '/Applications/A B.app/Contents/MacOS/A B',
      '资源：ps 的输出读对了（路径里可以有空格）');
    const fromPS = system.programsFromPS('1 50.0 1000 /Applications/A.app/Contents/MacOS/A\n2 25.0 3000 /Applications/A.app/Contents/Helper.app/x\n3 1 1 /bin/ps\n');
    check(fromPS.length === 1 && fromPS[0].name === 'A' && fromPS[0].cpu === 0.75 && fromPS[0].memory === 4000 * 1024 && fromPS[0].processes === 2,
      '资源：同一个应用的多个进程算在一起，临时开的 ps 不算');

    // Windows 的性能计数
    const cp = new system.CounterParser();
    const luid = 'luid_0x00000000_0x0000D1E3_phys_0';
    const feedAll = (lines) => { let r = null; for (const l of lines) r = cp.feed(l) || r; return r; };
    const counted = feedAll([`g\tpid_100_${luid}_eng_0_engtype_3D\t30`, `g\tpid_200_${luid}_eng_0_engtype_3D\t12.5`,
      `g\tpid_200_${luid}_eng_3_engtype_VideoDecode\t40`, `m\t${luid}\t1073741824\t0`, 'g\t乱写的\t5', '@end\r']);
    check(counted && counted.gpus.length === 1 && counted.gpus[0].utilization === 0.425 && counted.gpus[0].memoryUsed === 1073741824 && counted.programs === null,
      '资源：Windows 的 GPU 占用 = 最忙的那个引擎（各进程加起来），显存读对了；没读各程序时不给');
    const withPrograms = feedAll([`g\tpid_100_${luid}_eng_0_engtype_3D\t30`, `g\tpid_200_${luid}_eng_3_engtype_VideoDecode\t40`,
      `g\tpid_200_${luid}_eng_0_engtype_3D\t12.5`, '@programs', 'p\t100\tchrome\t150\t500000000\t1000\t0', 'p\t101\tchrome#1\t50\t300000000\t0\t2000',
      'p\t200\tvlc\t20\t100000000\t5000000\t0', 'p\t0\t_Total\t800\t0\t0\t0', 'p\t坏\t行', '@end']);
    const chrome = withPrograms && (withPrograms.programs || []).find((p) => p.name === 'chrome');
    const vlc = withPrograms && (withPrograms.programs || []).find((p) => p.name === 'vlc');
    check(withPrograms && withPrograms.programs.length === 2 && chrome && chrome.cpu === 2 && chrome.memory === 800000000 && chrome.processes === 2
      && chrome.diskRead === 1000 && chrome.diskWrite === 2000 && chrome.gpu === 0.3 && vlc && vlc.gpu === 0.4,
    '资源：Windows 的各程序：同名进程合在一起，CPU 按核数，GPU 取它最忙的那个引擎');
    const ps1 = system.countersScript(4242, true);
    check(ps1.includes('$parent = 4242') && ps1.includes('$programs = $true') && ps1.includes('"g`t"') && ps1.includes('Win32_PerfFormattedData_PerfProc_Process')
      && system.countersScript(1, false).includes('$programs = $false') && !/Set-|Remove-|New-Item|Out-File|>\s*\S/.test(ps1.replace(/2>\$null/g, '')),
    '资源：Windows 的小助手只读计数（类名不随系统语言变）');

    // 本机读数
    const sampler = new system.LocalSampler();
    const a = sampler.sample();
    let b = a;
    for (let i = 0; i < 16 && b.cpu == null; i += 1) {
      await new Promise((resolve) => setTimeout(resolve, 250));
      b = sampler.sample();
    }
    check(a.cpu == null && b.cpu != null && b.cpu >= 0 && b.cpu <= 1, `资源：本机 CPU 第二次采样起有读数，且在 0–100% 之间（${b.cpu}）`);
    const memory = system.memoryFraction(b);
    check(memory > 0.02 && memory <= 1 && b.memoryTotal === os.totalmem(), '资源：本机内存读数合理');
    const localDisk = system.primaryDisk(b);
    check(!!localDisk && system.diskTotal(localDisk) > 1e9 && system.diskFraction(localDisk) > 0 && system.diskFraction(localDisk) < 1,
      `资源：本机磁盘读数合理（${localDisk ? localDisk.mount : '没读到'}）`);
    check(b.cores > 0 && (process.platform === 'win32' ? b.load == null : b.load != null), '资源：本机核数读到了（Windows 没有「负载」这个数，就不显示）');

    // 主机名检查、报错翻译、数字格式
    check(system.isValidHost('lab-1') && system.isValidHost('me@gpu.example.org') && !system.isValidHost('-oProxyCommand=x')
      && !system.isValidHost('a b') && !system.isValidHost('a;rm') && !system.isValidHost('') && !system.isValidHost('a&b'),
    '资源：主机名里不允许空格、分号，也不能以 - 开头');
    check(system.describeSSHError('Permission denied (publickey).').includes('免密')
      && system.describeSSHError('ssh: connect to host x port 22: No route to host').includes('网络不通')
      && system.describeSSHError('ssh: connect to host x port 22: Connection timed out').includes('超时')
      && system.describeSSHError('ssh: Could not resolve hostname x: 不知道这样的主机。').includes('找不到')
      && system.describeSSHError('') === '连接断开，稍后重试', '资源：连接失败时给出看得懂的原因');
    check(mview.byteText(12 * 1073741824) === '12 GB' && mview.byteText(1622754107392) === '1.5 TB' && mview.byteText(494380000000, 1000) === '494 GB'
      && mview.percent(0.976) === '98%' && mview.percent(null) === '—' && mview.percent(0.972, true) === '98%' && mview.percent(0.98, true) === '98%',
    '资源：容量和百分比的写法');
    const args = system.sshArguments('lab-1');
    check(args.includes('BatchMode=yes') && args.includes('ControlPath=none') && args[args.length - 2] === 'lab-1' && args[args.length - 3] === '--',
      '资源：ssh 不弹密码询问、不碰你已有的共享连接，主机名放在 -- 后面');
    check(system.REMOTE_SCRIPT.includes('/proc/stat') && !system.REMOTE_SCRIPT.includes('\r') && !/\brm\b|>\s*[\/~$\w]|\btee\b/.test(system.REMOTE_SCRIPT.replace(/'[^']*'/g, "''").replace(/2?>\s*\/dev\/null/g, '')),
      '资源：送到服务器上的脚本只读、不写文件，换行是 Linux 的');

    // 服务器列表文件
    const sdir = path.join(root, 'servers');
    check(system.loadServers(sdir).length === 0 && fs.existsSync(system.serversFile(sdir)), '资源：第一次运行时生成一份空的服务器列表（不带任何人的服务器）');
    const guide = fs.readFileSync(system.serversGuideFile(sdir), 'utf8');
    check(guide.includes('servers.json') && guide.includes('"host"') && guide.includes('OpenSSH'), '资源：同时放一份怎么填服务器列表的说明');
    let example = null;
    try { example = JSON.parse(guide.slice(guide.indexOf('['), guide.indexOf(']') + 1)); } catch { example = null; }
    check(Array.isArray(example) && example.length === 2 && example.every((x) => system.isValidHost(x.host)), '资源：说明里的例子本身是能用的格式');
    fs.writeFileSync(system.serversFile(sdir), '\uFEFF[{"name":"甲","host":"a.example"},{"name":"坏的","host":"-oX=y"},{"name":"","host":"b"},{"host":"c"}]');
    check(eq(system.loadServers(sdir), [{ name: '甲', host: 'a.example' }]), '资源：列表里写得不对的条目会被跳过（记事本存的带 BOM 的文件也认）');
    fs.writeFileSync(system.serversFile(sdir), '不是 JSON');
    check(system.loadServers(sdir).length === 0 && fs.readFileSync(system.serversFile(sdir), 'utf8') === '不是 JSON', '资源：列表文件写坏了就先不连服务器，也不覆盖你的文件');

    // 用假的 ssh 走一遍连接（不连任何地方）
    const fake = path.join(__dirname, 'fake-ssh.js');
    const fakeCommand = (mode) => ({ file: process.execPath, args: () => [fake, mode], env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' } });
    const watch = (mode, wait) => new Promise((resolve) => {
      const seen = [];
      const link = new system.RemoteLink({ name: '假的', host: 'fake-host' }, { command: fakeCommand(mode), retryDelay: 60000 });
      link.onChange = (state, stats) => seen.push({ state: state.state, reason: state.reason, stats });
      link.start();
      setTimeout(() => { link.stop(); resolve(seen); }, wait);
    });
    const ok = await watch('ok', 2600);
    const online = ok.filter((x) => x.state === 'online');
    check(ok[0] && ok[0].state === 'connecting' && online.length >= 1 && Math.abs(online[0].stats.cpu - 0.4) < 0.001
      && system.primaryDisk(online[0].stats).mount === '/home' && online[0].stats.gpus.length === 1,
    `资源：连上服务器后每一轮都给出数据（${ok.map((x) => x.state).join('→')}）`);
    const denied = await watch('denied', 1500);
    check(denied.some((x) => x.state === 'offline' && x.reason.includes('免密')), `资源：登录被拒绝时说明白（${denied.map((x) => x.reason).filter(Boolean).join('、')}）`);
    const once = await watch('once', 3000);
    check(once.filter((x) => x.state === 'online').length >= 2 && !once.some((x) => x.state === 'offline'),
      '资源：服务器上的脚本正常跑完退出时，马上接着连，不算掉线');
    const missing = await new Promise((resolve) => {
      const link = new system.RemoteLink({ name: '假的', host: 'fake-host' }, { command: { file: path.join(root, '没有这个程序.exe'), args: () => [] } });
      let last = null;
      link.onChange = (state) => { last = state; };
      link.start();
      setTimeout(() => { link.stop(); resolve(last); }, 800);
    });
    check(missing && missing.state === 'offline' && missing.reason.includes('找不到 ssh'), '资源：电脑上没有 ssh 时说明白');
    const bad = new system.RemoteLink({ name: 'x', host: '-oProxyCommand=calc' });
    let badState = null;
    bad.onChange = (state) => { badState = state; };
    bad.start();
    bad.stop();
    check(badState && badState.reason === '主机名写得不对' && !bad.child, '资源：主机名写得不对的根本不去连');

    // 整理成浮窗上的样子
    const now = Date.now();
    const machines = system.demoMachines(now);
    machines[3].updated = now - 25000;
    const sec = mview.systemSection(machines, now, { localBase: 1024 });
    const row = (id) => sec.rows.find((r) => r.id === id);
    check(sec.title === '资源监控' && sec.rows.length === 5, '资源：一台机器一行');
    check(eq(row('local').gauges.map((g) => g.text), ['23%', '31%', '69%', '61%']) && eq(row('local').gauges.map((g) => g.res), ['cpu', 'gpu', 'memory', 'disk'])
      && row('local').gauges[3].label === '磁盘', '资源：本机一行 CPU、GPU、内存、磁盘四个数');
    check(eq(row('b').gauges.map((g) => g.res), ['cpu', 'memory', 'disk']) && row('c').gpu && !row('c').gauges.some((g) => g.res === 'gpu'),
      '资源：服务器三个数，显卡单独一行');
    check(row('b').gauges[2].label === '/home' && row('b').gauges[2].level === 'red' && row('b').gauges[0].level === 'orange',
      '资源：服务器显示主目录所在的盘；占用越高颜色越警示');
    check(row('c').stale && row('c').details.cpu[0].text.includes('秒前') && row('c').details.gpu[0].text.includes('秒前')
      && row('c').gpu === 'GPU 35% · 显存 3 GB / 12 GB', '资源：服务器的数据超过 20 秒没更新就变灰；有显卡的多一行');
    check(row('d').note === '连不上：连接超时' && !row('d').gauges, '资源：连不上时写原因');
    check(row('b').details.disk.filter((d) => d.disk).map((d) => d.disk).join(',') === '/home,/data,/', '资源：详情里主目录的盘排第一，其余按占用从高到低');
    check(!row('b').details.disk.some((d) => d.entry || d.caption) && row('b').details.gpu === null, '资源：服务器的磁盘只看容量，不按人算；没有显卡就没有显卡详情');
    const lineText = (lines) => lines.filter((d) => d.entry).map((d) => [d.entry, d.secondary, d.primary].join('|'));
    check(eq(lineText(row('b').details.cpu), ['alice|64 核|45%', 'bob|32 核|22%', 'carol|12 核|8.3%', 'root|0.6 核|0.4%'])
      && row('b').details.cpu.some((d) => d.caption === '占得最多的用户'), '资源：服务器 CPU 详情列出各用户（用了几个核、占整台的百分之几）');
    check(eq(lineText(row('c').details.gpu), ['dave|35% · 卡 0|3 GB']) && row('c').details.gpu.some((d) => d.caption === '在用显卡的用户'),
      '资源：服务器显卡详情列出各用户的显存、占用和卡号');
    check(eq(lineText(row('local').details.gpu), ['桌面窗口管理器||14%', '浏览器||12%', '照片||4.0%', '浮窗待办||0.3%'])
      && row('local').details.gpu[0].text === 'GPU 31% · 占用显存 2.4 GB', '资源：本机 GPU 详情列出各程序');
    check(eq(lineText(row('local').details.memory).slice(0, 2), ['浏览器|19%|3 GB', '桌面窗口管理器|5.0%|820 MB']), '资源：本机内存详情列出各程序');
    check(eq(lineText(row('local').details.disk), ['照片|读 8.4 MB/s|写 0', '浏览器|读 1.2 MB/s|写 300 KB/s']), '资源：本机磁盘详情列出在读写的程序');
    const waiting = mview.machineRow({ ...machines[2], stats: { ...machines[2].stats, consumers: null } }, now, 1024);
    check(waiting.details.cpu.some((d) => d.text === '正在统计各用户…') && eq(lineText(waiting.details.cpu), []), '资源：各用户还没统计出来时说一声');
    const idle = mview.machineRow({ ...machines[0], stats: { ...machines[0].stats, consumers: [] } }, now, 1024);
    check(idle.details.cpu.some((d) => d.text === '没有程序明显占用 CPU' && d.quiet), '资源：没有程序占用时也说一声');
    check(mview.shareText(0.0004) === '<0.1%' && mview.shareText(0.0834) === '8.3%' && mview.shareText(0.45) === '45%' && mview.coresText(0.05) === '<0.1 核'
      && mview.coresText(1.26) === '1.3 核' && mview.coresText(64.2) === '64 核' && mview.rateText(0) === '0' && mview.rateText(1200000) === '1.2 MB/s' && mview.rateText(300000) === '300 KB/s' && mview.rateText(3e9) === '3 GB/s',
    '资源：详情里的数字写法');
    const folded = mview.systemSection(machines, now, { folded: true });
    check(folded.rows.length === 0 && folded.title === '资源监控 · CPU 23% · GPU 31% · 内存 69% · 磁盘 61%', '资源：折叠时把本机的几个数写在标题上');

    // 监控器：Windows 的小助手（换成假的）和 ps
    const fakeCounters = path.join(__dirname, 'fake-counters.js');
    const counters = new system.WinCounters({
      spawnHelper: (script) => spawn(process.execPath, [fakeCounters].concat(script.includes('$programs = $true') ? ['programs'] : []),
        { stdio: ['ignore', 'pipe', 'ignore'], env: { ...process.env, ELECTRON_RUN_AS_NODE: '1' } }),
    });
    const mon = new system.SystemMonitor({ enabled: true, interval: 200, counters });
    const localStats = () => mon.machines.find((m) => m.id === 'local').stats;
    await sleep(900);
    check(localStats().gpus.length === 2 && system.gpuFraction(localStats()) === 0.425 && localStats().consumers === null,
      '资源：Windows 本机读到 GPU（各程序没点开时不统计）');
    mon.setShowsPrograms(true);
    await sleep(900);
    check((localStats().consumers || []).some((p) => p.name === 'chrome' && p.cpu === 2), '资源：点开本机详情后读到各程序');
    mon.setShowsPrograms(false);
    await sleep(500);
    check(localStats().consumers === null && !counters.programs, '资源：收起后不再统计各程序');
    mon.stop();
    check(!counters.child, '资源：关掉监控时小助手也关掉');
    if (process.platform !== 'win32') {
      const psMon = new system.SystemMonitor({ enabled: true, interval: 300 });
      psMon.setShowsPrograms(true);
      await sleep(1500);
      const list = psMon.machines.find((m) => m.id === 'local').stats.consumers || [];
      check(list.length > 5 && list.every((p) => p.cpu >= 0 && p.memory >= 0 && p.processes > 0), `资源：Mac 上开发时用 ps 读到各程序（${list.length} 个）`);
      psMon.stop();
    }
  }

  // ---------------------------------------------------------------- AI 对话
  process.stdout.write('AI 对话\n');
  {
    const t0 = 1800000000000;
    const at = (s) => t0 + s * 1000;
    const snap = (id, phase, since = null, { outcome = 'completed', tool = 'claude', app = 'app.a' } = {}) =>
      ({ id, tool, title: 'T-' + id, phase, since: since == null ? null : at(since), detail: null, outcome, app });
    const t = new aiscan.AITracker();
    let fresh = t.update([snap('a', 'running', -100), snap('b', 'idle', -50)], t0);
    check(fresh.length === 0 && eq(t.rows(t0).map((r) => r.id), ['a', 'b']), 'AI：刚启动时只记录现状，不提醒');
    fresh = t.update([snap('a', 'idle', 2), snap('b', 'idle', -50)], at(2));
    check(eq(fresh.map((x) => x.sessionID), ['a']) && fresh[0].kind === 'finished', 'AI：进行中 → 结束，产生一条「已结束」提醒');
    const rows = t.rows(at(2));
    check(rows[0].id === 'a' && rows[0].alert === 'finished' && rows[rows.length - 1].alert === null, 'AI：没看过的提醒排在最前面');
    check(t.acknowledge('a') && t.rows(at(3)).every((r) => !r.alert), 'AI：点过以后不再高亮');
    check(t.rows(at(3)).some((r) => r.id === 'a'), 'AI：看过的对话还会在列表里留一会儿');
    check(!t.rows(at(3) + aiscan.RECENT_WINDOW + 60000).some((r) => r.id === 'a'), 'AI：结束半小时后从列表里退出');
    t.update([snap('a', 'running', 10)], at(10));
    fresh = t.update([snap('a', 'idle', 13)], at(13));
    check(fresh.length === 0, 'AI：几秒钟就结束的一轮不提醒');
    t.update([snap('a', 'running', 20)], at(20));
    fresh = t.update([snap('a', 'needsInput', 22)], at(22));
    check(fresh[0] && fresh[0].kind === 'needsInput', 'AI：卡住等你确认时提醒');
    fresh = t.update([snap('a', 'running', 24)], at(24));
    check(fresh.length === 0 && t.alerts.size === 0, 'AI：你处理完、它继续干活后，提醒自动消失');
    fresh = t.update([snap('a', 'idle', 60)], at(60));
    check(fresh[0] && fresh[0].kind === 'finished' && fresh[0].duration >= 39000, 'AI：整轮结束后提醒，并记下这一轮跑了多久');
    t.update([snap('a', 'running', 100), snap('c', 'running', 100), snap('d', 'running', 100)], at(100));
    fresh = t.update([snap('a', 'idle', 200, { outcome: 'userStopped' }), snap('c', 'idle', 200, { outcome: 'interrupted' }), snap('d', 'idle', 200, { outcome: 'stalled' })], at(200));
    check(eq(fresh.map((x) => x.sessionID), ['c']) && fresh[0].kind === 'interrupted', 'AI：自己点停止的不提醒，出错中断的提醒');
    t.update([snap('e', 'running', 300)], at(300));
    check(t.update([], at(320)).length === 0, 'AI：对话所在的应用被关掉时不误报「已结束」');
    const u = new aiscan.AITracker();
    u.update([snap('x', 'running', 0, { app: 'claude' }), snap('y', 'running', 0, { tool: 'codex', app: 'codex' })], t0);
    u.update([snap('x', 'idle', 30, { app: 'claude' }), snap('y', 'idle', 30, { tool: 'codex', app: 'codex' })], at(30));
    check(u.alerts.size === 2 && u.acknowledgeAll('claude') && eq([...u.alerts.keys()], ['y']), 'AI：切到某个应用后，只把它自己的提醒标为已看');
    check(u.rows(at(31)).length <= aiscan.MAX_ROWS, 'AI：列表行数有上限');
    check(aiscan.sqlDate('2026-12-03 02:32:18.586287+00:00') === aiscan.isoDate('2026-12-03T02:32:18Z')
      && aiscan.sqlDate('2026-12-02 16:44:21.04791+00:00') === aiscan.isoDate('2026-12-02T16:44:21Z')
      && aiscan.sqlDate('2026-12-02 20:00:00-06:00') === aiscan.isoDate('2026-12-03T02:00:00Z')
      && aiscan.sqlDate('乱写') === null && aiscan.sqlDate('0001-01-01 00:00:00+00:00') === null, 'AI：Antigravity 的时间格式能读对，占位时间当作没有');

    // Claude
    const home = path.join(root, 'ai-claude');
    const sessions = path.join(home, '.claude', 'sessions');
    const project = path.join(home, '.claude', 'projects', 'C--demo');
    fs.mkdirSync(sessions, { recursive: true });
    fs.mkdirSync(project, { recursive: true });
    const nowMs = Date.now();
    const write = (name, fields) => fs.writeFileSync(path.join(sessions, name), JSON.stringify(fields));
    const me = process.pid;
    write(`${me}.json`, { pid: me, sessionId: 's-live', cwd: 'C:\\Users\\x\\demo', name: '模拟对话', status: 'busy', statusUpdatedAt: nowMs - 90000, entrypoint: 'claude-desktop' });
    write('99999999.json', { pid: 99999999, sessionId: 's-dead', name: '进程已经没了', status: 'busy', statusUpdatedAt: nowMs });
    write('spare.json', { pid: me, sessionId: 's-spare', name: '备用', status: 'idle', spare: true, statusUpdatedAt: nowMs });
    fs.writeFileSync(path.join(sessions, 'broken.json'), '不是 JSON');
    fs.writeFileSync(path.join(project, 's-live.jsonl'), [
      '{"type":"user","message":{"role":"user","content":"hi"}}',
      '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"x"},{"type":"tool_use","name":"Bash","input":{}}]}}',
      '{"type":"last-prompt","lastPrompt":"x"}',
    ].join('\r\n') + '\r\n');
    const scanner = new aiscan.AIScanner({ home, scratch: path.join(root, 'scratch') });
    let found = scanner.scan(nowMs);
    check(eq(found.map((x) => x.id), ['claude:s-live']), `AI·Claude：只列出进程还在的对话，跳过备用进程和坏文件：${found.map((x) => x.id)}`);
    check(found[0] && found[0].phase === 'running' && found[0].title === '模拟对话' && found[0].app === 'claude', 'AI·Claude：读到标题、进行中状态和所属应用');
    check(found[0] && found[0].detail === '运行命令', `AI·Claude：进展提示取自最后一步用的工具：${found[0] && found[0].detail}`);
    check(found[0] && Math.abs(found[0].since - (nowMs - 90000)) < 1000, 'AI·Claude：读到这一轮是什么时候开始的');
    write(`${me}.json`, { pid: me, sessionId: 's-live', cwd: 'C:\\Users\\x\\demo', status: 'busy', waitingFor: 'dialog open', statusUpdatedAt: nowMs, entrypoint: 'cli' });
    found = scanner.scan(nowMs);
    check(found[0] && found[0].phase === 'needsInput' && found[0].app === null && found[0].title === 'demo', 'AI·Claude：干到一半弹出确认框时显示「等你处理」；没有标题时用文件夹名（Windows 路径也认）');
    write(`${me}.json`, { pid: me, sessionId: 's-live', name: '模拟对话', status: 'idle', statusUpdatedAt: nowMs });
    found = scanner.scan(nowMs);
    check(found[0] && found[0].phase === 'idle' && found[0].detail === null, 'AI·Claude：状态变成空闲后识别为已结束');
    check(!aiscan.AIScanner.isAvailable({ home: path.join(root, 'nobody') }) && aiscan.AIScanner.isAvailable({ home })
      && aiscan.AIScanner.isAvailable({ home: path.join(root, 'nobody'), env: { CLAUDE_CONFIG_DIR: path.join(home, '.claude') } }),
    'AI：这台电脑上没有任何记录时整栏不出现；Claude 的文件夹改过位置（CLAUDE_CONFIG_DIR）也找得到');

    // Codex
    {
      const chome = path.join(root, 'ai-codex');
      const day = path.join(chome, '.codex', 'sessions', aiscan.dayPath(nowMs));
      fs.mkdirSync(day, { recursive: true });
      const main = '01a23854-8dbc-7e43-9a58-ae647468bdb3';
      const sub = '01a23858-a90d-7162-9b68-36da470085d7';
      const late = '01a23860-0000-7000-8000-000000000001';
      const file = (id) => path.join(day, `rollout-2026-12-02T13-56-35-${id}.jsonl`);
      const append = (f, text) => fs.appendFileSync(f, text);
      const line = (ordinal, type, payload, time = '2026-12-02T20:16:22.027Z') => `{"timestamp":"${time}","ordinal":${ordinal},"type":"${type}","payload":${payload}}\n`;
      const meta = (id, source, thread) => line(0, 'session_meta', `{"id":"${id}","timestamp":"2026-12-02T19:56:35.134Z","cwd":"C:\\\\Users\\\\x\\\\Documents\\\\Codex\\\\demo-folder","originator":"Codex Desktop","cli_version":"0.1","source":${source},"thread_source":"${thread}","base_instructions":{"text":"…"}}`);
      append(file(main), meta(main, '"vscode"', 'user')
        + line(1, 'event_msg', '{"type":"task_complete","turn_id":"t0","last_agent_message":"x"}', '2026-12-02T20:00:00.000Z')
        + line(2, 'event_msg', '{"type":"task_started","turn_id":"t1"}')
        + line(3, 'response_item', '{"type":"reasoning","id":"r"}')
        + line(4, 'response_item', '{"type":"function_call","status":"completed","name":"js","arguments":"{}"}')
        + line(5, 'response_item', '{"type":"function_call_output","id":"o","output":"\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"task_complete\\""}')
        + line(6, 'response_item', '{"type":"custom_tool_call","status":"completed","name":"apply_patch"}'));
      append(file(sub), meta(sub, '{"subagent":{"other":"guardian"}}', 'guardian_review') + line(1, 'event_msg', '{"type":"task_started","turn_id":"t1"}'));
      const index = path.join(chome, '.codex', 'session_index.jsonl');
      append(index, `{"id":"${main}","thread_name":"旧名字","updated_at":"2026-12-02T19:56:37Z"}\n{"id":"${main}","thread_name":"模拟的 Codex 对话","updated_at":"2026-12-02T19:57:00Z"}\n`);
      const cs = new aiscan.AIScanner({ home: chome, scratch: path.join(root, 'scratch') });
      found = cs.scan(nowMs);
      check(eq(found.map((x) => x.id), ['codex:' + main]), `AI·Codex：只列出你自己的对话，不列自动审查的子任务：${found.map((x) => x.id)}`);
      check(found[0] && found[0].phase === 'running' && found[0].title === '模拟的 Codex 对话' && found[0].detail === '第 2 步',
        `AI·Codex：一轮开始后显示进行中、标题和步数：${found[0] && found[0].detail}`);
      check(found[0] && found[0].since === aiscan.isoDate('2026-12-02T20:16:22.027Z') && found[0].app === 'codex', 'AI·Codex：读到这一轮的开始时间和所属应用');
      append(file(main), '{"timestamp":"2026-12-02T20:18:40.395Z","ordinal":7,"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1"}}');
      found = cs.scan(nowMs);
      check(found[0] && found[0].phase === 'running', 'AI·Codex：结束标记只写了半行时先不下结论');
      append(file(main), '\n');
      found = cs.scan(nowMs);
      check(found[0] && found[0].phase === 'idle' && found[0].outcome === 'completed' && found[0].since === aiscan.isoDate('2026-12-02T20:18:40.395Z'), 'AI·Codex：写入结束标记后识别为已结束');
      append(file(main), line(8, 'event_msg', '{"type":"task_started","turn_id":"t2"}') + line(9, 'event_msg', '{"type":"turn_aborted","root_turn_id":"t2","turn_id":"t2","reason":"interrupted"}'));
      found = cs.scan(nowMs);
      check(found[0] && found[0].phase === 'idle' && found[0].outcome === 'userStopped', 'AI·Codex：你点了停止的一轮记为「自己停的」');
      fs.writeFileSync(index, '');
      append(file(late), meta(late, '"vscode"', 'user') + line(1, 'event_msg', '{"type":"task_started","turn_id":"t1"}'));
      found = cs.scan(nowMs).sort((x, y) => (x.id < y.id ? -1 : 1));
      check(found.length === 2 && found[1].phase === 'running' && found[1].title === 'demo-folder', `AI·Codex：运行期间新建的对话也能发现；没有名字时用文件夹名：${found.map((x) => x.title)}`);
      check(cs.scan(nowMs + aiscan.STALL_AFTER + 60000).every((x) => x.phase === 'idle'), 'AI·Codex：进行中却几小时没动静的对话不再算进行中');
    }

    // Antigravity
    {
      const { DatabaseSync } = require('node:sqlite');
      const stampText = (offset) => new Date(nowMs + offset * 1000).toISOString().replace('T', ' ').replace(/\.\d+Z$/, '') + '.586287+00:00';
      const exec = (db, sql) => { const h = new DatabaseSync(db); try { h.exec(sql); } finally { h.close(); } };
      const makeHome = (name, folder = 'antigravity') => {
        const h = path.join(root, name);
        const dir = path.join(h, '.gemini', folder);
        fs.mkdirSync(dir, { recursive: true });
        const db = path.join(dir, 'conversation_summaries.db');
        exec(db, `CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, preview TEXT, step_count INTEGER,
            last_modified_time datetime, status TEXT, source TEXT, parent_conversation_id TEXT, nesting_depth INTEGER,
            not_fully_idle numeric, killed numeric, last_user_input_time datetime);
          INSERT INTO conversation_summaries VALUES
            ('c-run', '在跑的对话', '', 12, '${stampText(-5)}', 'CASCADE_RUN_STATUS_RUNNING', '', '', 0, 0, 0, '${stampText(-300)}'),
            ('c-done', '', '用预览当标题', 40, '${stampText(-600)}', 'CASCADE_RUN_STATUS_IDLE', 'CORTEX_TRAJECTORY_SOURCE_CLI', '', 0, 0, 0, '${stampText(-900)}'),
            ('c-sub', '子对话', '', 3, '${stampText(-5)}', 'CASCADE_RUN_STATUS_RUNNING', '', 'c-run', 1, 0, 0, '${stampText(-5)}'),
            ('c-old', '两天前的', '', 9, '${stampText(-2 * 86400)}', 'CASCADE_RUN_STATUS_IDLE', '', '', 0, 0, 0, '${stampText(-2 * 86400)}');`);
        return { home: h, db };
      };
      const sideFiles = (db) => fs.readdirSync(path.dirname(db)).filter((n) => n !== path.basename(db));
      const scratch = path.join(root, 'scratch');
      const A = makeHome('ai-ag');
      const ag = new aiscan.AIScanner({ home: A.home, scratch });
      found = ag.scan(nowMs).sort((x, y) => (x.id < y.id ? -1 : 1));
      check(eq(found.map((x) => x.id), ['antigravity:c-done', 'antigravity:c-run']), `AI·Antigravity：列出最近的顶层对话，不列子对话和很久以前的：${found.map((x) => x.id)}`);
      check(found[1] && found[1].phase === 'running' && found[1].detail === '第 12 步' && found[1].app === 'antigravity', 'AI·Antigravity：状态是 RUNNING 时显示进行中和步数');
      check(found[0] && found[0].phase === 'idle' && found[0].title === '用预览当标题' && found[0].app === null, 'AI·Antigravity：没有标题时用预览；命令行里的对话不关联应用');
      check(sideFiles(A.db).length === 0 && fs.readdirSync(scratch).length === 0, `AI·Antigravity：读数据库时不在它的文件夹里留下任何文件，自己的临时拷贝也删掉：${sideFiles(A.db)}`);
      check((ag.antigravityRows() || []).length === 4, 'AI·用量：Antigravity 的所有对话（包括子对话、以前的）都交给用量去数');
      exec(A.db, "UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE', step_count = 15 WHERE conversation_id = 'c-run'");
      found = ag.scan(nowMs).sort((x, y) => (x.id < y.id ? -1 : 1));
      check(found[1] && found[1].phase === 'idle', 'AI·Antigravity：状态回到 IDLE 后识别为已结束');
      const B = makeHome('ai-ag2');
      exec(B.db, "UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE'");
      const fb = new aiscan.AIScanner({ home: B.home, scratch });
      check(fb.scan(nowMs).every((x) => x.phase === 'idle'), 'AI·Antigravity：步数没变时不乱猜');
      exec(B.db, "UPDATE conversation_summaries SET step_count = 41 WHERE conversation_id = 'c-done'");
      check(fb.scan(nowMs).every((x) => x.phase === 'idle'), 'AI·Antigravity：很久没动过的对话，步数变了也不当作进行中');
      exec(B.db, "UPDATE conversation_summaries SET step_count = 13 WHERE conversation_id = 'c-run'");
      check((fb.scan(nowMs).find((x) => x.id === 'antigravity:c-run') || {}).phase === 'running', 'AI·Antigravity：状态没更新但步数在涨时，也当作进行中');
      check((fb.scan(nowMs + aiscan.AG_QUIET + 5000).find((x) => x.id === 'antigravity:c-run') || {}).phase === 'idle', 'AI·Antigravity：步数停了一阵后算作结束');
      const C = makeHome('ai-ag3');
      const old = makeHome('ai-ag3', 'antigravity-cli');
      exec(C.db, `UPDATE conversation_summaries SET status = 'CASCADE_RUN_STATUS_IDLE', last_modified_time = '${stampText(-7200)}'`);
      exec(old.db, `UPDATE conversation_summaries SET status = '', step_count = 3, last_modified_time = '${stampText(-9000)}', last_user_input_time = '0001-01-01 00:00:00+00:00'`);
      const twin = new aiscan.AIScanner({ home: C.home, scratch });
      const phases = [];
      for (let round = 0; round < 4; round += 1) phases.push(twin.scan(nowMs + round * 2000).map((x) => x.phase));
      check(phases.every((list) => list.every((p) => p === 'idle')), `AI·Antigravity：新旧两个数据库里的同一个对话不会被反复误判成进行中：${JSON.stringify(phases)}`);
      const listed = twin.scan(nowMs);
      check(new Set(listed.map((x) => x.id)).size === listed.length, 'AI·Antigravity：同一个对话只列一次');
      const D2 = makeHome('ai-ag4');
      exec(D2.db, `UPDATE conversation_summaries SET last_modified_time = '${stampText(-5 * 3600)}' WHERE conversation_id = 'c-run'`);
      const stale = new aiscan.AIScanner({ home: D2.home, scratch }).scan(nowMs).find((x) => x.id === 'antigravity:c-run');
      check(stale && stale.phase === 'idle' && stale.outcome === 'stalled', 'AI·Antigravity：状态卡在 RUNNING 却几小时没动过的，不算进行中');
    }

    // 后台线程里扫描、提醒、声音
    {
      const m = new monitors.AIMonitor({ home, env: {}, enabled: true, sound: true, silent: false, interval: 150 });
      const events = { alert: [], sound: 0 };
      m.on('alert', (x) => events.alert.push(x.color));
      m.on('sound', () => { events.sound += 1; });
      await new Promise((resolve) => setTimeout(resolve, 600));
      check(!!m.worker && m.rows.some((r) => r.id === 'claude:s-live' && r.phase === 'idle'), 'AI：在后台线程里扫描，结果回到浮窗');
      check(!!m.usage && m.usage.claudePresent === true && m.usage.claudeLimit === null, 'AI·用量：用量也在后台线程里读，结果回到浮窗');
      write(`${me}.json`, { pid: me, sessionId: 's-live', name: '模拟对话', status: 'busy', waitingFor: 'permission', statusUpdatedAt: Date.now() });
      await new Promise((resolve) => setTimeout(resolve, 600));
      check(events.alert[0] === 'orange' && events.sound === 1 && m.alertCount === 1, `AI：卡住等你时边框闪橙色、响一声（${events.alert}，${events.sound} 声）`);
      m.acknowledgeAll();
      check(m.alertCount === 0, 'AI：「知道了」以后提醒清掉');
      m.setEnabled(false);
      check(!m.worker && m.rows.length === 0 && !m.visible, 'AI：关掉以后不再扫描，整栏不显示');
      m.dispose();
      const quiet = new monitors.AIMonitor({ home: path.join(root, 'nobody'), env: {}, enabled: true });
      check(!quiet.available && !quiet.visible && !quiet.timer, 'AI：没有任何记录时什么也不做');
      quiet.dispose();
    }

    // 整理成浮窗上的样子
    const n = Date.now();
    const demo = aiscan.demoRows(n);
    const view = mview.aiSection(demo, n, {});
    check(view.title === 'AI 对话 · 2 个进行中' && view.ack && view.badge.kind === 'alert' && view.badge.count === 2 && view.badge.color === 'green',
      'AI：标题写进行中的个数；有提醒时标题栏是铃铛 + 数量');
    check(eq(view.rows.map((r) => r.state), ['已结束', '等你处理', '进行中 · 运行命令', '进行中 · 第 36 步', '已结束'])
      && eq(view.rows.map((r) => r.time), ['刚刚', '2 分钟前', '7 分钟', '1 小时 6 分', '15 分钟前']), 'AI：每行写状态和时间（进行中的写跑了多久，结束的写多久以前）');
    check(view.rows[4].quiet && !view.rows[0].quiet && view.rows[0].tip === '点一下打开 Codex', 'AI：看过的已结束的淡一点；点一下打开对应的应用');
    const foldedAI = mview.aiSection(demo, n, { folded: true, collapsed: true });
    check(foldedAI.rows.length === 2 && foldedAI.collapsedAlert && foldedAI.collapsedAlert.text === 'Codex 已结束：整理测序数据的质控报告',
      'AI：折叠后只留下没看过的提醒；浮窗收起时标题上写最新的提醒');
    check(mview.aiSection([], n, {}).empty === '没有进行中的对话' && mview.aiSection([], n, { folded: true }).empty === null
      && mview.aiSection(demo.filter((r) => !r.alert), n, {}).badge.kind === 'running', 'AI：没有对话时写一句；没有提醒时标题栏显示进行中的个数');

    // Windows：认得出是哪个桌面应用
    check(monitors.appForProcess('Claude', 'C:\\Users\\x\\AppData\\Local\\AnthropicClaude\\app-1.0\\claude.exe') === 'claude'
      && monitors.appForProcess('claude', 'C:\\Users\\x\\.local\\bin\\claude.exe') === null
      && monitors.appForProcess('codex', 'C:\\Users\\x\\AppData\\Roaming\\npm\\node_modules\\@openai\\codex\\bin\\codex.exe') === null
      && monitors.appForProcess('Codex', 'C:\\Program Files\\Codex\\Codex.exe') === 'codex'
      && monitors.appForProcess('Antigravity', '') === 'antigravity' && monitors.appForProcess('WindowsTerminal', '') === null,
    'AI·Windows：认得出 Claude / Codex / Antigravity 的桌面应用，命令行版不算');
    check(eq(monitors.parseFrontLine('front Antigravity|C:\\Program Files\\Antigravity\\Antigravity.exe\r'), { app: 'antigravity' })
      && eq(monitors.parseFrontLine('front '), { app: null }) && monitors.parseFrontLine('ready') === null, 'AI·Windows：看得懂前台监视器的输出');
    const fs1 = monitors.frontScript(1234);
    const as1 = monitors.activateScript('claude');
    check(fs1.includes('$parent = 1234') && fs1.includes('GetForegroundWindow') && as1.includes("Get-Process -Name 'claude'") && as1.includes('SetForegroundWindow')
      && !/Set-|Remove-|New-Item|Stop-Process/.test(fs1 + as1.replace('New-Object -ComObject WScript.Shell', '')), 'AI·Windows：PowerShell 小脚本只看、只切窗口，不改任何东西');
  }

  // ---------------------------------------------------------------- AI 用量
  await require('./aiusage').run({ check, eq, root });

  // ---------------------------------------------------------------- 同步（和 Mac、iPhone）
  await require('./sync').run({ check, eq, root, sleep });

  // ---------------------------------------------------------------- 结果
  fs.rmSync(root, { recursive: true, force: true });
  process.stdout.write(`\n${failures.length ? 'FAIL' : 'PASS'}：${passed} 项通过，${failures.length} 项没通过\n`);
  for (const f of failures) process.stdout.write(`  ✗ ${f}\n`);
  return failures.length ? 1 : 0;
}

main().then((code) => { process.exitCode = code; }, (error) => { console.error(error); process.exitCode = 1; });
