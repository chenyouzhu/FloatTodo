'use strict';
// 界面测试：在看不见的窗口里模拟打字、点击、拖动，把浮窗和「AI 安排」从头到尾走一遍。
// 只用临时数据；AI 用本机临时起的一个假服务，不联网、不花钱。
// 运行：FloatTodo.exe --uitest（Windows 上看结果用：floattodo uitest）

const http = require('http');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, spawnSync } = require('child_process');
const { TodoStore } = require('./core/store');
const { SyncEngine, FileSecretStore } = require('./core/syncengine');
const plan = require('./core/plan');
const { DueDate } = require('./core/due');
const { planCandidates } = require('./core/aiusage');

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const eq = (a, b) => JSON.stringify(a) === JSON.stringify(b);

/** 本机的假 AI 服务：不管问什么，都按 Claude 的格式回两条安排。 */
function startStub() {
  const requests = [];
  const server = http.createServer((req, res) => {
    let body = '';
    req.on('data', (chunk) => { body += chunk; });
    req.on('end', () => {
      requests.push({ url: req.url, headers: req.headers, body });
      const tomorrow = DueDate.of(new Date(Date.now() + 86400000)).dateString;
      const later = DueDate.of(new Date(Date.now() + 3 * 86400000)).dateString;
      const envelope = {
        tasks: [
          { title: '开组会', category: null, urgent: false, kind: 'plan', date: tomorrow, start: '15:00', end: '16:00', daily: false },
          { title: '交稿', category: '文章', urgent: true, kind: 'deadline', date: later, start: null, end: null, daily: false },
        ],
        note: '明天下午开组会，交稿按截止日期放着。',
      };
      const reply = JSON.stringify({ id: 'msg_test', type: 'message', role: 'assistant', content: [{ type: 'text', text: JSON.stringify(envelope) }], stop_reason: 'end_turn' });
      setTimeout(() => {
        if (res.destroyed) return;
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(reply);
      }, body.includes('慢一点') ? 8000 : 300);
    });
  });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({ server, requests, url: `http://127.0.0.1:${server.address().port}` }));
  });
}

/** 本机的 Python（从源码目录跑、旁边有 server/ 时，用它起一个真的同步服务）。 */
function python() {
  const candidates = process.platform === 'win32' ? ['python', 'py'] : ['/usr/bin/python3', 'python3'];
  for (const p of candidates) {
    const r = spawnSync(p, ['-c', 'print(1)'], { encoding: 'utf8' });
    if (r.status === 0) return p;
  }
  return null;
}

