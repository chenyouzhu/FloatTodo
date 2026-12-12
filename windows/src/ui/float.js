'use strict';
// 浮窗的界面：按主程序给的清单（state）画出来，点了什么就告诉主程序（api.act / api.menu）。

const api = window.floattodo;
const $ = (selector, root = document) => root.querySelector(selector);
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const colorVar = (color) => `var(--c-${/^[a-z]+$/.test(color || '') ? color : 'gray'})`;
const pad = (n) => String(n).padStart(2, '0');

let state = null;
let monitors = { ai: null, system: null };
/** 资源监控里每台机器点开看的是哪一样：机器 id → 'cpu' | 'gpu' | 'memory' | 'disk'。 */
const expandedMachines = new Map();
let expandApplied = false;
let programsShown = false;
const rowsById = new Map();
/** 子项：id → { node, parent（上一级的 id）, level（2 或 3）, locked（待办已经勾掉了） }。 */
const subNodes = new Map();
const MAX_LEVEL = 3;
const ui = {
  editing: null, // 正在改标题的那条（待办或子项）的 id
  subComposer: null, // 正在加子项：{ parent, after }（after：接在这一条后面，null 就放在最后）
  subDraft: '',
  focusComposer: false,
  rendering: false,
  openDone: new Set(), // 已完成的待办里点开看子项的
  dueCard: null, // { target: id | 'new', element }
  managing: false,
  confirmDelete: null,
  pending: { category: null, urgent: false, due: null, dueKind: 'plan', label: '' },
  dragId: null,
  flash: new Set(),
  flashes: 0, // 边框闪过几次、响过几声（给界面测试看）
  sounds: 0,
};

// ---------------------------------------------------------------------------
// 画

function render() {
  if (!state) return;
  renderHeader();
  renderChips();
  renderManager();
  if (!ui.editing) renderList();
  renderPending();
}

function renderHeader() {
  document.body.classList.toggle('collapsed', !!state.ui.collapsed);
  $('#date').textContent = state.headerDate;
  const title = $('#collapsed-title');
  // 收起时，没看过的 AI 提醒优先显示在标题上。
  const alert = monitors.ai && monitors.ai.collapsedAlert;
  title.textContent = alert ? alert.text : state.collapsedTitle.text;
  title.classList.toggle('overdue', !alert && !!state.collapsedTitle.overdue);
  title.classList.toggle('alert-green', !!alert && alert.color === 'green');
  title.classList.toggle('alert-orange', !!alert && alert.color === 'orange');
  $('#overdue').textContent = state.overdueCount ? String(state.overdueCount) : '';
  $('#progress-text').textContent = state.total ? `${state.done}/${state.total}` : '';
  $('#progress-bar').style.width = state.total ? `${(state.done / state.total) * 100}%` : '0';
  const collapse = $('#collapse');
  collapse.innerHTML = icon(state.ui.collapsed ? 'chevronDown' : 'chevronUp');
  collapse.title = state.ui.collapsed ? '展开' : '收起';
  $('#more').innerHTML = icon('more');
}

function renderChips() {
  const f = state.filter;
  const chip = (filter, inner, cls = '', style = '') =>
    `<button class="chip ${cls} ${f === filter ? 'active' : ''}" data-filter="${esc(filter)}" ${style}>${inner}</button>`;
  let html = chip('all', '全部');
  for (const c of state.categories) {
    html += chip(`cat:${c.id}`, `<span class="dot"></span>${esc(c.name)}${c.count ? `<span class="count">${c.count}</span>` : ''}`,
      '', `style="--c:${colorVar(c.color)}" title="只看「${esc(c.name)}」"`);
  }
  if (state.urgentCount || f === 'urgent') html += chip('urgent', `${icon('flagFill')}紧急<span class="count">${state.urgentCount}</span>`, 'urgent');
  if (state.scheduleCount || f === 'schedule') html += chip('schedule', `${icon('calendar')}日程<span class="count">${state.scheduleCount}</span>`, 'schedule');
  html += `<button class="chip plain" data-manage title="管理类型">${icon('sliders')}</button>`;
  $('#chips').innerHTML = html;
}

function section(iconName, title, count, extra = '', cls = '') {
  return `<div class="section ${cls}">${iconName ? icon(iconName) : ''}<span>${esc(title)}</span>`
    + `${count != null ? `<span class="count">${count}</span>` : ''}<span class="rule"></span>${extra}</div>`;
}

function rowHTML(r, { showTag = true, peer = '' } = {}) {
  const c = r.category;
  const style = c ? `style="--c:${colorVar(c.color)}"` : '';
  let due = '';
  if (r.due) {
    const tip = r.done ? '' : (r.dueKind === 'deadline' ? '截止日期，点击更改' : '安排的时间，点击更改');
    due = `<button class="due state-${r.done ? 'none' : r.due.state || 'upcoming'}" data-act="dueMenu" title="${tip}">${icon(r.due.symbol)}<span>${esc(r.due.text)}</span></button>`;
  }
  const status = (showTag && c ? `<span class="pill">${esc(c.name)}</span>` : '')
    + (r.urgent ? `<span class="flag" title="紧急">${ICON.flagFill}</span>` : '')
    + (r.daily ? `<span class="daily" title="每天重复">${ICON.repeat}</span>` : '');
  const subs = r.progress ? progressHTML(r.progress, expanded(r), 'subs') : '';
  let actions = '';
  if (!r.done) {
    actions += `<button class="act" data-act="addSub" title="添加子项">${icon('plus')}</button>`;
    actions += `<button class="act ${r.urgent ? 'on-red' : ''}" data-act="urgent" title="${r.urgent ? '取消紧急' : '标为紧急'}">${icon(r.urgent ? 'flagFill' : 'flag')}</button>`;
    actions += `<button class="act ${c ? 'tinted' : ''}" data-act="category" title="${c ? `类型：${esc(c.name)}，点击更改` : '选择类型'}">${icon(c ? 'tagFill' : 'tag')}</button>`;
    actions += `<button class="act ${r.due ? `state-${r.due.state}` : ''}" data-act="dueMenu" title="${r.due ? '更改时间' : '安排一个时间'}">${icon(r.due ? 'calendarClock' : 'calendar')}</button>`;
  }
  actions += `<button class="act ${r.daily ? 'on-accent' : ''}" data-act="daily" title="${r.daily ? '取消每天重复' : '设为每天重复'}">${icon('repeat')}</button>`;
  actions += `<button class="act" data-act="delete" title="删除">${icon('x')}</button>`;
  const classes = ['row', r.done ? 'done' : '', ui.flash.has(r.id) ? 'flash' : ''].join(' ');
  const drag = r.sortable ? `draggable="true" data-sortable="1" data-peer="${esc(peer)}"` : '';
  return `<div class="${classes}" data-id="${r.id}" ${drag} ${style}>`
    + (c ? '<span class="stripe"></span>' : '')
    + `<button class="check ${c ? 'tinted' : ''}" data-act="toggle" title="${r.done ? '标记为未完成' : '标记为完成'}">${icon(r.done ? 'checked' : 'circle')}</button>`
    + `<div class="body"><div class="title" data-act="edit" title="${r.done ? '' : '点击修改，拖动排序，右键看更多'}">${esc(r.title)}</div>`
    + (due || subs ? `<div class="meta">${due}${subs}</div>` : '') + '</div>'
    + `<div class="status">${status}</div><div class="actions">${actions}</div></div>`
    + subListHTML(r);
}

