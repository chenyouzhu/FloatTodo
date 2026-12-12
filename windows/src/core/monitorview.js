'use strict';
// 把「AI 对话」「资源监控」两栏整理成浮窗要显示的样子（文字、颜色、图标都在这里定好），界面只管画。
// 规则和 Mac 版一样。

const { TOOLS } = require('./aiscan');
const usageText = require('./aiusage');
const { diskTotal, diskFraction, memoryFraction, primaryDisk, gpuFraction, topConsumers } = require('./system');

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

/** 这一栏顶上的用量：每个工具一行，最多两个小进度条（查不到额度时是一句话）；数不新鲜了，工具名下面写多久以前。 */
function aiUsage(usage, now) {
  if (!usage) return null;
  const lines = [];
  const gauge = (w, reset) => {
    if (!w) return null;
    const shown = usageText.currentWindow(w, now);
    const fraction = Math.min(1, Math.max(0, shown.usedPercent / 100));
    return { label: usageText.label(shown), text: percent(fraction), fraction, level: usageLevel(fraction), reset };
  };
  if (usage.claudePresent) {
    const c = usageText.claudeText(usage.claudeLimit, now);
    const plan = usage.claudePlan;
    if (!c.warn && plan) {
      lines.push({
        tool: 'claude', name: toolName('claude'), note: usageText.staleNote(plan.recorded, now),
        gauges: [plan.windows[0], plan.windows[1]].map((w) => w && gauge(w, usageText.resetLine(w, now))),
        tip: `Claude 应用在 ${usageText.moment(plan.recorded)} 查到的用量。它只在你 24 小时内点开过任务栏右下角的 Claude 图标时，才每 15 分钟自己查一次；点一下那个图标就会更新`,
      });
    } else {
      lines.push({
        tool: 'claude', name: toolName('claude'), text: c.text, warn: c.warn,
        tip: c.warn ? `Claude 在 ${usageText.moment(usage.claudeLimit.recorded)} 撞到上限时记下的恢复时间`
          : 'Claude 应用还没在这台电脑上存过用量：点一下任务栏右下角的 Claude 图标，它就会查一次',
      });
    }
  }
  if (usage.codex) {
    const gauges = [usage.codex.primary, usage.codex.secondary].map((w) => w && gauge(w, usageText.resetText(w, now)));
    lines.push({
      tool: 'codex', name: toolName('codex'), gauges, note: usageText.staleNote(usage.codex.recorded, now),
      tip: `Codex 上次在这台电脑上运行时（${usageText.moment(usage.codex.recorded)}）记下的数；在别的电脑上用掉的，要等这台再用一次才更新`,
    });
  }
  const ag = usage.antigravityPlan;
  if (ag) {
    lines.push({
      tool: 'antigravity', name: toolName('antigravity'), note: usageText.staleNote(ag.recorded, now),
      gauges: [ag.windows[0], ag.windows[1]].map((w) => w && gauge(w, usageText.resetLine(w, now))),
      tip: `Antigravity 在 ${usageText.moment(ag.recorded)} 告诉浮窗的额度：${usageText.remaining(ag.windows, now)}。它开着时每分钟更新一次`
        + (usage.antigravity ? `；${usageText.antigravityText(usage.antigravity)}` : ''),
    });
  } else if (usage.antigravity) {
    lines.push({
      tool: 'antigravity', name: toolName('antigravity'), text: usageText.antigravityText(usage.antigravity), warn: false,
      tip: '今天动过的 Antigravity 对话和走的步数。额度要等 Antigravity 开着时才问得到',
    });
  }
  return lines.length ? { lines } : null;
}

