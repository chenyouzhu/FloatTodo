'use strict';
// 把「AI 对话」「资源监控」两栏整理成浮窗要显示的样子（文字、颜色、图标都在这里定好），界面只管画。
// 规则和 Mac 版一样。

const { TOOLS } = require('./aiscan');
const { diskTotal, diskFraction, memoryFraction, primaryDisk } = require('./system');

// ---------------------------------------------------------------------------
// 数字的写法

/** 「739 GB」「1.5 TB」。服务器和内存按 1024 进位。 */
function byteText(bytes, base = 1024) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];
  let value = Number(bytes) || 0;
  let index = 0;
  while (value >= base && index < units.length - 1) {
    value /= base;
    index += 1;
  }
  let number = value >= 100 || index < 3 ? value.toFixed(0) : value.toFixed(1);
  if (number.endsWith('.0')) number = number.slice(0, -2);
  return `${number} ${units[index]}`;
}

/** roundUp：磁盘占用和 df 一样向上取整（97.2% 写成 98%）。 */
function percent(fraction, roundUp = false) {
  if (fraction == null || !Number.isFinite(fraction)) return '—';
  const value = Math.min(1, Math.max(0, fraction)) * 100;
  return `${roundUp ? Math.ceil(value - 0.0001) : Math.round(value)}%`;
}

/** 占用越高颜色越警示：green / orange / red。 */
function usageLevel(fraction) {
  if (fraction == null) return 'none';
  if (fraction >= 0.9) return 'red';
  if (fraction >= 0.75) return 'orange';
  return 'green';
}

// ---------------------------------------------------------------------------
// AI 对话

const ALERT = {
  finished: { word: '已结束', color: 'green', symbol: 'aiFinished' },
  interrupted: { word: '中断了', color: 'orange', symbol: 'aiInterrupted' },
  needsInput: { word: '等你处理', color: 'orange', symbol: 'aiNeedsInput' },
};

/** 已经跑了多久。 */
function elapsed(ms) {
  const s = Math.max(0, Math.floor(ms / 1000));
  if (s < 60) return '不到 1 分钟';
  if (s < 3600) return `${Math.floor(s / 60)} 分钟`;
  return `${Math.floor(s / 3600)} 小时 ${Math.floor((s % 3600) / 60)} 分`;
}

/** 多久以前结束的。 */
function ago(ms) {
  const s = Math.max(0, Math.floor(ms / 1000));
  if (s < 60) return '刚刚';
  if (s < 3600) return `${Math.floor(s / 60)} 分钟前`;
  return `${Math.floor(s / 3600)} 小时前`;
}

const toolName = (tool) => (TOOLS[tool] ? TOOLS[tool].name : tool);

function aiRow(row, now) {
  const alert = row.alert ? ALERT[row.alert] : null;
  let symbol;
  let symbolColor;
  let state;
  if (alert) {
    symbol = alert.symbol;
    symbolColor = alert.color;
    state = alert.word;
  } else if (row.phase === 'running') {
    symbol = 'aiRunning';
    symbolColor = 'accent';
    state = '进行中' + (row.detail ? ' · ' + row.detail : '');
  } else if (row.phase === 'needsInput') {
    symbol = ALERT.needsInput.symbol;
    symbolColor = 'orange';
    state = ALERT.needsInput.word;
  } else {
    symbol = 'aiIdle';
    symbolColor = 'secondary';
    state = ALERT.finished.word;
  }
  let time = '';
  if (row.since != null) time = !alert && row.phase === 'running' ? elapsed(now - row.since) : ago(now - row.since);
  return {
    id: row.id,
    tool: row.tool,
    toolName: toolName(row.tool),
    title: row.title,
    symbol,
    symbolColor,
    state,
    stateColor: alert ? alert.color : 'secondary',
    time,
    alert: row.alert || null,
    quiet: !alert && row.phase === 'idle', // 已经看过、也结束了的：淡一点
    tip: row.app ? `点一下打开 ${toolName(row.tool)}` : '点一下标为已看',
  };
}

function aiCounts(rows) {
  return {
    alertCount: rows.filter((r) => r.alert).length,
    runningCount: rows.filter((r) => !r.alert && r.phase !== 'idle').length,
    latest: rows.find((r) => r.alert) || null,
  };
}

/** 「AI 对话」一栏，加上标题栏上的小标记、收起时标题上的那句话。 */
function aiSection(rows, now, { folded = false, collapsed = false } = {}) {
  const { alertCount, runningCount, latest } = aiCounts(rows);
  const shown = folded ? rows.filter((r) => r.alert) : rows;
  let badge = null;
  if (alertCount > 0) badge = { kind: 'alert', count: alertCount, color: ALERT[latest.alert].color };
  else if (runningCount > 0) badge = { kind: 'running', count: runningCount };
  return {
    title: runningCount > 0 ? `AI 对话 · ${runningCount} 个进行中` : 'AI 对话',
    folded,
    ack: alertCount > 0,
    // 折叠后只留下还没看过的提醒；没有提醒就只剩标题。
    empty: !folded && rows.length === 0 ? '没有进行中的对话' : null,
    rows: shown.map((r) => aiRow(r, now)),
    badge,
    collapsedAlert: collapsed && latest
      ? { text: `${toolName(latest.tool)} ${ALERT[latest.alert].word}：${latest.title}`, color: ALERT[latest.alert].color }
      : null,
  };
}