// ---------------------------------------------------------------------------
// 子项：待办下面最多再分两层（待办 → 子项 → 子项的子项）。子项都勾完了，上一级自动勾上。

/** 已完成的待办默认收起子项（点「几/几」才打开）；没完成的看它自己有没有收起。 */
const expanded = (r) => (r.done ? ui.openDone.has(r.id) : !r.folded);
/** 子项的勾选圆圈：第二级对齐待办的文字，每深一级往里缩 20。 */
const leading = (level) => 36 + (level - 2) * 20;

function levelOf(id) {
  if (rowsById.has(id)) return 1;
  const s = subNodes.get(id);
  return s ? s.level : null;
}
function lockedOf(id) {
  const r = rowsById.get(id);
  if (r) return r.done;
  const s = subNodes.get(id);
  return s ? s.locked : true;
}
function canAddChild(id) {
  const level = levelOf(id);
  return level != null && level < MAX_LEVEL && !lockedOf(id);
}
function childrenOf(id) {
  const r = rowsById.get(id);
  if (r) return r.children || [];
  const s = subNodes.get(id);
  return s ? s.node.children : [];
}
function foldedOf(id) {
  const r = rowsById.get(id);
  if (r) return r.folded;
  const s = subNodes.get(id);
  return s ? s.node.folded : false;
}

function rememberSubs(list, parent, level, locked) {
  for (const node of list || []) {
    subNodes.set(node.id, { node, parent, level, locked });
    rememberSubs(node.children, node.id, level + 1, locked);
  }
}

/** 「2/5 ⌄」：子项做完了几条，点一下收起或展开。 */
function progressHTML(p, open, act) {
  const tip = `${open ? '收起子项' : '展开子项'}（做完 ${p.done} 项，共 ${p.total} 项）`;
  return `<button class="subs ${p.done === p.total ? 'complete' : ''}" data-${act === 'subs' ? 'act' : 'sub-act'}="${act}" title="${tip}" aria-label="${open ? '收起子项' : '展开子项'}">`
    + `${icon('checklist')}<span>${p.done}/${p.total}</span>${icon(open ? 'chevronDown' : 'chevronRight', 'chev')}</button>`;
}

function subListHTML(r) {
  const composing = ui.subComposer && levelOf(ui.subComposer.parent) != null && subOwner(ui.subComposer.parent) === r.id;
  if (!expanded(r) || (!(r.children || []).length && !composing)) return '';
  const style = r.category ? `style="--c:${colorVar(r.category.color)}"` : '';
  return `<div class="sub-list" data-item="${r.id}" ${style}>${nodesHTML(r.children || [], r.id, 2, r.done)}</div>`;
}

/** 这一条（待办或子项）属于哪一条待办。 */
function subOwner(id) {
  let current = id;
  while (subNodes.has(current)) current = subNodes.get(current).parent;
  return rowsById.has(current) ? current : null;
}

function composerAt(parent, after) {
  const c = ui.subComposer;
  return !!c && c.parent === parent && (c.after || null) === (after || null);
}

function nodesHTML(list, parent, level, locked) {
  let html = '';
  for (const node of list) {
    html += subRowHTML(node, level, locked);
    if (node.children.length && !node.folded) html += nodesHTML(node.children, node.id, level + 1, locked);
    else if (ui.subComposer && ui.subComposer.parent === node.id) html += composerHTML(level + 1);
    // 「在下面加一项」：输入框紧跟在这一条（和它的子项）后面。
    if (composerAt(parent, node.id)) html += composerHTML(level);
  }
  if (composerAt(parent, null)) html += composerHTML(level);
  return html;
}

function subRowHTML(node, level, locked) {
  const canAdd = !locked && level < MAX_LEVEL;
  let actions = '';
  if (!locked) {
    if (canAdd) actions += `<button class="act" data-sub-act="addSub" title="在这一项下面加子项">${icon('plus')}</button>`;
    actions += `<button class="act" data-sub-act="delete" title="删除这一项">${icon('x')}</button>`;
  }
  return `<div class="sub ${node.done ? 'done' : ''} ${locked ? 'locked' : ''}" data-sub="${node.id}" data-level="${level}" style="padding-left:${leading(level)}px">`
    + `<button class="sub-check" data-sub-act="toggle" title="${node.done ? '标记为未完成' : '标记为完成'}">${icon(node.done ? 'checked' : 'circle')}</button>`
    + `<div class="sub-title" data-sub-act="edit" title="${locked ? '' : '点击修改；右键可以加子项、调整层级'}">${esc(node.title)}</div>`
    + (node.progress ? progressHTML(node.progress, !node.folded, 'fold') : '')
    + (actions ? `<div class="actions">${actions}</div>` : '')
    + '</div>';
}

function composerHTML(level) {
  const hint = level < MAX_LEVEL ? '子项，回车添加，Tab 缩进' : '子项，回车添加';
  return `<div class="sub composer" style="padding-left:${leading(level)}px"><span class="sub-check">${icon('circleDashed')}</span>`
    + `<input class="sub-input" placeholder="${hint}" spellcheck="false" maxlength="500" `
    + `title="回车添加并接着输入下一项；Tab 放到上一项下面，Shift+Tab 回到上一级；Esc 结束"></div>`;
}

/** 在 parent（待办或子项）下面开始输入新的子项（after：接在这一条后面）。 */
async function beginSubItem(parent, after = null) {
  if (!canAddChild(parent)) return;
  ui.subComposer = { parent, after };
  ui.subDraft = '';
  ui.focusComposer = true;
  if (foldedOf(parent)) await api.act('setFolded', parent, false);
  renderList();
}

function closeComposer() {
  if (!ui.subComposer) return;
  ui.subComposer = null;
  ui.subDraft = '';
  renderList();
}

/** 收起或展开一条待办的子项。已完成的只在界面上打开看看，不改清单。 */
function toggleExpanded(r) {
  if (!r) return;
  if (r.done) {
    if (ui.openDone.has(r.id)) ui.openDone.delete(r.id); else ui.openDone.add(r.id);
    renderList();
  } else {
    api.act('setFolded', r.id, !r.folded);
  }
}

/** 回车：加上，接着输下一项。 */
async function submitSub(input) {
  const target = ui.subComposer;
  if (!target) return;
  const text = input.value.replace(/\s*\n\s*/g, ' ').trim();
  if (!text) { closeComposer(); return; }
  input.value = '';
  ui.subDraft = '';
  ui.focusComposer = true;
  const id = await api.act('addSub', text, target.parent, target.after);
  // 接在某一项后面输入时，下一项接在刚加的这一项后面。
  if (id && target.after != null && ui.subComposer === target) {
    ui.subComposer = { parent: target.parent, after: id };
    ui.focusComposer = true;
    if (!ui.editing) renderList();
  }
}