async function runUITest(ctx) {
  let passed = 0;
  const failures = [];
  const check = (ok, message) => {
    if (ok) passed += 1; else failures.push(message);
    process.stdout.write(`${ok ? '  ✓' : '  ✗'} ${message}\n`);
  };
  const win = ctx.win();
  const store = ctx.store();
  const errors = [];
  const watchErrors = (w) => w.webContents.on('console-message', (event) => {
    const level = event.level !== undefined ? event.level : event;
    if (level === 'error' || level === 3) errors.push(event.message || String(event));
  });
  watchErrors(win);
  const js = (code, w = win) => w.webContents.executeJavaScript(code, true);
  const waitFor = async (fn, timeout = 4000) => {
    const start = Date.now();
    while (Date.now() - start < timeout) {
      if (await fn()) return true;
      await sleep(40);
    }
    return false;
  };
  const item = (title) => store.items.find((i) => i.title === title);
  const press = (key, modifiers = [], w = win) => {
    w.webContents.sendInputEvent({ type: 'keyDown', keyCode: key, modifiers });
    if (key === 'Enter' && !modifiers.length) w.webContents.sendInputEvent({ type: 'char', keyCode: '\r' });
    w.webContents.sendInputEvent({ type: 'keyUp', keyCode: key, modifiers });
  };
  const click = (selector, w = win) => js(`(() => { const el = document.querySelector(${JSON.stringify(selector)}); if (!el) return false; el.click(); return true; })()`, w);
  const rowSelector = (title) => `[...document.querySelectorAll('#list .row')].find((r) => r.querySelector('.title')?.textContent === ${JSON.stringify(title)})`;
  const now = () => new Date();
  const tomorrow = DueDate.of(new Date(Date.now() + 86400000)).dateString;

  let stub = null;
  let syncServer = null;
  let peer = null;
  const temporary = [];
  if (!ctx.test.aiEndpoint) {
    stub = await startStub();
    ctx.test.aiEndpoint = stub.url;
    if (ctx.test.aiKey == null) ctx.test.aiKey = 'test-key';
  }

  try {
    await ctx.waitRendered(win);
    process.stdout.write('浮窗\n');

    // 1. 真的打字：用输入法提交文字的方式输入，再按回车。
    win.webContents.focus();
    await js(`document.querySelector('#input').focus()`);
    win.webContents.insertText('跑胶 #实验 @明天 9-12点');
    await sleep(80);
    press('Enter');
    await waitFor(() => item('跑胶'));
    const run = item('跑胶');
    check(run && run.category === 'experiment' && run.dueKind === 'plan' && run.due && run.due.string === `${tomorrow} 09:00-12:00`,
      `输入栏：打「跑胶 #实验 @明天 9-12点」回车，加上一条明天 9-12 点的安排（${run ? run.due && run.due.string : '没加上'}）`);
    check(await waitFor(() => js(`document.querySelector('#input').value === '' && document.querySelector('.later')?.textContent.includes('以后还安排了 1 件')`)),
      '输入栏：加完清空；明天的安排今天先不显示，下面提示「以后还安排了 1 件」');

    // 2. 截止日期 + 紧急
    await js(`(() => { const i = document.querySelector('#input'); i.value = '交报告 @下周五前 !!'; i.dispatchEvent(new Event('input')); })()`);
    press('Enter');
    await waitFor(() => item('交报告'));
    const report = item('交报告');
    check(report && report.dueKind === 'deadline' && report.urgent && !!report.due, '输入栏：「@下周五前 !!」是紧急的截止日期');
    check(await waitFor(() => js(`(${rowSelector('交报告')})?.querySelector('.due')?.textContent.startsWith('截止')`)), '清单：截止的那条写着「截止 …」');

    // 3. 输入栏的紧急按钮只管下一条
    await click('#in-flag');
    await js(`(() => { const i = document.querySelector('#input'); i.value = '买咖啡'; })()`);
    press('Enter');
    await waitFor(() => item('买咖啡'));
    check(item('买咖啡') && item('买咖啡').urgent && !(await js(`document.querySelector('#in-flag').classList.contains('on-red')`)),
      '输入栏：先点小旗子再加，这一条是紧急的；加完小旗子复原');

    // 4. 一次粘贴好几行，一行一条
    await js(`(() => { const i = document.querySelector('#input'); i.value = '第一件\\n第二件\\n\\n'; })()`);
    press('Enter');
    check(await waitFor(() => item('第一件') && item('第二件')), '输入栏：粘贴好几行，一行加一条');

    // 5. 勾掉
    await js(`(${rowSelector('买咖啡')}).querySelector('[data-act=toggle]').click()`);
    check(await waitFor(() => item('买咖啡').done && js(`[...document.querySelectorAll('#list .row.done .title')].some((t) => t.textContent === '买咖啡')`)),
      '勾掉：变成已完成，排到最下面');

    // 6. 改标题，顺手写标记改类型
    await js(`(${rowSelector('交报告')}).querySelector('.title').click()`);
    check(await waitFor(() => js(`!!document.querySelector('#list textarea.edit')`)), '改标题：点一下标题变成输入框');
    await js(`(() => { const t = document.querySelector('#list textarea.edit'); t.value = '交周报 #文章'; t.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true })); })()`);
    check(await waitFor(() => item('交周报') && item('交周报').category === 'paper' && item('交周报').urgent), '改标题：回车保存；写「#文章」顺便改了类型，紧急和截止日期不变');

    // 7. 输入法选字时按回车不算
    await js(`(() => { const i = document.querySelector('#input'); i.value = '拼音'; i.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', isComposing: true, bubbles: true })); })()`);
    await sleep(200);
    check(!item('拼音') && (await js(`document.querySelector('#input').value`)) === '拼音', '输入法正在选字时按回车，不会把字加成待办');
    await js(`document.querySelector('#input').value = ''`);

    // 8. 筛选
    await click('[data-filter="schedule"]');
    check(await waitFor(() => ctx.settings.filter === 'schedule' && js(`[...document.querySelectorAll('#list .section')].some((s) => s.textContent.includes('明天 ·'))`)),
      '筛选：「日程」按天列出，明天的安排在里面');
    await click('[data-filter="cat:paper"]');
    check(await waitFor(() => js(`[...document.querySelectorAll('#list .row:not(.done) .title')].map((t) => t.textContent).join(',') === '交周报'`)), '筛选：只看「文章」');
    await click('[data-filter="all"]');
    await waitFor(() => ctx.settings.filter === 'all');

    // 9. 改时间的小卡片
    const weekly = item('交周报');
    await js(`window.__floattodo.openDueCard(${JSON.stringify(weekly.id)}, ${JSON.stringify(weekly.due.string)}, 'deadline')`);
    check(await waitFor(() => js(`!!document.querySelector('#list .due-card')`)), '改时间：小卡片在这一条下面打开');
    const target = DueDate.of(new Date(Date.now() + 4 * 86400000)).dateString;
    await js(`(() => {
      const card = document.querySelector('#list .due-card');
      const date = card.querySelector('[data-field=date]'); date.value = ${JSON.stringify(target)}; date.dispatchEvent(new Event('change', { bubbles: true }));
      const timed = card.querySelector('[data-field=timed]'); timed.checked = true; timed.dispatchEvent(new Event('change', { bubbles: true }));
    })()`);
    await js(`(() => { const t = document.querySelector('#list .due-card [data-field=start]'); t.value = '17:30'; t.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    check(await js(`!document.querySelector('#list .due-card [data-field=ranged]')`), '改时间：截止的没有「到几点」');
    await click('#list .due-card [data-card=done]');
    check(await waitFor(() => item('交周报').due && item('交周报').due.string === `${target} 17:30` && item('交周报').dueKind === 'deadline'),
      `改时间：换日期、定几点，点「完成」保存（${item('交周报').due && item('交周报').due.string}）`);
    const first = item('第一件');
    await js(`window.__floattodo.openDueCard(${JSON.stringify(first.id)}, null, 'plan')`);
    await waitFor(() => js(`!!document.querySelector('#list .due-card')`));
    await js(`(() => {
      const card = document.querySelector('#list .due-card');
      const timed = card.querySelector('[data-field=timed]'); timed.checked = true; timed.dispatchEvent(new Event('change', { bubbles: true }));
    })()`);
    await js(`(() => {
      const card = document.querySelector('#list .due-card');
      const s = card.querySelector('[data-field=start]'); s.value = '23:00'; s.dispatchEvent(new Event('change', { bubbles: true }));
      const r = card.querySelector('[data-field=ranged]'); r.checked = true; r.dispatchEvent(new Event('change', { bubbles: true }));
    })()`);
    await js(`(() => { const e = document.querySelector('#list .due-card [data-field=end]'); e.value = '23:45'; e.dispatchEvent(new Event('change', { bubbles: true })); })()`);
    await click('#list .due-card [data-card=done]');
    const today = DueDate.of(now()).dateString;
    check(await waitFor(() => item('第一件').due && item('第一件').due.string === `${today} 23:00-23:45` && item('第一件').dueKind === 'plan'),
      `改时间：给不定时间的一条安排今天 23:00 到 23:45（${item('第一件').due && item('第一件').due.string}）`);
    await js(`window.__floattodo.openDueCard(${JSON.stringify(first.id)}, ${JSON.stringify(`${today} 23:00-23:45`)}, 'plan')`);
    await waitFor(() => js(`!!document.querySelector('#list .due-card')`));
    await click('#list .due-card [data-card=none]');
    check(await waitFor(() => item('第一件').due == null), '改时间：「不定时间」去掉时间');

    // 10. 类型管理
    await click('[data-manage]');
    check(await waitFor(() => js(`!document.querySelector('#manager').hidden && document.querySelectorAll('#manager .cat-row').length === 2`)), '类型：打开管理，列出两个类型');
    await click('#manager [data-cat-act=add]');
    check(await waitFor(() => store.categories.length === 3 && store.categories[2].name === '新类型'), '类型：新建一个，先叫「新类型」');
    await waitFor(() => js(`document.querySelectorAll('#manager .cat-row').length === 3`));
    win.webContents.focus();
    const typeName = (name) => js(`(() => { const input = document.querySelectorAll('#manager .cat-row input')[2]; input.focus(); input.value = ${JSON.stringify(name)}; input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true })); })()`);
    await typeName('组会');
    check(await waitFor(() => store.categories[2].name === '组会'), '类型：改名');
    await typeName('实验');
    await sleep(200);
    check(store.categories[2].name === '组会' && (await js(`document.querySelector('#notice').textContent.includes('重名')`)), '类型：和别的重名时不改，说一声');
    await js(`document.querySelectorAll('#manager .cat-row')[2].querySelector('[data-cat-act=askDelete]').click()`);
    await waitFor(() => js(`!!document.querySelector('#manager .confirm')`));
    await click('#manager .confirm');
    check(await waitFor(() => store.categories.length === 2), '类型：删除要再点一下「删除？」确认');
    await click('#manager [data-cat-act=close]');
    check(await waitFor(() => js(`document.querySelector('#manager').hidden`)), '类型：点「完成」收起');

    // 11. 拖动排序
    const order = () => store.pending().map((i) => i.title).filter((t) => t === '第一件' || t === '第二件').join(',');
    const before = order();
    await js(`(() => {
      const rows = [...document.querySelectorAll('#list .row[data-sortable]')];
      const a = rows.find((r) => r.querySelector('.title').textContent === '第二件');
      const b = rows.find((r) => r.querySelector('.title').textContent === '第一件');
      const dt = new DataTransfer();
      a.dispatchEvent(new DragEvent('dragstart', { bubbles: true, dataTransfer: dt }));
      b.dispatchEvent(new DragEvent('dragover', { bubbles: true, cancelable: true, dataTransfer: dt }));
      b.dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, dataTransfer: dt }));
      a.dispatchEvent(new DragEvent('dragend', { bubbles: true, dataTransfer: dt }));
    })()`);
    check(before === '第一件,第二件' && await waitFor(() => order() === '第二件,第一件'), `拖动排序：把「第二件」拖到「第一件」上面（${before} → ${order()}）`);
    await js(`window.floattodo.act('moveBy', ${JSON.stringify(item('第一件').id)}, 'top')`);
    check(await waitFor(() => order() === '第一件,第二件'), '右键菜单的「移到最前」');

    // 12. 别的程序交过来的（inbox）
    plan.dropIntoInbox(plan.decodeEnvelope('{"tasks":[{"title":"从命令行来的","kind":"todo"},{"text":"写组会幻灯片 #实验 @下周一前"}]}'), ctx.dataDir);
    check(await waitFor(() => item('从命令行来的') && item('写组会幻灯片'), 4000)
      && item('写组会幻灯片').dueKind === 'deadline' && item('写组会幻灯片').category === 'experiment', 'inbox：别的程序放进来的文件，开着的浮窗马上收到');
    check(await waitFor(() => js(`document.querySelector('#notice').textContent.includes('收到 2 条')`)), 'inbox：收到时提示一下');
    fs.writeFileSync(path.join(plan.inboxFolder(ctx.dataDir), 'manual.json'), '{"tasks":[{"title":"手写的文件"');
    await sleep(600);
    fs.writeFileSync(path.join(plan.inboxFolder(ctx.dataDir), 'manual.json'), '{"tasks":[{"title":"手写的文件"}]}');
    check(await waitFor(() => item('手写的文件'), 5000), 'inbox：直接往里写文件，写到一半时不会当成坏文件');

    // 13. 收起、展开
    await click('#collapse');
    check(await waitFor(() => ctx.settings.collapsed && win.getBounds().height === 44 && js(`document.body.classList.contains('collapsed')`)), '收起：只剩一行标题');
    check(await js(`document.querySelector('#collapsed-title').textContent.length > 0`), '收起：标题栏上写着下一件事');
    await click('#collapse');
    check(await waitFor(() => !ctx.settings.collapsed && win.getBounds().height > 200 && js(`!document.body.classList.contains('collapsed')`)), '展开：回到原来的高度');

    // 14. 子项：＋ 打开输入框，回车接着输，Tab 缩进，Shift+Tab 回到上一级，Esc 结束
    process.stdout.write('子项\n');
    const subTree = (list) => list.map((n) => (n.done ? '✓' : '') + n.title + (n.children.length ? `(${subTree(n.children)})` : '')).join(',');
    const composerValue = () => js(`(() => { const c = document.querySelector('#list .sub-input'); return c && document.activeElement === c ? c.value : null; })()`);
    const subSelector = (title) => `[...document.querySelectorAll('#list .sub')].find((r) => r.querySelector('.sub-title')?.textContent === ${JSON.stringify(title)})`;
    const typeSub = async (text, key = 'Enter', modifiers = []) => {
      win.webContents.insertText(text);
      await sleep(60);
      press(key, modifiers);
    };
    await js(`(${rowSelector('第一件')}).querySelector('[data-act=addSub]').click()`);
    check(await waitFor(async () => (await composerValue()) === ''), '子项：点 ＋ 在这一条下面打开输入框，光标在里面');
    await typeSub('甲');
    check(await waitFor(async () => item('第一件').children.length === 1 && (await composerValue()) === ''), '子项：回车加上，输入框留着接着输');
    await typeSub('乙');
    await waitFor(() => item('第一件').children.length === 2);
    press('Tab');
    check(await waitFor(() => js(`(() => { const c = document.querySelector('#list .sub.composer'); return !!c && c.style.paddingLeft === '56px' && document.activeElement === c.querySelector('input'); })()`)),
      '子项：Tab 把输入框放到上一项下面（缩进一级）');
    await typeSub('乙-1');
    await waitFor(() => item('第一件').children[1] && item('第一件').children[1].children.length === 1);
    press('Tab');
    await sleep(150);
    check(await js(`document.querySelector('#list .sub.composer').style.paddingLeft === '56px'`), '子项：第三级再按 Tab 不动（最多三级）');
    press('Tab', ['shift']);
    check(await waitFor(() => js(`document.querySelector('#list .sub.composer')?.style.paddingLeft === '36px'`)), '子项：Shift+Tab 回到上一级');
    await typeSub('丙');
    await typeSub('丁');
    check(await waitFor(() => subTree(item('第一件').children) === '甲,乙(乙-1),丙,丁'), `子项：回到上一级后接着往下加（${subTree(item('第一件').children)}）`);
    press('Escape');
    check(await waitFor(() => js(`!document.querySelector('#list .sub.composer')`)), '子项：Esc 收起输入框');
    check(await waitFor(() => js(`(${rowSelector('第一件')}).querySelector('.subs')?.textContent === '0/4'`)), '子项：待办上写着「0/4」');

    // 输入法选字时按回车不算；点到别处时写了字的先加上
    await js(`(${rowSelector('第一件')}).querySelector('[data-act=addSub]').click()`);
    await waitFor(async () => (await composerValue()) === '');
    await js(`(() => { const i = document.querySelector('#list .sub-input'); i.value = '拼音'; i.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', isComposing: true, bubbles: true })); })()`);
    await sleep(200);
    check(!subTree(item('第一件').children).includes('拼音'), '子项：输入法正在选字时按回车，不会加上');
    await js(`(() => { const i = document.querySelector('#list .sub-input'); i.value = '戊'; i.dispatchEvent(new Event('input', { bubbles: true })); document.querySelector('#input').focus();
      // 测试用的窗口在后台，换焦点时浏览器不发 focusout：自己发一个。
      i.dispatchEvent(new FocusEvent('focusout', { bubbles: true, relatedTarget: document.querySelector('#input') })); })()`);
    check(await waitFor(() => subTree(item('第一件').children) === '甲,乙(乙-1),丙,丁,戊' && js(`!document.querySelector('#list .sub.composer')`)),
      '子项：点到别处，写了的字先加上，再收起输入框');

    // 勾选、改名、删除
    await js(`(${subSelector('乙-1')}).querySelector('[data-sub-act=toggle]').click()`);
    check(await waitFor(() => subTree(item('第一件').children) === '甲,✓乙(✓乙-1),丙,丁,戊'
      && js(`(${rowSelector('第一件')}).querySelector('.subs')?.textContent === '1/5'`)), '子项：勾掉唯一的下一级，上一级自动勾上；进度变成 1/5');
    await js(`(${subSelector('戊')}).querySelector('[data-sub-act=delete]').click()`);
    check(await waitFor(() => subTree(item('第一件').children) === '甲,✓乙(✓乙-1),丙,丁'), '子项：鼠标移上去的 × 删掉一项');
    await js(`(${subSelector('丁')}).querySelector('.sub-title').click()`);
    check(await waitFor(() => js(`!!document.querySelector('#list .sub textarea.edit')`)), '子项：点一下文字变成输入框');
    await js(`(() => { const t = document.querySelector('#list .sub textarea.edit'); t.value = '  丁二 '; t.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true })); })()`);
    check(await waitFor(() => subTree(item('第一件').children) === '甲,✓乙(✓乙-1),丙,丁二'), '子项：回车保存改的名字');
    const firstId = item('第一件').id;
    await js(`window.floattodo.act('indentSub', ${JSON.stringify(item('第一件').children[2].id)})`);
    check(await waitFor(() => subTree(item('第一件').children) === '甲,乙(✓乙-1,丙),丁二'), '子项：降一级（右键菜单里的），上一级跟着变回没做完');
    await js(`window.floattodo.act('outdentSub', ${JSON.stringify(item('第一件').children[1].children[1].id)})`);
    await waitFor(() => subTree(item('第一件').children) === '甲,✓乙(✓乙-1),丙,丁二');

    // 收起、展开；全部勾完待办自动完成，已完成的默认收起
    await js(`(${rowSelector('第一件')}).querySelector('[data-act=subs]').click()`);
    check(await waitFor(() => item('第一件').folded && js(`!document.querySelector('#list .sub-list[data-item="${firstId}"]')`)), '子项：点「几/几」收起');
    await js(`(${rowSelector('第一件')}).querySelector('[data-act=subs]').click()`);
    check(await waitFor(() => !item('第一件').folded && js(`!!document.querySelector('#list .sub-list[data-item="${firstId}"]')`)), '子项：再点一下展开');
    for (const title of ['甲', '丙', '丁二']) {
      await js(`(${subSelector(title)}).querySelector('[data-sub-act=toggle]').click()`);
      await sleep(120);
    }
    check(await waitFor(() => item('第一件').done && js(`!!document.querySelector('#list .row.done[data-id="${firstId}"]') && !document.querySelector('#list .sub-list[data-item="${firstId}"]')`)),
      '子项：都勾完了，待办自动勾上，排到已完成；已完成的子项先收起来');
    await js(`(${rowSelector('第一件')}).querySelector('[data-act=subs]').click()`);
    check(await waitFor(() => js(`!!document.querySelector('#list .sub-list[data-item="${firstId}"] .sub.locked')`)) && !item('第一件').folded,
      '子项：已完成的点一下看子项（只在界面上打开，不改清单）');
    await js(`(${subSelector('丙')}).querySelector('[data-sub-act=toggle]').click()`);
    check(await waitFor(() => !item('第一件').done && subTree(item('第一件').children) === '✓甲,✓乙(✓乙-1),丙,✓丁二'), '子项：取消一个子项，待办回到没做完');

    // 15. Ctrl+Enter 打开「AI 安排」，带上输入栏里的话
    const text = '明天下午三点开组会，周五前交稿';
    await js(`(() => { const i = document.querySelector('#input'); i.value = ${JSON.stringify(text)}; i.focus(); i.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true })); })()`);
    check(await waitFor(() => ctx.planWin()), 'AI 安排：Ctrl+Enter 打开窗口');
    const planWin = ctx.planWin();
    if (planWin) {
      watchErrors(planWin);
      await ctx.waitRendered(planWin);
      check(await js(`document.querySelector('#text').value`, planWin) === text && (await js(`document.querySelector('#input').value`)) === '',
        'AI 安排：输入栏里写的话带过去了，输入栏清空');
      check((await js(`document.querySelector('#summary').textContent`, planWin)).includes('claude-opus-5-5'), 'AI 安排：底下写着用的是哪个模型');

      process.stdout.write('AI 安排（本机的假服务）\n');
      await click('#run', planWin);
      check(await waitFor(() => js(`window.__plan.page.drafts.length === 2`, planWin), 6000), 'AI 安排：拆出两条，先给你看');
      const request = stub ? stub.requests[stub.requests.length - 1] : null;
      if (request) {
        const body = JSON.parse(request.body);
        check(request.url === '/v1/messages' && request.headers['x-api-key'] === 'test-key' && request.headers['anthropic-version'] === '2026-10-21'
          && body.model === 'claude-opus-5-5' && body.output_config.format.type === 'json_schema' && body.messages[0].content.includes(text)
          && body.messages[0].content.includes('跑胶'), 'AI 安排：发出去的请求格式对，带上了清单里已有的安排');
      }
      const labels = await js(`[...document.querySelectorAll('#drafts .draft .when')].map((w) => w.textContent).join(' | ')`, planWin);
      check(labels.startsWith('明天 15:00') && labels.includes('截止'), `AI 安排：每条写着时间（${labels}）`);
      await js(`document.querySelectorAll('#drafts .draft')[1].click()`, planWin);
      check(await waitFor(() => js(`document.querySelector('#apply').textContent.includes('1 条')`, planWin)), 'AI 安排：可以勾掉不要的');
      await js(`document.querySelectorAll('#drafts .draft')[1].click()`, planWin);
      await click('#apply', planWin);
      check(await waitFor(() => item('开组会') && item('交稿')) && item('开组会').due.string === `${tomorrow} 15:00-16:00`
        && item('交稿').category === 'paper' && item('交稿').urgent && item('交稿').dueKind === 'deadline', 'AI 安排：加进浮窗，时间、类型、紧急都对');
      check(await waitFor(() => js(`document.querySelector('#notice').textContent.includes('AI 安排的 2 条')`)), 'AI 安排：浮窗上提示加了几条');

      // 取消、连不上
      await js(`document.querySelector('#text').value = '慢一点'`, planWin);
      await click('#run', planWin);
      await waitFor(() => js(`!document.querySelector('#status').hidden`, planWin));
      await click('#cancel', planWin);
      check(await waitFor(() => js(`document.querySelector('#status').hidden && document.querySelector('#error').hidden && !document.querySelector('#run').disabled`, planWin), 3000),
        'AI 安排：等太久可以取消');
      const closedPort = await new Promise((resolve) => { const s2 = http.createServer(); s2.listen(0, '127.0.0.1', () => { const port = s2.address().port; s2.close(() => resolve(port)); }); });
      const savedEndpoint = ctx.test.aiEndpoint;
      ctx.test.aiEndpoint = `http://127.0.0.1:${closedPort}`;
      await js(`document.querySelector('#text').value = '随便'`, planWin);
      await click('#run', planWin);
      check(await waitFor(() => js(`document.querySelector('#error').textContent.includes('连不上 AI 服务')`, planWin), 8000),
        `AI 安排：连不上服务时说清楚（${await js(`document.querySelector('#error').textContent`, planWin)}）`);
      ctx.test.aiEndpoint = savedEndpoint;

      // 设置
      await click('#toggle-settings', planWin);
      await js(`document.querySelector('[data-provider=compatible]').click()`, planWin);
      check(await waitFor(() => ctx.settings.ai && ctx.settings.ai.provider === 'compatible'), 'AI 设置：换成兼容接口');
      await js(`(() => { const m = document.querySelector('#model'); m.value = 'qwen-max'; m.dispatchEvent(new Event('change')); })()`, planWin);
      check(await waitFor(() => ctx.settings.ai.models && ctx.settings.ai.models.compatible === 'qwen-max'), 'AI 设置：改模型名');
      await js(`document.querySelector('[data-provider=claude]').click()`, planWin);
      check(await waitFor(() => ctx.settings.ai.provider === 'claude' && js(`document.querySelector('#model').value === 'claude-opus-5-5'`, planWin)), 'AI 设置：每种服务各记各的模型');
      ctx.test.aiKey = null;
      await js(`document.querySelector('#close-settings').click()`, planWin);
      await js(`(() => { document.querySelector('#text').value = '随便'; })()`, planWin);
      await click('#run', planWin);
      check(await waitFor(() => js(`document.querySelector('#error').textContent.includes('还没有填 API Key')`, planWin)), 'AI 安排：没填 Key 时说清楚，给「打开设置」');
      planWin.close();
    }

    // ---------------------------------------------------------------- AI 对话、资源监控
    process.stdout.write('AI 对话、资源监控\n');
    await js(`window.floattodo.act('setFilter', 'all')`);
    const sysMon = ctx.systemMonitor();
    // 资源监控：本机 + 一台假的服务器（test/fake-ssh.js 冒充 ssh）
    check(await waitFor(() => js(`(() => { const m = [...document.querySelectorAll('#monitors .machine')]; return m.length === 2 && m.every((x) => !x.querySelector('.m-note') && x.querySelectorAll('.gauge').length === 3); })()`), 10000),
      '资源监控：本机和服务器各一行，都有 CPU、内存、磁盘');
    const server = '[data-machine-row="fake-host"]';
    const details = (row) => js(`document.querySelector('${row} .m-details')?.textContent || ''`);
    const uses = (row) => js(`[...document.querySelectorAll('${row} .m-use')].map((x) => [...x.children].map((c) => c.textContent).join('|'))`);
    check(await js(`(document.querySelector('${server} .m-gpu')?.textContent || '').includes('GPU 35%')
      && [...document.querySelectorAll('${server} .g-label')].map((x) => x.textContent).join() === 'CPU,内存,/home'`),
    '资源监控：服务器显示主目录所在的盘和显卡');
    check(await js(`!document.querySelector('#mine-label').hidden && document.querySelector('#mine-label').textContent.includes('我的待办')`), '资源监控下面接着是「我的待办」');
    await click('[data-machine="fake-host"][data-res="cpu"]');
    check(await waitFor(async () => (await details(server)).includes('64 核 · 负载 3.20') && (await details(server)).includes('占得最多的用户')
      && JSON.stringify(await uses(server)) === JSON.stringify(['alice|13 核|20%', 'bob|0.2 核|0.3%'])),
    '资源监控：点 CPU 看核数、负载和各用户用了多少');
    check(await js(`document.querySelector('[data-machine="fake-host"][data-res="cpu"]').classList.contains('sel')`), '资源监控：点开的那个数高亮');
    await click('[data-machine="fake-host"][data-res="memory"]');
    check(await waitFor(async () => (await details(server)).includes('内存 57.2 GB / 95.4 GB') && (await uses(server))[0] === 'alice|40%|38.1 GB'),
      '资源监控：点内存换成看各用户占的内存');
    await click('[data-machine="fake-host"][data-res="disk"]');
    check(await waitFor(() => js(`[...document.querySelectorAll('${server} .m-disk .d-pct')].map((x) => x.textContent + (x.classList.contains('c-red') ? '!' : '')).join() === '92%!,20%'`))
      && (await uses(server)).length === 0, '资源监控：点磁盘看每块盘（占用高的标红），不按人算');
    await click('[data-machine="fake-host"][data-res="gpu"]');
    check(await waitFor(async () => (await details(server)).includes('在用显卡的用户') && JSON.stringify(await uses(server)) === JSON.stringify(['alice|35% · 卡 0|900 MB'])),
      '资源监控：点显卡那一行看谁在用显卡');
    await click('[data-machine="fake-host"][data-res="gpu"]');
    check(await waitFor(() => js(`!document.querySelector('${server} .m-details')`)), '资源监控：再点一下收起');
    // 本机：点开才统计各程序（Mac 上开发时用 ps）
    check(!sysMon.wantsPrograms, '资源监控：本机详情没开时不统计各程序');
    await click('[data-machine="local"][data-res="name"]');
    check(await waitFor(async () => sysMon.wantsPrograms && (await details('[data-machine-row="local"]')).includes('占得最多的程序')
      && (await uses('[data-machine-row="local"]')).length > 0, 8000), '资源监控：点本机的名字看 CPU，列出占得最多的程序');
    await click('[data-machine="local"][data-res="memory"]');
    check(await waitFor(async () => (await details('[data-machine-row="local"]')).includes('内存 ') && (await uses('[data-machine-row="local"]')).length > 0),
      '资源监控：本机点内存看各程序占的内存');
    await click('[data-machine="local"][data-res="memory"]');
    check(await waitFor(() => !sysMon.wantsPrograms), '资源监控：收起本机详情后不再统计各程序');
    await click('[data-fold="system"]');
    check(await waitFor(() => ctx.settings.foldSystem === true && js(`!document.querySelector('[data-mon="system"] .machine') && document.querySelector('[data-fold="system"]').textContent.startsWith('资源监控 · CPU')`)),
      '资源监控：折叠后只剩一行标题，写着本机的三个数');
    await click('[data-fold="system"]');
    check(await waitFor(() => !ctx.settings.foldSystem && js(`document.querySelectorAll('#monitors .machine').length === 2`)), '资源监控：再点一下展开');

    // AI 对话：在临时文件夹里模拟一个 Claude 对话
    const aiHome = path.join(ctx.dataDir, 'ai-home');
    const sessionFile = path.join(aiHome, '.claude', 'sessions', `${process.pid}.json`);
    const writeSession = (fields) => fs.writeFileSync(sessionFile, JSON.stringify({ pid: process.pid, sessionId: 'ui-1', name: '界面测试的对话', statusUpdatedAt: Date.now(), entrypoint: 'cli', ...fields }));
    const aiRow = `document.querySelector('[data-ai="claude:ui-1"]')`;
    check(await waitFor(() => js(`document.querySelector('[data-mon="ai"] .mon-empty')?.textContent === '没有进行中的对话'`)), 'AI 对话：一开始没有对话');
    writeSession({ status: 'busy', statusUpdatedAt: Date.now() - 60000 });
    check(await waitFor(() => js(`(${aiRow}?.textContent || '').includes('进行中') && document.querySelector('#ai-badge.running')?.textContent === '1'
      && document.querySelector('[data-fold="ai"]').textContent === 'AI 对话 · 1 个进行中'`), 8000), 'AI 对话：Claude 对话在跑，标题栏显示 1 个进行中');
    const alertBefore = await js(`({ flashes: window.__floattodo.ui.flashes, sounds: window.__floattodo.ui.sounds })`);
    writeSession({ status: 'busy', waitingFor: 'permission prompt' });
    check(await waitFor(() => js(`${aiRow}?.classList.contains('bg-orange') && (${aiRow}.textContent || '').includes('等你处理') && document.querySelector('#ai-badge.alert.bg-orange')?.textContent === '1'`), 8000),
      'AI 对话：卡住等你时那一行变橙色，标题栏出现铃铛和数量');
    check(await waitFor(() => js(`window.__floattodo.ui.flashes > ${alertBefore.flashes} && window.__floattodo.ui.sounds > ${alertBefore.sounds} && document.querySelector('#flash').classList.contains('orange')`)),
      'AI 对话：边框闪几下、响一声');
    await click('#collapse');
    check(await waitFor(() => js(`document.querySelector('#collapsed-title').textContent === 'Claude 等你处理：界面测试的对话' && document.querySelector('#collapsed-title').classList.contains('alert-orange')`)),
      'AI 对话：浮窗收起时标题上写着哪个对话在等你');
    await click('#collapse');
    await waitFor(() => !ctx.settings.collapsed);
    await click('[data-ai-ack]');
    check(await waitFor(() => js(`!document.querySelector('[data-ai-ack]') && !document.querySelector('#ai-badge.alert') && !${aiRow}.classList.contains('bg-orange')`)), 'AI 对话：「知道了」以后提醒清掉');
    writeSession({ status: 'busy' });
    await waitFor(() => js(`(${aiRow}?.textContent || '').includes('进行中')`), 8000);
    writeSession({ status: 'idle' });
    check(await waitFor(() => js(`${aiRow}?.classList.contains('bg-green') && (${aiRow}.textContent || '').includes('已结束') && document.querySelector('#ai-badge.alert.bg-green')?.textContent === '1'`), 8000),
      'AI 对话：一轮结束时那一行变绿「已结束」');
    await click('[data-ai="claude:ui-1"]');
    check(await waitFor(() => js(`${aiRow} && !${aiRow}.classList.contains('bg-green') && ${aiRow}.classList.contains('quiet') && !document.querySelector('#ai-badge.alert')`)),
      'AI 对话：点一下那一行就标为已看（淡一点，还在列表里留一会儿）');
    // Antigravity：数据库（在浮窗的后台线程里读它的拷贝）
    const agDir = path.join(aiHome, '.gemini', 'antigravity');
    fs.mkdirSync(agDir, { recursive: true });
    const { DatabaseSync } = require('node:sqlite');
    const agdb = new DatabaseSync(path.join(agDir, 'conversation_summaries.db'));
    const utc = new Date().toISOString().replace('T', ' ').replace('Z', '+00:00');
    agdb.exec(`CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, step_count INTEGER, last_modified_time TEXT, status TEXT);
      INSERT INTO conversation_summaries VALUES ('ag-1', '搭建分析流程', 7, '${utc}', 'CASCADE_RUN_STATUS_RUNNING');`);
    agdb.close();
    check(await waitFor(() => js(`(document.querySelector('[data-ai="antigravity:ag-1"]')?.textContent || '').includes('第 7 步')`), 8000)
      && eq(fs.readdirSync(agDir), ['conversation_summaries.db']), 'AI 对话：Antigravity 的对话也看得到，不在它的文件夹里留下文件');
    check(await waitFor(() => js(`(document.querySelector('[data-mon="ai"] .ai-usage [data-usage="antigravity"]')?.textContent || '').startsWith('Antigravity今天 1 个对话 · ')
      && !document.querySelector('[data-usage="claude"]') && !document.querySelector('[data-usage="codex"]')`), 8000)
      && fs.existsSync(path.join(ctx.dataDir, 'ai-usage.json')), 'AI 用量：这一栏顶上写着 Antigravity 今天的对话数；步数起点存进浮窗自己的数据文件夹；没装的工具不显示');
    const planFile = planCandidates(aiHome, {})[0];
    fs.mkdirSync(path.dirname(planFile), { recursive: true });
    fs.writeFileSync(planFile, JSON.stringify({ version: 2, samples: [{ t: Date.now() - 3 * 3600000, org: 'a', u: { sd: 37 } }] }));
    const claudeShown = await waitFor(() => js(`/^Claude3 小时前每周37%最晚 .+ 重置$/.test(document.querySelector('[data-usage="claude"]')?.textContent || '')
      && document.querySelectorAll('[data-usage="claude"] .gauge').length === 2`), 8000);
    check(claudeShown, `AI 用量：Claude 应用存了用量以后，Claude 那一行显示每周用了百分之几、最晚几点重置，工具名下面写多久以前查的：${await js(`document.querySelector('[data-usage="claude"]')?.textContent`)}`);
    // Antigravity 开着时问它的本机服务要额度（这里是测试自己开的假服务）
    const agServer = http.createServer((req, res) => {
      res.writeHead(req.headers['x-codeium-csrf-token'] === 'ui-token' ? 200 : 403, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ userStatus: { cascadeModelConfigData: { clientModelConfigs: [
        { label: 'Gemini 4 Neon (High)', quotaInfo: { remainingFraction: 0.25, resetTime: new Date(Date.now() + 20 * 3600000).toISOString() } },
        { label: 'Claude Opus 5.5 (Low)', quotaInfo: { remainingFraction: 1, resetTime: new Date(Date.now() + 3600000).toISOString() } },
      ] } } }));
    });
    await new Promise((resolve) => agServer.listen(0, '127.0.0.1', resolve));
    fs.mkdirSync(path.join(agDir, 'daemon'), { recursive: true });
    fs.writeFileSync(path.join(agDir, 'daemon', `hub_${process.pid}.json`),
      JSON.stringify({ csrfToken: 'ui-token', httpPort: agServer.address().port, httpsPort: 1, lsVersion: '1', pid: process.pid }));
    const agShown = await waitFor(() => js(`(document.querySelector('[data-usage="antigravity"]')?.textContent || '').startsWith('AntigravityGemini75%') && (document.querySelector('[data-usage="antigravity"]')?.textContent || '').endsWith('重置Claude0%')
      && document.querySelectorAll('[data-usage="antigravity"] .gauge').length === 2
      && (document.querySelector('[data-usage="antigravity"]')?.title || '').includes('Gemini 还剩 25%')`), 8000);
    agServer.close();
    check(agShown, `AI 用量：Antigravity 开着时，那一行换成各组模型的额度：${await js(`document.querySelector('[data-usage="antigravity"]')?.textContent`)}`);
    await click('[data-fold="ai"]');
    check(await waitFor(() => ctx.settings.foldAI === true && js(`!document.querySelector('[data-mon="ai"] .ai-row') && !document.querySelector('.ai-usage') && document.querySelector('[data-fold="ai"]').textContent === 'AI 对话 · 1 个进行中'`)),
      'AI 对话：折叠后只留下没看过的提醒（现在没有），用量也收起来');
    await click('[data-fold="ai"]');
    await waitFor(() => !ctx.settings.foldAI);

    // ⋯ 菜单里的开关
    await js(`window.floattodo.act('setShowAI', false)`);
    check(await waitFor(() => ctx.settings.showAI === false && js(`!document.querySelector('[data-mon="ai"]') && !document.querySelector('#ai-badge').textContent`)), '菜单：关掉「显示 AI 对话」');
    await js(`window.floattodo.act('setShowSystem', false)`);
    check(await waitFor(() => ctx.settings.showSystem === false && sysMon.links.length === 0 && js(`document.querySelector('#monitors').innerHTML === '' && document.querySelector('#mine-label').hidden`)),
      '菜单：关掉「显示资源监控」，和服务器的连接也断开');
    await js(`window.floattodo.act('setShowAI', true)`);
    await js(`window.floattodo.act('setShowSystem', true)`);
    check(await waitFor(() => js(`!!document.querySelector('[data-mon="ai"]') && document.querySelectorAll('#monitors .machine').length === 2`), 8000), '菜单：再打开，两栏都回来');
    const files = ctx.editServers();
    check(files.length === 2 && files.every((f) => fs.existsSync(f)) && fs.readFileSync(files[1], 'utf8').trim().replace(/\s/g, '') === '[]',
      '「编辑服务器列表…」：在数据文件夹里放一份空的 servers.json 和填写说明');

    // 同步窗口
    const syncWin = ctx.openSyncWindow();
    watchErrors(syncWin);
    await ctx.waitRendered(syncWin);
    const sjs = (code) => js(code, syncWin);
    const fill = (selector, value) => sjs(`(() => { const el = document.querySelector(${JSON.stringify(selector)}); el.value = ${JSON.stringify(value)}; el.dispatchEvent(new Event('input')); return true; })()`);
    const syncMessage = async () => {
      await waitFor(() => sjs(`!window.__sync.page.busy && !!window.__sync.page.message`), 15000);
      return sjs(`document.querySelector('#message').hidden ? '' : document.querySelector('#message').textContent`);
    };
    const chinese = (text) => /[\u4e00-\u9fff]/.test(text);
    check(await sjs(`!document.querySelector('#setup').hidden && document.querySelector('#connected').hidden && document.querySelector('#join').disabled && document.querySelector('#create').disabled`),
      '同步：还没连上时显示「加入」和「新建同步」，没填时按钮是灰的');
    await fill('#link', 'floattodo://pair?u=x');
    check(await sjs(`!document.querySelector('#join').disabled`), '同步：粘贴了链接，「加入」就能点');
    await click('#join', syncWin);
    let said = await syncMessage();
    check(chinese(said) && !ctx.sync().isConnected, `同步：链接不对，用中文说哪里不对（${said}）`);
    await fill('#server', 'http://example.com');
    await click('#create', syncWin);
    said = await syncMessage();
    check(chinese(said) && !ctx.sync().isConnected, `同步：外网的地址不是 https，不让连（${said}）`);
    const closedPort = await new Promise((resolve) => {
      const s = http.createServer();
      s.listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => resolve(port)); });
    });
    await fill('#server', `http://127.0.0.1:${closedPort}`);
    await click('#create', syncWin);
    said = await syncMessage();
    check(chinese(said) && !ctx.sync().isConnected && await sjs(`!document.querySelector('#create').disabled`), `同步：服务器连不上，说清楚原因，按钮恢复（${said}）`);

    const script = path.join(__dirname, '..', '..', 'server', 'floattodo_sync.py');
    const py = fs.existsSync(script) ? python() : null;
    if (!py) {
      process.stdout.write('  skip  同步：没找到 server/floattodo_sync.py 或 Python，跳过连真服务器的那几步\n');
    } else {
      const serverData = fs.mkdtempSync(path.join(os.tmpdir(), 'floattodo-sync-server-'));
      const peerDir = fs.mkdtempSync(path.join(os.tmpdir(), 'floattodo-sync-peer-'));
      temporary.push(serverData, peerDir);
      spawnSync(py, ['-I', script, 'allow-spaces', '--data', serverData, '1']);
      const port = 18000 + Math.floor(Math.random() * 2000);
      syncServer = spawn(py, ['-I', script, 'serve', '--data', serverData, '--port', String(port)], { stdio: 'ignore' });
      const base = `http://127.0.0.1:${port}`;
      const up = await waitFor(async () => { try { return (await fetch(base + '/v1/health')).ok; } catch { return false; } }, 10000);
      check(up, '同步：本机起了一个测试用的同步服务');

      await fill('#server', base);
      await click('#create', syncWin);
      check(await waitFor(() => sjs(`!document.querySelector('#connected').hidden && document.querySelector('#setup').hidden`), 10000) && ctx.sync().isConnected,
        '同步：填地址点「新建同步」，连上了');
      check(await waitFor(() => sjs(`document.querySelector('#status-title').textContent.startsWith('已同步') && document.querySelectorAll('#devices .device').length === 1 && !!document.querySelector('#devices .tag')`), 10000),
        '同步：显示「已同步」，设备列表里有「本机」');

      await click('#add-device', syncWin);
      check(await waitFor(() => sjs(`!document.querySelector('#pairing').hidden && !!document.querySelector('#qr svg') && document.querySelector('#add-device').hidden && document.querySelector('#expiry').textContent.includes('前有效')`), 8000),
        '同步：「添加设备…」出二维码和有效时间');
      await click('#copy', syncWin);
      await waitFor(() => !!ctx.copiedLink());
      const link = ctx.copiedLink();
      check(link.startsWith('floattodo://pair?') && link === ctx.sync().pairing.link && await sjs(`document.querySelector('#copy').textContent === '已复制'`),
        '同步：「复制配对链接」（测试时不动系统剪贴板）');

      // 另一台设备（在这里用同一套代码扮演）用这个链接加入
      const peerStore = new TodoStore(peerDir);
      peerStore.add('手机上的待办');
      peer = new SyncEngine({
        store: peerStore, secrets: new FileSecretStore(path.join(peerDir, 'sync-secrets.json')), fetch: globalThis.fetch,
        deviceName: 'iPhone', pollWait: 3, debounce: 100,
      });
      let joined = true;
      try { await peer.join(link); } catch (error) { joined = error; }
      check(joined === true, `同步：另一台设备用配对链接加入${joined === true ? '' : '：' + joined.message}`);
      const mine = store.items.map((i) => i.title);
      check(await waitFor(() => mine.every((t) => peerStore.items.some((i) => i.title === t)), 10000), `同步：另一台设备收到这边的 ${mine.length} 条待办`);
      check(await waitFor(() => !!item('手机上的待办') && js(`!!${rowSelector('手机上的待办')}`), 10000), '同步：那边的待办出现在浮窗里');
      check(await waitFor(() => sjs(`document.querySelectorAll('#devices .device').length === 2 && document.querySelector('#devices').textContent.includes('iPhone')`), 10000),
        '同步：那台设备一传东西过来，设备列表就多了它');
      await click('#pair-done', syncWin);
      check(await waitFor(() => sjs(`document.querySelector('#pairing').hidden && !document.querySelector('#add-device').hidden`)) && !ctx.sync().pairing,
        '同步：点「完成」收起二维码');

      store.add('电脑上刚加的');
      check(await waitFor(() => peerStore.items.some((i) => i.title === '电脑上刚加的'), 10000), '同步：这边加一条，几秒内传过去');
      peerStore.toggle(peerStore.items.find((i) => i.title === '电脑上刚加的').id);
      check(await waitFor(() => item('电脑上刚加的') && item('电脑上刚加的').done, 10000), '同步：那边打勾，这边也勾上');

      ctx.setSyncConfirm(false);
      await sjs(`document.querySelector('#devices [data-remove]').click()`);
      await sleep(800);
      check(await sjs(`document.querySelectorAll('#devices .device').length === 2`) && peer.isConnected, '同步：「移出」选了取消，什么都不变');
      ctx.setSyncConfirm(true);
      await sjs(`document.querySelector('#devices [data-remove]').click()`);
      check(await waitFor(() => sjs(`document.querySelectorAll('#devices .device').length === 1`), 8000), '同步：确定「移出」，那台设备从列表里消失');
      check(await waitFor(() => peer.phase.kind === 'revoked', 15000), '同步：被移出的设备知道自己被移出了');

      ctx.setSyncConfirm(false);
      await click('#disconnect', syncWin);
      await sleep(600);
      check(ctx.sync().isConnected && await sjs(`document.querySelector('#setup').hidden`), '同步：「断开同步…」选了取消，还连着');
      ctx.setSyncConfirm(true);
      const count = store.items.length;
      await click('#disconnect', syncWin);
      check(await waitFor(() => sjs(`!document.querySelector('#setup').hidden && document.querySelector('#connected').hidden`), 10000) && !ctx.sync().isConnected
        && store.items.length === count && !fs.existsSync(path.join(ctx.dataDir, 'sync.json')),
        '同步：确定断开，回到没连上的样子，待办都还在');
    }
    syncWin.close();
    check(await waitFor(() => !ctx.syncWin()), '同步：关掉窗口');

    check(errors.length === 0, `界面没有报错${errors.length ? '：' + errors.join(' / ') : ''}`);
  } catch (error) {
    check(false, '测试中途出错：' + (error && error.stack || error));
  } finally {
    if (stub) stub.server.close();
    if (peer) peer.stop();
    if (syncServer && syncServer.exitCode == null) syncServer.kill();
    for (const dir of temporary) fs.rmSync(dir, { recursive: true, force: true });
  }

  process.stdout.write(`\n${failures.length ? 'FAIL' : 'PASS'}：${passed} 项通过，${failures.length} 项没通过\n`);
  for (const f of failures) process.stdout.write(`  ✗ ${f}\n`);
  return failures.length ? 1 : 0;
}

module.exports = { runUITest };