/** 「AI 对话」一栏，加上标题栏上的小标记、收起时标题上的那句话。 */
function aiSection(rows, now, { folded = false, collapsed = false, usage = null } = {}) {
  const { alertCount, runningCount, latest } = aiCounts(rows);
  const shown = folded ? rows.filter((r) => r.alert) : rows;
  let badge = null;
  if (alertCount > 0) badge = { kind: 'alert', count: alertCount, color: ALERT[latest.alert].color };
  else if (runningCount > 0) badge = { kind: 'running', count: runningCount };
  return {
    title: runningCount > 0 ? `AI 对话 · ${runningCount} 个进行中` : 'AI 对话',
    folded,
    usage: folded ? null : aiUsage(usage, now),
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

/** 占整台机器的百分之几：小的带一位小数。 */
function shareText(fraction) {
  const value = Math.max(0, Number(fraction) || 0) * 100;
  if (value < 0.1) return '<0.1%';
  return value < 10 ? `${value.toFixed(1)}%` : `${Math.round(Math.min(value, 999))}%`;
}

function coresText(count) {
  if (!(count >= 0.1)) return '<0.1 核';
  return count < 10 ? `${count.toFixed(1)} 核` : `${Math.round(count)} 核`;
}

/** 每秒读写多少（按 1000 进位，MB 以上带一位小数）。 */
function rateText(bytesPerSecond) {
  let value = Math.max(0, Number(bytesPerSecond) || 0);
  if (value < 0.5) return '0';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let index = 0;
  while (value >= 1000 && index < units.length - 1) {
    value /= 1000;
    index += 1;
  }
  let number = index >= 2 && value < 100 ? value.toFixed(1) : value.toFixed(0);
  if (number.endsWith('.0')) number = number.slice(0, -2);
  return `${number} ${units[index]}/s`;
}

const CAPTION = {
  cpu: (who) => `占得最多的${who}`,
  memory: (who) => `占得最多的${who}`,
  gpu: (who, local) => (local ? '在用 GPU 的程序' : '在用显卡的用户'),
  // Windows 的计数把网络读写也算在里面。
  disk: () => (process.platform === 'win32' ? '读写最多的程序（含网络读写）' : '正在读写磁盘的程序（只算你自己的）'),
};

const EMPTY = {
  cpu: (who) => `没有${who}明显占用 CPU`,
  memory: (who) => `没有读到各${who}的内存`,
  gpu: (who, local) => (local ? '现在没有程序在用 GPU' : '现在没有人在用显卡'),
  disk: () => '现在没有程序在读写磁盘',
};

/** 一行右边的两个数：次要的（灰）和主要的。 */
function columns(entry, resource, stats, local) {
  switch (resource) {
    case 'cpu':
      return { secondary: coresText(entry.cpu), primary: shareText(entry.cpu / Math.max(1, stats.cores || 1)) };
    case 'memory':
      return { secondary: stats.memoryTotal > 0 ? shareText(entry.memory / stats.memoryTotal) : '', primary: byteText(entry.memory) };
    case 'gpu': {
      if (local) return { secondary: '', primary: shareText(Math.min(1, entry.gpu || 0)) };
      const parts = [];
      if (entry.gpu != null) parts.push(percent(entry.gpu / Math.max(1, entry.gpuCards.length)));
      if (entry.gpuCards.length) parts.push('卡 ' + entry.gpuCards.join(','));
      return { secondary: parts.join(' · '), primary: entry.gpuMemory > 0 ? byteText(entry.gpuMemory) : '—' };
    }
    case 'disk':
      return { secondary: '读 ' + rateText(entry.diskRead), primary: '写 ' + rateText(entry.diskWrite) };
    default:
      return { secondary: '', primary: '' };
  }
}

/** 占得最多的几个程序（本机）或用户（服务器）。服务器的磁盘只看容量，不按人算。 */
function consumerLines(stats, resource, local) {
  if (!local && resource === 'disk') return [];
  const who = local ? '程序' : '用户';
  if (!stats.consumers) return [{ text: local ? '正在统计各程序…' : '正在统计各用户…', quiet: true }];
  const lines = [{ caption: CAPTION[resource](who, local) }];
  const top = topConsumers(stats, resource);
  if (!top.length) lines.push({ text: EMPTY[resource](who, local), quiet: true });
  for (const entry of top) {
    const { secondary, primary } = columns(entry, resource, stats, local);
    lines.push({ entry: entry.name, secondary, primary, tip: entry.processes > 1 ? `${entry.name}：${entry.processes} 个进程` : entry.name });
  }
  return lines;
}

/** localBase：本机磁盘按多少进位（Windows 资源管理器按 1024，Mac 访达按 1000）。
 *  details 按「看哪一样」分开：{ cpu, gpu, memory, disk }，界面只画点开的那一样。 */
function machineRow(machine, now, localBase) {
  const stats = machine.stats;
  const local = machine.link.state === 'local';
  const offline = machine.link.state === 'offline';
  const age = machine.updated != null ? now - machine.updated : 0;
  const stale = !local && age > 20000; // 服务器的数据超过 20 秒没更新：变灰
  const base = local ? localBase : 1024;
  const disk = primaryDisk(stats);
  const gpus = stats.gpus || [];
  const tip = (res) => (local ? '点一下看哪些程序在用' : res === 'disk' ? '点一下看各个盘' : '点一下看哪些用户在用');

  let note = null;
  let gauges = null;
  if (offline) note = '连不上：' + (machine.link.reason || '连接断开，稍后重试');
  else if (machine.updated == null) note = local ? '读取中…' : '连接中…';
  else {
    // 服务器上显示的是主目录所在的盘（比如 /home），名字短就直接写出来。
    const diskLabel = !local && disk && disk.mount !== '/' && disk.mount.length <= 6 ? disk.mount : '磁盘';
    const memory = memoryFraction(stats);
    const diskValue = disk ? diskFraction(disk) : null;
    const gauge = (res, label, fraction, text = percent(fraction)) => ({ res, label, text, fraction, level: usageLevel(fraction), tip: tip(res) });
    gauges = [gauge('cpu', 'CPU', stats.cpu)];
    // 本机的 GPU 是一格；服务器的显卡单独一行（下面的 gpu）。
    if (local && gpus.length) gauges.push(gauge('gpu', 'GPU', gpuFraction(stats)));
    gauges.push(gauge('memory', '内存', memory), gauge('disk', diskLabel, diskValue, percent(diskValue, true)));
  }
  const gpu = !local && machine.updated != null && !offline && gpus.length ? gpuSummary(gpus) : null;

  let details = null;
  if (machine.updated != null) {
    const head = stale ? [{ text: `这是 ${Math.floor(age / 1000)} 秒前的数据`, level: 'orange' }] : [];
    const overview = [];
    if (stats.cores != null) overview.push(`${stats.cores} 核`);
    if (stats.load != null) overview.push('负载 ' + (stats.load >= 100 ? stats.load.toFixed(0) : stats.load.toFixed(2)));
    const cpu = [...head];
    if (overview.length) cpu.push({ text: overview.join(' · ') });
    const memory = [...head];
    if (stats.memoryUsed != null && stats.memoryTotal != null) memory.push({ text: `内存 ${byteText(stats.memoryUsed)} / ${byteText(stats.memoryTotal)}` });
    const gpuLines = [...head];
    if (local) {
      gpus.forEach((g, i) => {
        const name = gpus.length > 1 ? `GPU ${i}` : 'GPU';
        gpuLines.push({ text: g.memoryTotal > 0
          ? `${name} ${percent(g.utilization)} · 显存 ${byteText(g.memoryUsed)} / ${byteText(g.memoryTotal)}`
          : `${name} ${percent(g.utilization)} · 占用显存 ${byteText(g.memoryUsed)}` });
      });
    } else if (gpus.length > 1) {
      gpus.forEach((g, i) => gpuLines.push({ text: `GPU ${i}  ${percent(g.utilization)}  显存 ${byteText(g.memoryUsed)} / ${byteText(g.memoryTotal)}` }));
    }
    const disks = [...head];
    for (const d of sortedDisks(stats).slice(0, 12)) {
      const f = diskFraction(d);
      disks.push({
        disk: local ? '磁盘' : d.mount,
        size: `${byteText(d.used, base)} / ${byteText(diskTotal(d), base)}`,
        text: percent(f, true),
        level: f >= 0.9 ? 'red' : f >= 0.75 ? 'orange' : null,
      });
    }
    details = {
      cpu: cpu.concat(consumerLines(stats, 'cpu', local)),
      memory: memory.concat(consumerLines(stats, 'memory', local)),
      disk: disks.concat(consumerLines(stats, 'disk', local)),
      gpu: gpus.length ? gpuLines.concat(consumerLines(stats, 'gpu', local)) : null,
    };
  }
  return {
    id: machine.id,
    name: machine.name,
    local,
    note,
    gauges,
    stale,
    gpu,
    gpuTip: '点一下看谁在用显卡',
    details,
    label: `${machine.name} CPU ${percent(stats.cpu)} 内存 ${percent(memoryFraction(stats))}`,
  };
}

/** 「资源监控」一栏。折叠时把本机的几个数直接写在标题上。 */
function systemSection(machines, now, { folded = false, localBase = 1024 } = {}) {
  let title = '资源监控';
  const local = machines.find((m) => m.link.state === 'local');
  if (folded && local && local.updated != null) {
    const s = local.stats;
    const disk = primaryDisk(s);
    const parts = ['资源监控', `CPU ${percent(s.cpu)}`];
    if (s.gpus && s.gpus.length) parts.push(`GPU ${percent(gpuFraction(s))}`);
    parts.push(`内存 ${percent(memoryFraction(s))}`, `磁盘 ${percent(disk ? diskFraction(disk) : null, true)}`);
    title = parts.join(' · ');
  }
  return { title, folded, rows: folded ? [] : machines.map((m) => machineRow(m, now, localBase)) };
}

module.exports = {
  byteText, percent, usageLevel, elapsed, ago, aiRow, aiCounts, aiSection, aiUsage,
  shareText, coresText, rateText, consumerLines, machineRow, systemSection, sortedDisks, ALERT,
};