/** Tab：放到上面那一项下面，当它的子项。Shift+Tab：回到上一级，接在原来的上一级后面写。 */
async function moveComposer(input, outward) {
  const target = ui.subComposer;
  if (!target) return;
  ui.subDraft = input.value;
  let next = null;
  if (outward) {
    const s = subNodes.get(target.parent);
    if (s) next = { parent: s.parent, after: target.parent };
  } else {
    const list = childrenOf(target.parent);
    const above = target.after || (list.length ? list[list.length - 1].id : null);
    if (above && canAddChild(above)) next = { parent: above, after: null };
  }
  if (!next) {
    const row = input.closest('.composer');
    row.classList.remove('nope');
    void row.offsetWidth;
    row.classList.add('nope');
    return;
  }
  ui.subComposer = next;
  ui.focusComposer = true;
  if (!outward && foldedOf(next.parent)) await api.act('setFolded', next.parent, false);
  renderList();
}

/** 点到别处：写了字的先加上，再收起输入框。切到别的窗口时不算。 */
function composerBlurred(input) {
  if (ui.rendering) return;
  const target = ui.subComposer;
  setTimeout(() => {
    if (document.activeElement === input || ui.subComposer !== target) return;
    const text = input.value.replace(/\s*\n\s*/g, ' ').trim();
    ui.subComposer = null;
    ui.subDraft = '';
    if (text) api.act('addSub', text, target.parent, target.after);
    else if (!ui.editing) renderList();
  }, 0);
}

function beginSubEdit(id) {
  const s = subNodes.get(id);
  const element = $(`.sub[data-sub="${id}"]`, $('#list'));
  if (!s || s.locked || !element || ui.editing) return;
  ui.editing = id;
  element.classList.add('editing');
  const title = $('.sub-title', element);
  const box = document.createElement('textarea');
  box.className = 'edit';
  box.rows = 1;
  box.value = s.node.title;
  title.replaceWith(box);
  autosize(box);
  box.focus();
  box.setSelectionRange(box.value.length, box.value.length);
  let finished = false;
  const finish = async (commit) => {
    if (finished) return;
    finished = true;
    ui.editing = null;
    const value = box.value.replace(/\s*\n\s*/g, ' ').trim();
    if (commit && value !== s.node.title) await api.act('renameSub', id, value);
    else render();
  };
  box.addEventListener('input', () => autosize(box));
  box.addEventListener('keydown', (event) => {
    if (event.isComposing || event.keyCode === 229) return;
    if (event.key === 'Enter') { event.preventDefault(); finish(true); }
    if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); finish(false); }
  });
  box.addEventListener('blur', () => finish(true));
}

function emptyHTML() {
  return `<div class="empty"><b>还没有待办。</b><br>在下面输入一条，回车加上。<br>可以顺手写：<code>#实验</code> 归类，<code>!!</code> 标紧急，`
    + `<code>@明天 14:00-16:00</code> 安排时间，<code>@周五前</code> 定截止日期。<br>`
    + `一次要安排好几件事，点输入栏的 ✦ 让 AI 帮你拆。<br>${esc(state.ui.hotkey)} 随时叫出浮窗。</div>`;
}

function renderList() {
  rowsById.clear();
  subNodes.clear();
  const remember = (list) => list.forEach((r) => {
    rowsById.set(r.id, r);
    rememberSubs(r.children, r.id, 2, r.done);
  });
  let html = '';
  if (state.empty) {
    // 上面有「AI 对话」「资源监控」时，只留「我的待办 · 在下方输入添加」那一行。
    html = hasMonitors() ? '' : emptyHTML();
  } else if (state.filter === 'schedule') {
    for (const day of state.days) {
      remember(day.items);
      html += section(day.overdue ? 'warning' : 'calendar', day.title, day.items.length, '', day.overdue ? 'overdue' : '');
      html += day.items.map((r) => rowHTML(r)).join('');
    }
    if (!state.days.length) html += '<div class="empty">还没有定了时间的待办。</div>';
  } else {
    const agenda = state.agenda || [];
    remember(agenda);
    if (agenda.length) {
      html += section('clock', '今天的安排', agenda.length);
      html += agenda.map((r) => rowHTML(r)).join('');
    }
    const groups = (state.groups || []).filter((g) => g.items.length);
    const pendingCount = groups.reduce((n, g) => n + g.items.length, 0);
    for (const g of groups) {
      remember(g.items);
      if (g.category) {
        html += `<div style="--c:${colorVar(g.category.color)}">${section('', g.category.name, g.items.length)
          .replace('<span>', '<span class="dot"></span><span>')}</div>`;
      } else if (groups.length > 1) {
        html += section('', '未分类', g.items.length);
      } else if (agenda.length) {
        html += section('inbox', '待办', g.items.length);
      }
      const grouped = !!g.category || groups.length > 1;
      html += g.items.map((r) => rowHTML(r, { showTag: !g.category && !state.filter.startsWith('cat:'), peer: `${r.urgent ? 'u' : 'n'}:${grouped ? g.id : ''}` })).join('');
    }
    if (state.laterCount) {
      html += `<button class="later" data-filter="schedule">以后还安排了 ${state.laterCount} 件${icon('chevronRight')}</button>`;
    }
    if (!agenda.length && !pendingCount && !state.finished.length) {
      html += `<div class="empty">${state.filter === 'all' ? '都做完了。' : '这里没有待办。'}</div>`;
    }
  }
  if (state.finished && state.finished.length) {
    remember(state.finished);
    const clear = state.finished.some((r) => !r.daily) ? '<button class="link" data-clear>清除</button>' : '';
    html += section('', '已完成', state.finished.length, clear);
    html += state.finished.map((r) => rowHTML(r, { peer: 'done' })).join('');
  }
  const active = document.activeElement;
  const hadComposer = !!(active && active.classList && active.classList.contains('sub-input'));
  if (hadComposer) ui.subDraft = active.value;
  // 加子项的那一条不在了（删掉了）：收起输入框。
  if (ui.subComposer && levelOf(ui.subComposer.parent) == null) { ui.subComposer = null; ui.subDraft = ''; }
  ui.rendering = true;
  try { $('#list').innerHTML = html; } finally { ui.rendering = false; }
  const composer = $('#list .sub-input');
  const wantFocus = hadComposer || ui.focusComposer;
  if (composer) {
    composer.value = ui.subDraft;
    if (wantFocus) {
      composer.focus();
      composer.setSelectionRange(composer.value.length, composer.value.length);
      composer.scrollIntoView({ block: 'nearest' });
      // 浮窗正收着（清单藏起来了）时拿不到光标：等下次画的时候再给。
      ui.focusComposer = document.activeElement !== composer;
    }
  } else {
    // 输入框这次没画出来（刚加的那一项还没到）：等它画出来时再给光标。
    ui.focusComposer = wantFocus && !!ui.subComposer;
  }
  // 正在改时间的那一条：小卡片接着放在它下面。
  if (ui.dueCard && ui.dueCard.target !== 'new') {
    const row = $(`.row[data-id="${ui.dueCard.target}"]`, $('#list'));
    if (row) row.after(ui.dueCard.element);
    else closeDueCard();
  }
}

