'use strict';
// 把清单整理成浮窗要显示的样子（每一行的文字、颜色状态、分组），交给界面去画。

const { DueDate, WEEKDAYS, presets } = require('./due');
const { dueState, isOverdue, isRegular, PALETTE_NAMES, SubTree } = require('./store');

/** 行上的时间写法：安排在今天、定了几点的只写几点；截止的前面写「截止」。 */
function dueText(due, kind, state, now, done) {
  const label = kind === 'plan' && due.dayOffset(now) === 0 && due.timeText ? due.timeText : due.label(now);
  if (done) return kind === 'deadline' ? '截止 ' + label : label;
  if (state === 'overdue') return '已过期 · ' + label;
  if (kind === 'plan' && state === 'now') return (due.end == null ? '到点了 · ' : '进行中 · ') + label;
  if (kind === 'deadline') return '截止 ' + label;
  return label;
}

function dueSymbol(due, kind) {
  if (kind === 'deadline') return 'hourglass';
  return due.hasTime ? 'clock' : 'calendar';
}

function headerDate(now) { return `${now.getMonth() + 1}月${now.getDate()}日 ${WEEKDAYS[now.getDay()]}`; }

/** 子项（界面上画的样子）：有下一级的带上「几/几」。 */
function subRows(list) {
  return (list || []).map((node) => ({
    id: node.id,
    title: node.title,
    done: node.done,
    folded: !!node.folded,
    progress: node.children.length ? SubTree.leafProgress(node.children) : null,
    children: subRows(node.children),
  }));
}

function row(store, item, now, { sortable = true } = {}) {
  const category = store.category(item.category);
  let due = null;
  if (item.due) {
    const state = dueState(item, now);
    due = {
      string: item.due.string,
      date: item.due.dateString,
      minute: item.due.minute,
      end: item.due.end,
      kind: item.dueKind,
      state,
      symbol: dueSymbol(item.due, item.dueKind),
      text: dueText(item.due, item.dueKind, state, now, item.done),
    };
  }
  return {
    id: item.id,
    title: item.title,
    done: item.done,
    urgent: item.urgent,
    daily: item.daily,
    category: category ? { id: category.id, name: category.name, color: category.color } : null,
    due,
    dueKind: item.dueKind,
    sortable: sortable && (item.done || isRegular(item)),
    children: subRows(item.children),
    progress: item.children && item.children.length ? SubTree.leafProgress(item.children) : null,
    folded: !!item.folded,
  };
}

/** 收起时标题栏上的一句话。 */
function collapsedTitle(store, now) {
  const late = store.overdue(now)[0];
  if (late) return { text: '已过期：' + late.title, overdue: true };
  const agenda = store.agenda();
  const current = agenda.find((i) => dueState(i, now) === 'now');
  if (current) return { text: '现在：' + current.title };
  const next = agenda.find((i) => i.due && i.due.hasTime && dueState(i, now) === 'today');
  if (next) return { text: `${next.due.timeText} ${next.title}` };
  const first = agenda[0] || store.pending()[0];
  if (first) return { text: first.title };
  if (store.shownItems.length) return { text: '全部完成' };
  return { text: headerDate(now) };
}

/** 整个浮窗要显示的东西。filter：'all' | 'urgent' | 'schedule' | 'cat:<id>'。 */
function buildView(store, { filter = 'all', grouped = true, now = new Date() } = {}) {
  if (filter.startsWith('cat:') && !store.category(filter.slice(4))) filter = 'all';
  const shown = store.shownItems;
  const view = {
    now: now.toISOString(),
    headerDate: headerDate(now),
    collapsedTitle: collapsedTitle(store, now),
    done: shown.filter((i) => i.done).length,
    total: shown.length,
    filter,
    grouped,
    categories: store.categories.map((c) => ({ ...c, count: store.pendingCount(c.id), colorName: PALETTE_NAMES[c.color] || c.color })),
    urgentCount: store.urgentCount,
    scheduleCount: store.scheduleCount,
    laterCount: store.laterCount,
    overdueCount: store.overdue(now).length,
    empty: store.items.length === 0,
  };
  if (filter === 'schedule') {
    view.days = store.scheduleDays().map((d) => ({
      id: d.id, title: d.title, overdue: d.overdue, items: d.items.map((i) => row(store, i, now, { sortable: false })),
    }));
  } else {
    view.agenda = store.agenda(filter).map((i) => row(store, i, now, { sortable: false }));
    const pending = store.pending(filter);
    const useGroups = grouped && !filter.startsWith('cat:') && pending.some((i) => store.categoryID(i) != null);
    view.groups = useGroups
      ? store.groups(pending).map((g) => ({ id: g.id, category: g.category, items: g.items.map((i) => row(store, i, now)) }))
      : [{ id: '', category: null, items: pending.map((i) => row(store, i, now)) }];
    if (filter !== 'all') view.laterCount = store.items.filter((i) => !i.done && store.matches(i, filter) && i.dueKind === 'plan' && i.due && i.due.dayOffset(now) > 0).length;
  }
  view.finished = store.finished(filter).map((i) => row(store, i, now));
  return view;
}

/** 右键菜单、输入栏「时间」按钮里的现成日子。 */
function duePresets(now, currentString) {
  const current = currentString ? DueDate.parse(currentString) : null;
  return presets(now, current).map((p) => ({ title: p.title, due: p.due.string, checked: !!current && current.sameDay(p.due) }));
}

module.exports = { buildView, row, dueText, dueSymbol, headerDate, collapsedTitle, duePresets, isOverdue };