// ---------------------------------------------------------------------------
// 资源监控

function gpuSummary(gpus) {
  const used = gpus.reduce((n, g) => n + g.memoryUsed, 0);
  const total = gpus.reduce((n, g) => n + g.memoryTotal, 0);
  const average = gpus.reduce((n, g) => n + g.utilization, 0) / Math.max(1, gpus.length);
  const head = gpus.length === 1 ? 'GPU' : `GPU ×${gpus.length} 平均`;
  return `${head} ${percent(average)} · 显存 ${byteText(used)} / ${byteText(total)}`;
}

/** 主目录所在的盘排第一，其余按占用从高到低；太小的分区（不到 20 GB）不列。 */
function sortedDisks(stats) {
  const home = primaryDisk(stats);
  const homeMount = home ? home.mount : null;
  return (stats.disks || [])
    .filter((d) => d.mount === homeMount || d.mount === '/' || diskTotal(d) >= 20 * 1073741824)
    .sort((a, b) => {
      if ((a.mount === homeMount) !== (b.mount === homeMount)) return a.mount === homeMount ? -1 : 1;
      if (diskFraction(a) !== diskFraction(b)) return diskFraction(b) - diskFraction(a);
      return a.mount < b.mount ? -1 : a.mount > b.mount ? 1 : 0;
    });
}

/** localBase：本机磁盘按多少进位（Windows 资源管理器按 1024，Mac 访达按 1000）。 */
function machineRow(machine, now, localBase) {
  const stats = machine.stats;
  const local = machine.link.state === 'local';
  const offline = machine.link.state === 'offline';
  const age = machine.updated != null ? now - machine.updated : 0;
  const stale = !local && age > 20000; // 服务器的数据超过 20 秒没更新：变灰
  const base = local ? localBase : 1024;
  const disk = primaryDisk(stats);

  let note = null;
  let gauges = null;
  if (offline) note = '连不上：' + (machine.link.reason || '连接断开，稍后重试');
  else if (machine.updated == null) note = local ? '读取中…' : '连接中…';
  else {
    // 服务器上显示的是主目录所在的盘（比如 /home），名字短就直接写出来。
    const diskLabel = !local && disk && disk.mount !== '/' && disk.mount.length <= 6 ? disk.mount : '磁盘';
    const memory = memoryFraction(stats);
    const diskValue = disk ? diskFraction(disk) : null;
    gauges = [
      { label: 'CPU', text: percent(stats.cpu), fraction: stats.cpu, level: usageLevel(stats.cpu) },
      { label: '内存', text: percent(memory), fraction: memory, level: usageLevel(memory) },
      { label: diskLabel, text: percent(diskValue, true), fraction: diskValue, level: usageLevel(diskValue) },
    ];
  }
  const gpu = machine.updated != null && !offline && stats.gpus && stats.gpus.length ? gpuSummary(stats.gpus) : null;

  let details = null;
  if (machine.updated != null) {
    details = [];
    if (stale) details.push({ text: `这是 ${Math.floor(age / 1000)} 秒前的数据`, level: 'orange' });
    const overview = [];
    if (stats.cores != null) overview.push(`${stats.cores} 核`);
    if (stats.load != null) overview.push('负载 ' + (stats.load >= 100 ? stats.load.toFixed(0) : stats.load.toFixed(2)));
    if (overview.length) details.push({ text: overview.join(' · ') });
    if (stats.memoryUsed != null && stats.memoryTotal != null) details.push({ text: `内存 ${byteText(stats.memoryUsed)} / ${byteText(stats.memoryTotal)}` });
    if (stats.gpus && stats.gpus.length > 1) {
      stats.gpus.forEach((g, i) => details.push({ text: `GPU ${i}  ${percent(g.utilization)}  显存 ${byteText(g.memoryUsed)} / ${byteText(g.memoryTotal)}` }));
    }
    for (const d of sortedDisks(stats).slice(0, 12)) {
      const f = diskFraction(d);
      details.push({
        disk: local ? '磁盘' : d.mount,
        size: `${byteText(d.used, base)} / ${byteText(diskTotal(d), base)}`,
        text: percent(f, true),
        level: f >= 0.9 ? 'red' : f >= 0.75 ? 'orange' : null,
      });
    }
  }
  return {
    id: machine.id,
    name: machine.name,
    note,
    gauges,
    stale,
    gpu,
    details,
    label: `${machine.name} CPU ${percent(stats.cpu)} 内存 ${percent(memoryFraction(stats))}`,
  };
}

/** 「资源监控」一栏。折叠时把本机的三个数直接写在标题上。 */
function systemSection(machines, now, { folded = false, localBase = 1024 } = {}) {
  let title = '资源监控';
  const local = machines.find((m) => m.link.state === 'local');
  if (folded && local && local.updated != null) {
    const s = local.stats;
    const disk = primaryDisk(s);
    title = `资源监控 · CPU ${percent(s.cpu)} · 内存 ${percent(memoryFraction(s))} · 磁盘 ${percent(disk ? diskFraction(disk) : null, true)}`;
  }
  return { title, folded, rows: folded ? [] : machines.map((m) => machineRow(m, now, localBase)) };
}

module.exports = { byteText, percent, usageLevel, elapsed, ago, aiRow, aiCounts, aiSection, machineRow, systemSection, sortedDisks, ALERT };