function renderPending() {
  const p = ui.pending;
  const tag = $('#in-tag');
  const cat = state && state.categories.find((c) => c.id === p.category);
  tag.innerHTML = icon(cat ? 'tagFill' : 'tag');
  tag.classList.toggle('tinted', !!cat);
  tag.style.setProperty('--c', cat ? colorVar(cat.color) : '');
  tag.title = cat ? `类型：${cat.name}` : '类型';
  $('#in-ai').innerHTML = icon('sparkles');
  const due = $('#in-due');
  due.innerHTML = icon(p.due ? 'calendarClock' : 'calendar');
  due.classList.toggle('on-orange', !!p.due);
  due.title = p.due ? `时间：${p.label}` : '时间';
  const flag = $('#in-flag');
  flag.innerHTML = icon(p.urgent ? 'flagFill' : 'flag');
  flag.classList.toggle('on-red', p.urgent);
  flag.title = p.urgent ? '紧急（再点一下取消）' : '紧急';
  let html = '';
  if (cat) html += `<span class="pill" data-clear-pending="category" style="--c:${colorVar(cat.color)}" title="点一下去掉">${esc(cat.name)}${icon('x')}</span>`;
  if (p.due) html += `<span class="pill time" data-clear-pending="due" title="点一下去掉">${icon(p.dueKind === 'deadline' ? 'hourglass' : 'calendar')}${esc(p.label)}${icon('x')}</span>`;
  if (p.urgent) html += `<span class="pill urgent" data-clear-pending="urgent" title="点一下去掉">${icon('flagFill')}紧急${icon('x')}</span>`;
  $('#pending').innerHTML = html;
}

// ---------------------------------------------------------------------------
// 「AI 对话」「资源监控」两栏（文字和颜色主程序都定好了，这里只管画）

const hasMonitors = () => !!(monitors.ai || monitors.system);

function foldHeader(which, title, folded, trailing = '') {
  return `<div class="fold"><button class="fold-btn" data-fold="${which}" data-folded="${folded ? 1 : 0}" title="${folded ? '展开这一栏' : '折叠这一栏'}">`
    + `${icon(folded ? 'chevronRight' : 'chevronDown')}<span class="t">${esc(title)}</span></button><span class="spacer"></span>${trailing}</div>`;
}

/** 这一栏顶上的用量：每个工具一行。 */
function usageHTML(usage) {
  const lines = usage.lines.map((l) => {
    let body;
    if (l.gauges) {
      body = '<span class="u-gauges">' + l.gauges.map((g) => {
        if (!g) return '<span class="gauge"></span>';
        const width = `max(3px, ${Math.min(100, Math.max(0, g.fraction * 100)).toFixed(1)}%)`;
        return `<span class="gauge"><span class="g-text"><span class="g-label">${esc(g.label)}</span>${esc(g.text)}</span>`
          + `<span class="g-bar"><span class="g-fill lvl-${g.level}" style="width:${width}"></span></span>`
          + `<span class="g-reset">${esc(g.reset)}</span></span>`;
      }).join('') + '</span>';
    } else {
      body = `<span class="u-text${l.warn ? ' c-orange' : ''}">${esc(l.text)}</span>`;
    }
    const head = `<span class="u-head"><span class="u-tool tool-${esc(l.tool)}">${esc(l.name)}</span>`
      + (l.note ? `<span class="u-note">${esc(l.note)}</span>` : '') + '</span>';
    return `<div class="u-line" data-usage="${esc(l.tool)}" title="${esc(l.tip)}">${head}${body}</div>`;
  });
  return `<div class="ai-usage">${lines.join('')}</div>`;
}

function aiHTML(ai) {
  let html = foldHeader('ai', ai.title, ai.folded, ai.ack ? '<button class="fold-act" data-ai-ack title="把提醒都标为已看">知道了</button>' : '');
  if (ai.usage) html += usageHTML(ai.usage);
  if (ai.empty) html += `<div class="mon-empty">${esc(ai.empty)}</div>`;
  for (const r of ai.rows) {
    const cls = ['ai-row', r.alert ? `alert bg-${r.stateColor}` : '', r.quiet ? 'quiet' : ''].join(' ');
    html += `<button class="${cls}" data-ai="${esc(r.id)}" title="${esc(r.tip)}" aria-label="${esc(`${r.toolName} ${r.title} ${r.state}`)}">`
      + `<span class="ai-icon c-${r.symbolColor}">${icon(r.symbol)}</span>`
      + `<span class="ai-body"><span class="ai-title">${esc(r.title)}</span>`
      + `<span class="ai-sub"><span class="tool-${esc(r.tool)}">${esc(r.toolName)}</span><span class="c-${r.stateColor}"> · ${esc(r.state)}</span></span></span>`
      + `<span class="ai-time">${esc(r.time)}</span></button>`;
  }
  return `<div class="mon" data-mon="ai">${html}</div>`;
}

function gaugeHTML(g, id, selected) {
  const width = g.fraction == null ? '0' : `max(3px, ${Math.min(100, Math.max(0, g.fraction * 100)).toFixed(1)}%)`;
  return `<button class="gauge ${selected ? 'sel' : ''}" data-machine="${esc(id)}" data-res="${esc(g.res)}" title="${esc(selected ? '点一下收起' : g.tip)}">`
    + `<span class="g-text"><span class="g-label">${esc(g.label)}</span>${esc(g.text)}</span>`
    + `<span class="g-bar"><span class="g-fill lvl-${g.level}" style="width:${width}"></span></span></button>`;
}

function detailHTML(d) {
  if (d.disk != null) {
    return `<div class="m-disk"><span class="d-name">${esc(d.disk)}</span><span class="d-size">${esc(d.size)}</span><span class="d-pct ${d.level ? 'c-' + d.level : ''}">${esc(d.text)}</span></div>`;
  }
  if (d.caption != null) return `<div class="m-caption">${esc(d.caption)}</div>`;
  if (d.entry != null) {
    return `<div class="m-use" title="${esc(d.tip || d.entry)}"><span class="u-name">${esc(d.entry)}</span>`
      + (d.secondary ? `<span class="u-sub">${esc(d.secondary)}</span>` : '') + `<span class="u-main">${esc(d.primary)}</span></div>`;
  }
  return `<div class="${d.level ? 'c-' + d.level : ''}${d.quiet ? ' quiet' : ''}">${esc(d.text)}</div>`;
}

function machineHTML(m, selected) {
  const open = !!selected;
  let html = `<div class="m-line"><button class="m-name" data-machine="${esc(m.id)}" data-res="name" ${m.note ? 'disabled' : ''}`
    + ` title="${open ? '点一下收起详情' : '点一下看详情'}">${esc(m.name)}</button>`;
  html += m.note ? `<span class="m-note">${esc(m.note)}</span>`
    : `<span class="gauges ${m.stale ? 'stale' : ''}">${m.gauges.map((g) => gaugeHTML(g, m.id, selected === g.res)).join('')}</span>`;
  html += '</div>';
  if (m.gpu) {
    html += `<button class="m-gpu ${m.stale ? 'stale' : ''} ${selected === 'gpu' ? 'sel' : ''}" data-machine="${esc(m.id)}" data-res="gpu"`
      + ` title="${selected === 'gpu' ? '点一下收起' : esc(m.gpuTip)}">${esc(m.gpu)}</button>`;
  }
  const lines = open && m.details ? m.details[selected] : null;
  if (lines) html += '<div class="m-details">' + lines.map(detailHTML).join('') + '</div>';
  return `<div class="machine ${open ? 'open' : ''}" data-machine-row="${esc(m.id)}" aria-label="${esc(m.label)}">${html}</div>`;
}

/** 截图用：一打开就按主程序给的展开（只用一次）。 */
function applyExpand(sys, expand) {
  if (expandApplied || !expand || !sys || !sys.rows.length) return;
  expandApplied = true;
  for (const [id, res] of Object.entries(expand)) if (sys.rows.some((r) => r.id === id)) expandedMachines.set(id, res);
}

/** 本机的详情开着时，让主程序统计各程序。 */
function syncPrograms(sys) {
  const on = !!(sys && !sys.folded && expandedMachines.has('local') && sys.rows.some((r) => r.local));
  if (on === programsShown) return;
  programsShown = on;
  api.act('sysPrograms', on);
}

function systemHTML(sys) {
  let html = foldHeader('system', sys.title, sys.folded);
  for (const m of sys.rows) {
    let selected = expandedMachines.get(m.id) || null;
    // 那一样已经没有了（比如显卡读不到了）：收起。
    if (selected && (!m.details || !m.details[selected])) selected = null;
    html += machineHTML(m, selected);
  }
  return `<div class="mon" data-mon="system">${html}</div>`;
}

function renderMonitors() {
  const m = monitors;
  const badge = $('#ai-badge');
  const b = m.ai && m.ai.badge;
  // 有没看过的提醒时显示铃铛 + 数量；否则显示进行中的对话数。
  if (b && b.kind === 'alert') {
    badge.className = `ai-badge alert bg-${b.color}`;
    badge.innerHTML = `${icon('bell')}<span>${b.count}</span>`;
    badge.title = `${b.count} 个 AI 对话有新进展`;
  } else if (b && b.kind === 'running') {
    badge.className = 'ai-badge running';
    badge.innerHTML = `${icon('sparkles')}<span>${b.count}</span>`;
    badge.title = `${b.count} 个 AI 对话进行中`;
  } else {
    badge.className = 'ai-badge';
    badge.innerHTML = '';
    badge.title = '';
  }
  applyExpand(m.system, m.expand);
  syncPrograms(m.system);
  $('#monitors').innerHTML = (m.ai ? aiHTML(m.ai) : '') + (m.system ? systemHTML(m.system) : '');
  const label = $('#mine-label');
  const wasShown = !label.hidden;
  label.hidden = !hasMonitors();
  label.innerHTML = hasMonitors() ? section('', state && state.empty ? '我的待办 · 在下方输入添加' : '我的待办', null, '', 'mine') : '';
  if (state) {
    renderHeader();
    if (wasShown !== hasMonitors() && !ui.editing) renderList();
  }
}

/** 浮窗边框闪几下：AI 对话结束（或卡住等你）、待办到点时。 */
let flashTimer = null;
function flashBorder(color) {
  const box = $('#flash');
  box.className = '';
  void box.offsetWidth; // 重新开始动画
  box.className = `on ${color === 'orange' ? 'orange' : 'green'}`;
  clearTimeout(flashTimer);
  flashTimer = setTimeout(() => { box.className = ''; }, 4000);
  ui.flashes += 1;
}

// ---------------------------------------------------------------------------
// 类型管理

/** force：点了管理里的按钮时，就算有输入框还拿着光标也重画。 */
function renderManager(force = false) {
  const box = $('#manager');
  if (!ui.managing) { box.hidden = true; box.innerHTML = ''; return; }
  box.hidden = false;
  if (!force && box.contains(document.activeElement) && document.activeElement.tagName === 'INPUT') return; // 正在打字，先不动
  let html = '<div class="head"><span>类型</span><span class="spacer"></span><button class="link" data-cat-act="close">完成</button></div>';
  state.categories.forEach((c, index) => {
    const del = ui.confirmDelete === c.id
      ? `<button class="confirm" data-cat-act="delete">删除？</button>`
      : `<button class="act" data-cat-act="askDelete" title="删除这个类型">${icon('trash')}</button>`;
    html += `<div class="cat-row" data-id="${c.id}" style="--c:${colorVar(c.color)}">`
      + `<button class="swatch" data-cat-act="color" title="颜色：${esc(c.colorName)}，点击更换"></button>`
      + `<input value="${esc(c.name)}" maxlength="12" spellcheck="false" data-cat-input>`
      + `<span class="count" title="还没做完的">${c.count || ''}</span>`
      + `<button class="act" data-cat-act="up" title="上移" ${index === 0 ? 'disabled' : ''}>${icon('arrowUp')}</button>`
      + `<button class="act" data-cat-act="down" title="下移" ${index === state.categories.length - 1 ? 'disabled' : ''}>${icon('arrowDown')}</button>`
      + `${del}</div>`;
  });
  if (state.categories.length < 12) html += `<button class="add" data-cat-act="add">${icon('plus')}新建类型</button>`;
  html += '<div class="note">删掉类型不会删掉待办，它们会变成不分类。输入时写「#类型名」可以直接归类。</div>';
  box.innerHTML = html;
}

async function categoryAction(act, id) {
  switch (act) {
    case 'close': ui.managing = false; ui.confirmDelete = null; renderManager(true); break;
    case 'color': await api.menu('color', id); break;
    case 'up': await api.act('moveCategory', id, -1); break;
    case 'down': await api.act('moveCategory', id, 1); break;
    case 'askDelete': ui.confirmDelete = id; renderManager(true); break;
    case 'delete':
      ui.confirmDelete = null;
      if (state.filter === `cat:${id}`) await api.act('setFilter', 'all');
      if (ui.pending.category === id) ui.pending.category = null;
      await api.act('deleteCategory', id);
      break;
    case 'add': {
      const created = await api.act('addCategory', null, null);
      if (created) {
        setTimeout(() => {
          const input = $(`.cat-row[data-id="${created.id}"] input`);
          if (input) { input.focus(); input.select(); }
        }, 60);
      }
      break;
    }
    default: break;
  }
}

async function renameCategory(input) {
  const row = input.closest('.cat-row');
  const c = state.categories.find((x) => x.id === row.dataset.id);
  if (!c) return;
  const name = input.value.trim();
  if (!name || name === c.name) { input.value = c.name; return; }
  const ok = await api.act('renameCategory', c.id, name);
  if (!ok) {
    input.value = c.name;
    showNotice(`没改名：「${name}」和别的类型重名了，或者是空的。`, 'error');
  }
}

// ---------------------------------------------------------------------------
// 改时间的小卡片（某一条的，或者输入栏「下一条」的）

function parseDueString(s) {
  const m = /^(\d{4}-\d{2}-\d{2})(?: (\d{2}):(\d{2})(?:-(\d{2}):(\d{2}))?)?$/.exec(s || '');
  if (!m) return null;
  return { date: m[1], start: m[2] ? `${m[2]}:${m[3]}` : null, end: m[4] ? `${m[4]}:${m[5]}` : null };
}
const minutes = (hhmm) => { const [h, m] = hhmm.split(':').map(Number); return h * 60 + m; };
const clock = (minute) => `${pad(Math.floor(minute / 60))}:${pad(minute % 60)}`;
function todayString() { const d = new Date(); return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`; }

function draftString(d) {
  if (!d.date) return null;
  let s = d.date;
  if (d.timed && d.start) {
    s += ' ' + d.start;
    if (d.kind === 'plan' && d.ranged && d.end && minutes(d.end) > minutes(d.start)) s += '-' + d.end;
  }
  return s;
}

function openDueCard(target, dueString, kind) {
  closeDueCard();
  const parsed = parseDueString(dueString) || { date: todayString(), start: null, end: null };
  const draft = {
    kind: kind === 'deadline' ? 'deadline' : 'plan',
    date: parsed.date,
    timed: !!parsed.start,
    start: parsed.start || '09:00',
    ranged: !!parsed.end,
    end: parsed.end || '10:00',
  };
  const element = document.createElement('div');
  element.className = 'due-card';
  const card = { target, element, draft, originalKind: draft.kind };
  ui.dueCard = card;

  const paint = () => {
    const d = card.draft;
    element.innerHTML = `<div class="top"><div class="segmented" title="安排：到那天才出现在清单里。截止：一直显示，倒数到期限。">`
      + `<button data-k="plan" class="${d.kind === 'plan' ? 'on' : ''}">安排</button><button data-k="deadline" class="${d.kind === 'deadline' ? 'on' : ''}">截止</button></div>`
      + `<span class="spacer"></span><button class="plain" data-card="none">不定时间</button><button class="done-btn" data-card="done">完成</button></div>`
      + `<div class="fields"><input type="date" data-field="date" value="${d.date}">`
      + `<label><input type="checkbox" data-field="timed" ${d.timed ? 'checked' : ''}>定几点</label>`
      + (d.timed ? `<input type="time" data-field="start" value="${d.start}">` : '')
      + (d.timed && d.kind === 'plan' ? `<label><input type="checkbox" data-field="ranged" ${d.ranged ? 'checked' : ''}>到</label>` : '')
      + (d.timed && d.kind === 'plan' && d.ranged ? `<input type="time" data-field="end" value="${d.end}">` : '')
      + `</div><div class="hint">${d.kind === 'plan'
        ? '到那天才出现在清单里。输入时也可以直接写「@明天」「@周四 14:00-16:00」。'
        : '一直显示，倒数到期限。输入时也可以直接写「@周五前」。'}</div>`;
  };
  paint();

  element.addEventListener('click', (event) => {
    const k = event.target.closest('[data-k]');
    if (k) { card.draft.kind = k.dataset.k; paint(); return; }
    const b = event.target.closest('[data-card]');
    if (!b) return;
    if (b.dataset.card === 'none') commitDueCard(null);
    else commitDueCard(draftString(card.draft));
  });
  element.addEventListener('change', (event) => {
    const field = event.target.dataset.field;
    const d = card.draft;
    if (field === 'date' && event.target.value) d.date = event.target.value;
    if (field === 'timed') {
      d.timed = event.target.checked;
      if (d.timed && !parsed.start) {
        const now = new Date();
        d.start = d.date === todayString() ? clock(Math.min(now.getHours() + 1, 23) * 60) : '09:00';
        d.end = clock(Math.min(minutes(d.start) + 60, 23 * 60 + 59));
      }
      paint();
    }
    if (field === 'start' && event.target.value) {
      d.start = event.target.value;
      if (minutes(d.end) <= minutes(d.start)) d.end = clock(Math.min(minutes(d.start) + 60, 23 * 60 + 59));
      paint();
    }
    if (field === 'ranged') { d.ranged = event.target.checked; paint(); }
    if (field === 'end' && event.target.value) d.end = event.target.value;
  });
  element.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') { event.preventDefault(); commitDueCard(draftString(card.draft)); }
    if (event.key === 'Escape') { event.preventDefault(); closeDueCard(); }
  });

  if (target === 'new') {
    $('#new-card').append(element);
  } else {
    const row = $(`.row[data-id="${target}"]`, $('#list'));
    if (row) row.after(element); else { closeDueCard(); return; }
    element.scrollIntoView({ block: 'nearest' });
  }
}

async function commitDueCard(dueString) {
  const card = ui.dueCard;
  if (!card) return;
  const kind = card.draft.kind;
  closeDueCard();
  if (card.target === 'new') {
    await setPendingDue(dueString, kind);
    $('#input').focus();
    return;
  }
  if (kind !== card.originalKind) await api.act('setDueKind', card.target, kind);
  await api.act('setDue', card.target, dueString);
  const d = parseDueString(dueString);
  if (d && kind === 'plan' && d.date > todayString() && state.filter !== 'schedule') {
    showNotice('安排在以后的，到那天才出现在清单里；在「日程」里看得到。');
  }
}

function closeDueCard() {
  if (ui.dueCard) ui.dueCard.element.remove();
  ui.dueCard = null;
}

async function setPendingDue(dueString, kind) {
  ui.pending.due = dueString || null;
  ui.pending.dueKind = kind === 'deadline' ? 'deadline' : 'plan';
  ui.pending.label = dueString ? await api.act('dueLabel', dueString, ui.pending.dueKind) : '';
  renderPending();
}

// ---------------------------------------------------------------------------
// 改标题

function autosize(textarea) {
  textarea.style.height = 'auto';
  textarea.style.height = `${textarea.scrollHeight}px`;
}

function beginEdit(id) {
  const r = rowsById.get(id);
  const row = $(`.row[data-id="${id}"]`, $('#list'));
  if (!r || r.done || !row || ui.editing) return;
  ui.editing = id;
  row.classList.add('editing');
  row.draggable = false;
  const title = $('.title', row);
  const box = document.createElement('textarea');
  box.className = 'edit';
  box.rows = 1;
  box.value = r.title;
  title.replaceWith(box);
  autosize(box);
  box.focus();
  box.setSelectionRange(box.value.length, box.value.length);
  let finished = false;
  const finish = async (commit) => {
    if (finished) return;
    finished = true;
    ui.editing = null;
    const value = box.value.replace(/\s*\n\s*/g, ' ').trim();
    if (commit && value !== r.title) await api.act('rename', id, value);
    else render();
  };
  box.addEventListener('input', () => autosize(box));
  box.addEventListener('keydown', (event) => {
    if (event.isComposing || event.keyCode === 229) return; // 输入法正在选字
    if (event.key === 'Enter') { event.preventDefault(); finish(true); }
    if (event.key === 'Escape') { event.preventDefault(); finish(false); }
  });
  box.addEventListener('blur', () => finish(true));
}

// ---------------------------------------------------------------------------
// 输入栏

async function addFromInput() {
  const input = $('#input');
  const lines = input.value.split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
  if (!lines.length) return;
  const p = ui.pending;
  let category = p.category;
  let urgent = p.urgent;
  if (!category && state.filter.startsWith('cat:')) category = state.filter.slice(4);
  if (state.filter === 'urgent') urgent = true;
  for (const line of lines) {
    await api.act('add', line, { category, urgent, due: p.due, dueKind: p.dueKind });
  }
  input.value = '';
  autosize(input);
  ui.pending = { category: null, urgent: false, due: null, dueKind: 'plan', label: '' };
  closeDueCardIfNew();
  renderPending();
}

function closeDueCardIfNew() {
  if (ui.dueCard && ui.dueCard.target === 'new') closeDueCard();
}

async function openPlanner() {
  const input = $('#input');
  const text = input.value.trim();
  await api.openPlanner(text);
  if (text) { input.value = ''; autosize(input); }
}

// ---------------------------------------------------------------------------
// 提示、到点

let noticeTimer = null;
function showNotice(text, kind = 'info') {
  const box = $('#notice');
  box.className = kind === 'error' ? 'error' : kind === 'due' ? 'due' : '';
  box.innerHTML = `<span class="text">${esc(text)}</span><button class="close" title="关掉">${icon('x')}</button>`;
  box.hidden = false;
  clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => { box.hidden = true; }, kind === 'due' ? 15000 : kind === 'error' ? 9000 : 6000);
}

function chime() {
  try {
    const context = new AudioContext();
    [880, 1318.5].forEach((frequency, i) => {
      const start = context.currentTime + i * 0.16;
      const oscillator = context.createOscillator();
      const gain = context.createGain();
      oscillator.type = 'sine';
      oscillator.frequency.value = frequency;
      gain.gain.setValueAtTime(0.0001, start);
      gain.gain.exponentialRampToValueAtTime(0.18, start + 0.02);
      gain.gain.exponentialRampToValueAtTime(0.0001, start + 0.6);
      oscillator.connect(gain).connect(context.destination);
      oscillator.start(start);
      oscillator.stop(start + 0.65);
    });
    setTimeout(() => context.close(), 1200);
  } catch { /* 没有声音也没关系 */ }
}

/** AI 对话结束时的声音：比到点提醒更清脆的两声。 */
function glass() {
  ui.sounds += 1;
  try {
    const context = new AudioContext();
    [1568, 2093].forEach((frequency, i) => {
      const start = context.currentTime + i * 0.11;
      const oscillator = context.createOscillator();
      const gain = context.createGain();
      oscillator.type = 'triangle';
      oscillator.frequency.value = frequency;
      gain.gain.setValueAtTime(0.0001, start);
      gain.gain.exponentialRampToValueAtTime(0.14, start + 0.01);
      gain.gain.exponentialRampToValueAtTime(0.0001, start + 0.9);
      oscillator.connect(gain).connect(context.destination);
      oscillator.start(start);
      oscillator.stop(start + 0.95);
    });
    setTimeout(() => context.close(), 1500);
  } catch { /* 没有声音也没关系 */ }
}

// ---------------------------------------------------------------------------
// 事件

function wire() {
  $('#collapse').addEventListener('click', () => api.act('setCollapsed', !state.ui.collapsed));
  $('#more').addEventListener('click', () => api.menu('more'));
  $('#header').addEventListener('dblclick', (event) => {
    if (!event.target.closest('button')) api.act('setCollapsed', !state.ui.collapsed);
  });

  $('#chips').addEventListener('click', (event) => {
    const chip = event.target.closest('[data-filter]');
    if (chip) { api.act('setFilter', chip.dataset.filter); return; }
    if (event.target.closest('[data-manage]')) { ui.managing = !ui.managing; ui.confirmDelete = null; renderManager(); }
  });

  const manager = $('#manager');
  manager.addEventListener('click', (event) => {
    const b = event.target.closest('[data-cat-act]');
    if (!b || b.disabled) return;
    const row = b.closest('.cat-row');
    categoryAction(b.dataset.catAct, row ? row.dataset.id : null);
  });
  manager.addEventListener('keydown', (event) => {
    const input = event.target.closest('[data-cat-input]');
    if (!input || event.isComposing || event.keyCode === 229) return;
    if (event.key === 'Enter') { event.preventDefault(); renameCategory(input).then(() => input.blur()); }
    if (event.key === 'Escape') {
      event.preventDefault();
      const c = state.categories.find((x) => x.id === input.closest('.cat-row').dataset.id);
      if (c) input.value = c.name;
      input.blur();
    }
  });
  manager.addEventListener('focusout', (event) => {
    const input = event.target.closest('[data-cat-input]');
    if (input) renameCategory(input).then(() => setTimeout(renderManager, 0));
  });

  $('#monitors').addEventListener('click', (event) => {
    const fold = event.target.closest('[data-fold]');
    if (fold) { api.act('setFold', fold.dataset.fold, fold.dataset.folded !== '1'); return; }
    if (event.target.closest('[data-ai-ack]')) { api.act('aiAckAll'); return; }
    const ai = event.target.closest('[data-ai]');
    if (ai) { api.act('aiOpen', ai.dataset.ai); return; }
    const target = event.target.closest('[data-res]');
    if (target && target.dataset.machine) {
      // 点名字：开着就收起，收着就看 CPU；点某个数：换成看那一样，再点一下收起。
      const id = target.dataset.machine;
      const res = target.dataset.res;
      const current = expandedMachines.get(id) || null;
      const next = res === 'name' ? (current ? null : 'cpu') : (current === res ? null : res);
      if (next) expandedMachines.set(id, next); else expandedMachines.delete(id);
      renderMonitors();
    }
  });

  const list = $('#list');
  list.addEventListener('click', (event) => {
    if (event.target.closest('[data-clear]')) { api.act('clearCompleted'); return; }
    const later = event.target.closest('[data-filter]');
    if (later) { api.act('setFilter', later.dataset.filter); return; }
    const sub = event.target.closest('.sub[data-sub]');
    if (sub) {
      const act = event.target.closest('[data-sub-act]');
      const id = sub.dataset.sub;
      const s = subNodes.get(id);
      if (!act || !s || ui.editing === id) return;
      switch (act.dataset.subAct) {
        case 'toggle': api.act('toggleSub', id); break;
        case 'edit': beginSubEdit(id); break;
        case 'fold': api.act('setFolded', id, !s.node.folded); break;
        case 'addSub': beginSubItem(id); break;
        case 'delete': api.act('deleteSub', id); break;
        default: break;
      }
      return;
    }
    const target = event.target.closest('[data-act]');
    const row = event.target.closest('.row');
    if (!target || !row) return;
    const id = row.dataset.id;
    const r = rowsById.get(id);
    if (!r) return;
    switch (target.dataset.act) {
      case 'toggle': api.act('toggle', id); break;
      case 'edit': beginEdit(id); break;
      case 'dueMenu': if (!r.done) api.menu('due', id); break;
      case 'urgent': api.act('setUrgent', id, !r.urgent); break;
      case 'category': api.menu('category', id); break;
      case 'daily': api.act('setDaily', id, !r.daily); break;
      case 'delete': api.act('delete', id); break;
      case 'addSub': beginSubItem(id); break;
      case 'subs': toggleExpanded(r); break;
      default: break;
    }
  });
  list.addEventListener('contextmenu', (event) => {
    const sub = event.target.closest('.sub[data-sub]');
    if (sub) {
      event.preventDefault();
      const s = subNodes.get(sub.dataset.sub);
      if (s && !s.locked && ui.editing !== sub.dataset.sub) api.menu('sub', sub.dataset.sub);
      return;
    }
    const row = event.target.closest('.row');
    if (!row || ui.editing === row.dataset.id) return;
    event.preventDefault();
    const r = rowsById.get(row.dataset.id);
    api.menu('row', row.dataset.id, !!(r && r.sortable), !!(r && expanded(r)));
  });
  // 加子项的输入框：回车加上、接着输下一项；Tab 放到上一项下面；Shift+Tab 回到上一级；Esc 结束。
  list.addEventListener('keydown', (event) => {
    const box = event.target.closest('.sub-input');
    if (!box || event.isComposing || event.keyCode === 229) return;
    if (event.key === 'Enter') { event.preventDefault(); submitSub(box); }
    if (event.key === 'Tab') { event.preventDefault(); moveComposer(box, event.shiftKey); }
    if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); closeComposer(); }
  });
  list.addEventListener('input', (event) => {
    if (event.target.classList.contains('sub-input')) ui.subDraft = event.target.value;
  });
  list.addEventListener('focusout', (event) => {
    if (event.target.classList.contains('sub-input')) composerBlurred(event.target);
  });

  // 拖动排序：只在同一段里（同样紧急、分组时同一类型）。
  const clearMarks = () => list.querySelectorAll('.drop-before, .drop-after, .dragging').forEach((el) => el.classList.remove('drop-before', 'drop-after', 'dragging'));
  list.addEventListener('dragstart', (event) => {
    const row = event.target.closest('.row[data-sortable]');
    if (!row || ui.editing) { event.preventDefault(); return; }
    ui.dragId = row.dataset.id;
    event.dataTransfer.effectAllowed = 'move';
    event.dataTransfer.setData('text/plain', (rowsById.get(ui.dragId) || {}).title || '');
    row.classList.add('dragging');
  });
  list.addEventListener('dragover', (event) => {
    const row = event.target.closest('.row[data-sortable]');
    if (!row || !ui.dragId || row.dataset.id === ui.dragId) return;
    const source = $(`.row[data-id="${ui.dragId}"]`, list);
    if (!source || source.dataset.peer !== row.dataset.peer) return;
    event.preventDefault();
    event.dataTransfer.dropEffect = 'move';
    const after = source.compareDocumentPosition(row) & Node.DOCUMENT_POSITION_FOLLOWING;
    list.querySelectorAll('.drop-before, .drop-after').forEach((el) => el.classList.remove('drop-before', 'drop-after'));
    row.classList.add(after ? 'drop-after' : 'drop-before');
  });
  list.addEventListener('drop', (event) => {
    const row = event.target.closest('.row[data-sortable]');
    if (!row || !ui.dragId) return;
    event.preventDefault();
    const source = ui.dragId;
    ui.dragId = null;
    clearMarks();
    if (row.dataset.id !== source) api.act('move', source, row.dataset.id);
  });
  list.addEventListener('dragend', () => { ui.dragId = null; clearMarks(); });

  const input = $('#input');
  input.addEventListener('input', () => autosize(input));
  input.addEventListener('keydown', (event) => {
    if (event.isComposing || event.keyCode === 229) return; // 输入法正在选字
    if (event.key === 'Enter' && (event.ctrlKey || event.metaKey)) { event.preventDefault(); openPlanner(); return; }
    if (event.key === 'Enter' && !event.shiftKey) { event.preventDefault(); addFromInput(); return; }
    if (event.key === 'Escape') {
      event.preventDefault();
      if (input.value) { input.value = ''; autosize(input); } else input.blur();
    }
  });
  $('#in-ai').addEventListener('click', openPlanner);
  $('#in-flag').addEventListener('click', () => { ui.pending.urgent = !ui.pending.urgent; renderPending(); input.focus(); });
  $('#in-tag').addEventListener('click', async () => {
    const choice = await api.menu('newCategory', ui.pending.category);
    if (!choice) return;
    if (choice.manage) { ui.managing = true; renderManager(); return; }
    ui.pending.category = choice.category;
    renderPending();
    input.focus();
  });
  $('#in-due').addEventListener('click', async () => {
    const choice = await api.menu('newDue', ui.pending.due, ui.pending.dueKind);
    if (!choice) return;
    if (choice.custom) { openDueCard('new', ui.pending.due, ui.pending.dueKind); return; }
    if (choice.kind) {
      await setPendingDue(ui.pending.due || todayString(), choice.kind);
    } else {
      await setPendingDue(choice.due, ui.pending.dueKind);
    }
    input.focus();
  });
  $('#pending').addEventListener('click', (event) => {
    const pill = event.target.closest('[data-clear-pending]');
    if (!pill) return;
    const what = pill.dataset.clearPending;
    if (what === 'category') ui.pending.category = null;
    if (what === 'urgent') ui.pending.urgent = false;
    if (what === 'due') { ui.pending.due = null; ui.pending.label = ''; ui.pending.dueKind = 'plan'; }
    renderPending();
  });
  $('#notice').addEventListener('click', (event) => { if (event.target.closest('.close')) $('#notice').hidden = true; });

  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && ui.dueCard) { closeDueCard(); return; }
    if (event.key === 'Escape' && ui.managing && !event.target.closest('#manager input')) { ui.managing = false; renderManager(); return; }
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'n') { event.preventDefault(); input.focus(); }
    if ((event.ctrlKey || event.metaKey) && event.key === 'Enter' && event.target !== input) { event.preventDefault(); openPlanner(); }
  });

  api.on('state', (next) => { state = next; render(); renderMonitors(); });
  api.on('monitors', (next) => { monitors = next || { ai: null, system: null }; renderMonitors(); });
  api.on('flash', ({ color }) => flashBorder(color));
  api.on('sound', () => glass());
  api.on('notice', (n) => showNotice(n.text, n.kind));
  api.on('due', ({ ids, sound }) => {
    ui.flash = new Set(ids);
    if (!ui.editing) renderList();
    flashBorder('orange');
    if (sound) chime();
    setTimeout(() => { ui.flash.clear(); if (!ui.editing) renderList(); }, 3000);
  });
  api.on('ui', (message) => {
    switch (message.type) {
      case 'focusInput': input.focus(); break;
      case 'edit': beginEdit(message.id); break;
      case 'subCompose': beginSubItem(message.parent, message.after || null); break;
      case 'toggleSubs': toggleExpanded(rowsById.get(message.id)); break;
      case 'editDue': {
        const r = rowsById.get(message.id);
        // 主程序可能刚给它定了今天：等新的清单到了再打开。
        setTimeout(() => {
          const latest = rowsById.get(message.id) || r;
          if (latest) openDueCard(message.id, latest.due ? latest.due.string : null, latest.dueKind);
        }, 50);
        break;
      }
      case 'manageCategories': ui.managing = true; renderManager(); $('#scroll').scrollTop = 0; break;
      default: break;
    }
  });
}

// 给界面测试用：不经过鼠标，直接拿到界面里的状态。
window.__floattodo = { ui, state: () => state, monitors: () => monitors, openDueCard, rowsById, subNodes, expandedMachines, beginSubItem };

wire();
Promise.all([api.getState(), api.getMonitors()]).then(([s, m]) => {
  state = s;
  monitors = m || { ai: null, system: null };
  render();
  renderMonitors();
  requestAnimationFrame(() => api.rendered());
});
