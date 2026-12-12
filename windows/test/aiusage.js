'use strict';
// 「AI 对话」一栏顶上的用量：和 Mac 版 SelfTestAI.swift 里「用量」那一节一样的检查。
// 只用临时文件夹里的模拟记录。

const fs = require('fs');
const path = require('path');
const http = require('http');
const u = require('../src/core/aiusage');
const mview = require('../src/core/monitorview');

async function run({ check, eq, root }) {
  process.stdout.write('AI 用量\n');
  const base = path.join(root, 'ai-usage');
  fs.mkdirSync(base, { recursive: true });
  const local = (y, m, d, h, min) => new Date(y, m - 1, d, h, min).getTime();
  const t0 = local(2026, 12, 8, 10, 0); // 周二上午

  // 文字
  check(u.windowName(300) === '5 小时' && u.windowName(10080) === '每周' && u.windowName(1440) === '1 天', 'AI·用量：额度窗口的叫法');
  const whens = [local(2026, 12, 8, 15, 20), local(2026, 12, 9, 8, 0), local(2026, 12, 11, 21, 5), local(2026, 12, 20, 9, 0)].map((x) => u.when(x, t0));
  check(eq(whens, ['15:20', '明天 08:00', '周五 21:05', '12月20日']), `AI·用量：重置时间写成今天 / 明天 / 周几 / 几月几日：${whens}`);
  const passed = { usedPercent: 64, minutes: 300, resetsAt: t0 - 60000 };
  check(u.currentWindow(passed, t0).usedPercent === 0 && u.resetText(passed, t0) === '已重置', 'AI·用量：过了重置时间就从零开始');
  const weekly = { status: 'rejected', kind: 'seven_day_overage_included', resetsAt: local(2026, 12, 10, 21, 0), recorded: t0 };
  check(u.claudeText(weekly, t0).text === '每周额度用完了 · 周四 21:00 恢复' && u.claudeText(weekly, local(2026, 12, 10, 21, 1)).text === '没碰到上限'
    && u.claudeText(null, t0).warn === false, 'AI·用量：Claude 撞到每周上限时写几点恢复，过了恢复时间就不再提');
  const warning = { status: 'allowed_warning', kind: 'five_hour', resetsAt: local(2026, 12, 8, 13, 0), recorded: t0 };
  check(u.claudeText(warning, t0).text === '5 小时额度快用完了 · 13:00 重置', 'AI·用量：Claude 快到上限时提醒');

  // Codex：最后一条带额度的 token_count
  const home = path.join(base, 'home');
  const sessions = path.join(home, '.codex', 'sessions', '2026', '12', '08');
  const archived = path.join(home, '.codex', 'archived_sessions');
  fs.mkdirSync(sessions, { recursive: true });
  fs.mkdirSync(archived, { recursive: true });
  const r1 = Math.floor((t0 + 2 * 3600000) / 1000);
  const r2 = Math.floor((t0 + 3 * 86400000) / 1000);
  const rollout = [
    '{"timestamp":"2026-12-08T15:50:00.000Z","type":"session_meta","payload":{"id":"x","source":"cli"}}',
    '{"timestamp":"2026-12-08T15:55:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":3.0,"window_minutes":300,"resets_at":1},"secondary":null}}}',
    `{"timestamp":"2026-12-08T15:58:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10}},"rate_limits":{"limit_id":"codex","primary":{"used_percent":8.0,"window_minutes":300,"resets_at":${r1}},"secondary":{"used_percent":10.0,"window_minutes":10080,"resets_at":${r2}},"credits":{"has_credits":false}}}}`,
    '{"timestamp":"2026-12-08T15:59:00.000Z","type":"response_item","payload":{"type":"message","content":"像 \\"token_count\\" 和 \\"rate_limits\\":{ 这样的字"}}',
    '{"timestamp":"2026-12-08T16:00:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":null}}',
  ].join('\n') + '\n';
  fs.writeFileSync(path.join(sessions, 'rollout-2026-12-08T09-50-00-aaaa.jsonl'), rollout);
  const old = '{"timestamp":"2026-12-01T10:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":90.0,"window_minutes":300,"resets_in_seconds":600}}}}\n';
  const oldFile = path.join(archived, 'rollout-2026-12-01T04-00-00-bbbb.jsonl');
  fs.writeFileSync(oldFile, old);
  fs.utimesSync(oldFile, (t0 - 7 * 86400000) / 1000, (t0 - 7 * 86400000) / 1000);

  const legacy = u.codexLimits(Buffer.from(old));
  check(legacy && legacy.primary.resetsAt === Date.parse('2026-12-01T10:10:00Z'), 'AI·用量：旧版 Codex 记的「还有几秒重置」也认得');

  const state = path.join(base, 'ai-usage.json');
  const reader = new u.AIUsageReader({ home, stateFile: state, chunkSize: 1024 });
  let result = reader.read(t0, null);
  check(result.codex && eq(result.codex.primary, { usedPercent: 8, minutes: 300, resetsAt: r1 * 1000 })
    && result.codex.secondary.usedPercent === 10 && result.codex.secondary.minutes === 10080 && result.codex.recorded === Date.parse('2026-12-08T15:58:00Z'),
  'AI·用量：Codex 取最近一次记下的 5 小时和每周额度（跳过没有额度的记录、对话里的字、更早的文件）');
  check(result.antigravity === null && !result.claudePresent, 'AI·用量：没装的工具不显示');

  // Claude：找撞到上限的那一行（文件按 1 KB 一块读，有一行比一块还长）
  const project = path.join(home, '.claude', 'projects', '-tmp-demo');
  fs.mkdirSync(project, { recursive: true });
  const quota = (time, status, kind, resets) => JSON.stringify({
    type: 'assistant', timestamp: time, isApiErrorMessage: true, message: { role: 'assistant', content: [{ type: 'text', text: 'limit' }] },
    quotaLimits: { status, resetsAt: Math.floor(resets / 1000), rateLimitType: kind, isUsingOverage: false },
  });
  const filler = JSON.stringify({ type: 'user', message: { role: 'user', content: '长'.repeat(300) } });
  const huge = JSON.stringify({ type: 'user', message: { role: 'user', content: 'x'.repeat(3000) + ' 说到 "quotaLimits":{ 也不算' } });
  const transcript = path.join(project, 's1.jsonl');
  fs.writeFileSync(transcript, [filler, filler, huge, quota('2026-12-08T14:00:00.000Z', 'rejected', 'seven_day_overage_included', local(2026, 12, 10, 21, 0)), filler,
    quota('2026-12-01T14:00:00.000Z', 'rejected', 'five_hour', local(2026, 12, 1, 13, 0))].join('\n') + '\n');
  const staleFile = path.join(project, 's0.jsonl');
  fs.writeFileSync(staleFile, quota('2026-11-20T14:00:00.000Z', 'rejected', 'five_hour', local(2026, 12, 30, 0, 0)) + '\n');
  fs.utimesSync(staleFile, (t0 - 10 * 86400000) / 1000, (t0 - 10 * 86400000) / 1000);

  result = reader.read(t0, null);
  check(result.claudePresent && result.claudeLimit && result.claudeLimit.kind === 'seven_day_overage_included' && result.claudeLimit.recorded === Date.parse('2026-12-08T14:00:00Z'),
    `AI·用量：Claude 找到最近一次撞到上限的记录（跨块的行、超长的行、十天没动的文件都处理对了）：${result.claudeLimit && result.claudeLimit.kind}`);
  check(u.claudeText(result.claudeLimit, t0).text === '每周额度用完了 · 周四 21:00 恢复', 'AI·用量：Claude 那一行写着几点恢复');
  fs.appendFileSync(transcript, filler + '\n' + quota('2026-12-08T16:00:00.000Z', 'allowed_warning', 'five_hour', local(2026, 12, 8, 13, 0)) + '\n');
  result = reader.read(t0 + 10000, null);
  check(result.claudeLimit.kind === 'seven_day_overage_included', 'AI·用量：Claude 的记录 30 秒才重新看一次');
  result = reader.read(t0 + 31000, null);
  check(result.claudeLimit.status === 'allowed_warning' && result.claudeLimit.kind === 'five_hour', 'AI·用量：Claude 追加的新记录也读到');

  // Claude 应用自己存的用量（百分比）
  check(result.claudePlan === null, 'AI·用量：Claude 应用没存过用量时不显示进度条');
  const planFile = u.planCandidates(home, {})[0];
  fs.mkdirSync(path.dirname(planFile), { recursive: true });
  fs.writeFileSync(planFile, JSON.stringify({ version: 2, samples: [
    { t: t0 - 86400000, org: 'a', u: { sd: 40 } },
    { t: t0 - 3 * 3600000, org: 'b', u: { fh: 12, oa: 0, cw: 1 } },
    { t: t0 - 2 * 3600000, org: 'a', u: { sd: 63, xu: 0 } },
  ] }));
  result = reader.read(t0 + 62000, null);
  const plan = result.claudePlan;
  check(plan && plan.recorded === t0 - 2 * 3600000 && eq(plan.windows, [{ usedPercent: 63, minutes: 10080, resetsAt: local(2026, 12, 10, 21, 0), name: null, resetIsLatest: false }]),
    `AI·用量：Claude 取 Claude 应用最近一次查到的每周用量；每周几点重置从撞上限的记录推出来：${JSON.stringify(plan)}`);
  check(plan && u.resetLine(plan.windows[0], t0) === '周四 21:00 重置' && u.staleNote(plan.recorded, t0) === '2 小时前'
    && u.staleNote(t0 - 600000, t0) === null
    && u.resetLine({ usedPercent: 5, minutes: 10080, resetsAt: t0 - 1 }, t0) === '已重置'
    && u.resetLine({ usedPercent: 5, minutes: 10080, resetsAt: local(2026, 12, 13, 3, 0), resetIsLatest: true }, t0) === '最晚 周日 03:00 重置',
  'AI·用量：进度条下面写几点重置（只知道最晚几点的写「最晚」）；数是一小时以前的，在工具名下面写多久以前');
  check(u.nextWeekly(local(2026, 12, 8, 10, 0), local(2026, 12, 6, 3, 0)) === local(2026, 12, 13, 3, 0)
    && u.nextWeekly(local(2026, 12, 13, 3, 0), local(2026, 12, 6, 3, 0)) === local(2026, 12, 20, 3, 0)
    && u.nextWeekly(local(2026, 11, 30, 0, 0), local(2026, 12, 6, 3, 0)) === local(2026, 12, 6, 3, 0),
  'AI·用量：每周额度每 7 天同一时间重置，往前往后都推得对');
  const sample = { time: t0, values: { fh: 30, sd: 50, so: 10 } };
  const soon = t0 + 600000;
  const later = t0 + 5 * 3600000 + 1000;
  const fresh = u.claudePlan(sample, soon, null, null);
  const expired = u.claudePlan(sample, later, null, null);
  check(eq(fresh.windows.map((w) => w.minutes), [300, 10080]) && fresh.windows.every((w) => w.resetIsLatest)
    && eq(fresh.windows.map((w) => w.resetsAt), [t0 + 5 * 3600000, t0 + 7 * 86400000])
    && u.resetLine(fresh.windows[0], soon) === '最晚 15:00 重置'
    && u.currentWindow(expired.windows[0], later).usedPercent === 0 && u.resetLine(expired.windows[0], later) === '已重置',
  'AI·用量：Claude 不知道几点重置时写「最晚」几点（查完再过一个窗口那么久）；过了就算重置了；最多两个进度条');
  const exact = { status: 'allowed_warning', kind: 'five_hour', resetsAt: t0 + 3600000, recorded: t0 };
  check(u.claudePlan(sample, soon, null, exact).windows[0].resetsAt === t0 + 3600000
    && u.claudePlan(sample, soon, null, exact).windows[0].resetIsLatest === false
    && u.label(u.claudePlan({ time: t0, values: { so: 10 } }, soon, null, null).windows[0]) === '每周 Opus',
  'AI·用量：撞过 5 小时上限的话用准确的重置时间；Opus 额度单独叫');
  check(eq(u.latestPlanSample('{"version":1,"samples":[{"t":1000,"fh":5,"sd":null}]}'), { time: 1000, values: { fh: 5 } })
    && u.latestPlanSample('坏了') === null, 'AI·用量：Claude 应用旧版的用量记录也认得；文件坏了不出错');
  const chatOnly = path.join(base, 'chat-only');
  const chatFile = u.planCandidates(chatOnly, {})[0];
  fs.mkdirSync(path.dirname(chatFile), { recursive: true });
  fs.writeFileSync(chatFile, JSON.stringify({ version: 2, samples: [{ t: t0, org: 'a', u: { fh: 7, sd: 20 } }] }));
  const chatUsage = new u.AIUsageReader({ home: chatOnly }).read(soon, null);
  check(chatUsage.claudePresent && chatUsage.claudeLimit === null && chatUsage.claudePlan && chatUsage.claudePlan.windows.length === 2,
    'AI·用量：只用 Claude 应用、没用过 Claude Code，也显示 Claude 的用量');
  const appData = path.join(base, 'appdata');
  fs.mkdirSync(path.join(appData, 'Claude'), { recursive: true });
  check(u.planCandidates(chatOnly, { APPDATA: appData, LOCALAPPDATA: path.join(base, 'nothing') })[0] === path.join(appData, 'Claude', 'plan-usage-history.json'),
    'AI·用量：Windows 上到 %APPDATA%\\Claude 里找 Claude 应用存的用量');

  // Antigravity 的额度：问它在本机跑的服务（这里是测试自己开的假服务）
  const agHome = path.join(base, 'ag-home');
  const daemon = path.join(agHome, '.gemini', 'antigravity', 'daemon');
  fs.mkdirSync(daemon, { recursive: true });
  fs.writeFileSync(path.join(daemon, 'hub_999999.json'), JSON.stringify({ csrfToken: 'old-token', httpPort: 40001, httpsPort: 40002, lsVersion: '1', pid: 999999 }));
  check(u.liveHub(agHome) === null, 'AI·用量：Antigravity 关着（进程已经不在）时不去问');
  const reset1 = '2026-12-09T21:51:41Z';
  const reset2 = '2026-12-08T23:02:11Z';
  const status = JSON.stringify({ userStatus: { email: 'x', cascadeModelConfigData: { clientModelConfigs: [
    { label: 'Gemini 4 Neon (High)', quotaInfo: { remainingFraction: 0.2, resetTime: reset1 } },
    { label: 'Orchestrator (Neon)', quotaInfo: { remainingFraction: 0.2, resetTime: reset1 } },
    { label: 'Gemini 4 Carbon (Low)', quotaInfo: { remainingFraction: 0.2, resetTime: reset1 } },
    { label: 'Claude Opus 5.5 (Low)', quotaInfo: { resetTime: reset2 } },
    { label: 'Tab', modelOrAlias: {} },
  ] } } });
  const seen = [];
  let answer = 200;
  const server = http.createServer((req, res) => {
    let body = '';
    req.on('data', (c) => { body += c; });
    req.on('end', () => {
      seen.push({ method: req.method, url: req.url, token: req.headers['x-codeium-csrf-token'], protocol: req.headers['connect-protocol-version'], body });
      res.writeHead(answer, { 'Content-Type': 'application/json' });
      res.end(answer === 200 ? status : '{}');
    });
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  try {
    const port = server.address().port;
    fs.writeFileSync(path.join(daemon, `hub_${process.pid}.json`), JSON.stringify({ csrfToken: 'live-token', httpPort: port, httpsPort: 1, lsVersion: '1', pid: process.pid }));
    check(eq(u.liveHub(agHome), { port, token: 'live-token' }), 'AI·用量：找到还开着的 Antigravity 的本机服务');
    const agState = path.join(base, 'ag-usage.json');
    const agReader = new u.AIUsageReader({ home: agHome, stateFile: agState });
    let agUsage = agReader.read(t0, null);
    check(agUsage.antigravityPlan === null && agReader.agPending, 'AI·用量：问 Antigravity 的请求在后台跑，不卡住这一轮');
    await agReader.agPending;
    agUsage = agReader.read(t0 + 1000, null);
    const sent = seen[0] || {};
    check(seen.length === 1 && sent.method === 'POST' && sent.url === u.AG_PATH && sent.token === 'live-token' && sent.protocol === '1'
      && JSON.parse(sent.body).metadata.ideName === 'antigravity',
    'AI·用量：只问本机 127.0.0.1 上的 Antigravity 服务，带上它自己的访问令牌');
    const agWindows = agUsage.antigravityPlan ? agUsage.antigravityPlan.windows : [];
    check(eq(agWindows.map((w) => `${w.name} ${Math.round(w.usedPercent)}`), ['Claude 100', 'Gemini 80'])
      && eq(agWindows.map((w) => w.resetsAt), [Date.parse(reset2), Date.parse(reset1)])
      && agUsage.antigravityPlan.recorded === t0 && u.remaining(agWindows, t0) === 'Claude 还剩 0%，Gemini 还剩 20%',
    `AI·用量：Antigravity 共用一份额度的模型算一组，用系列名叫（不算 Orchestrator）；用完的那组算用了 100%；用得多的排前面：${JSON.stringify(agWindows)}`);
    const unused = u.antigravityPlan({ pools: [{ name: 'Claude', remaining: 1, resetsAt: t0 + 5 * 3600000 }], fetched: t0 });
    check(unused.windows[0].resetsAt === null && unused.windows[0].usedPercent === 0,
      'AI·用量：Antigravity 一点没用的那组不写重置时间（它给的只是从现在算起）');
    answer = 403;
    agReader.read(t0 + 30000, null);
    check(agReader.agPending === null && seen.length === 1, 'AI·用量：Antigravity 的额度一分钟问一次');
    agReader.read(t0 + 61000, null);
    await agReader.agPending;
    const failed = agReader.read(t0 + 62000, null);
    check(seen.length === 2 && failed.antigravityPlan && failed.antigravityPlan.recorded === t0 && u.agPools('坏了') === null,
      'AI·用量：问不到时留着上次的数');
    const savedText = fs.readFileSync(agState, 'utf8');
    const cached = new u.AIUsageReader({ home: path.join(base, 'nobody'), stateFile: agState }).read(t0 + 2 * 3600000, null);
    const afterReset = Date.parse(reset2) + 1000;
    check(cached.antigravityPlan && eq(cached.antigravityPlan.windows.map((w) => w.name), ['Claude', 'Gemini']) && cached.antigravityPlan.recorded === t0
      && u.staleNote(cached.antigravityPlan.recorded, t0 + 2 * 3600000) === '2 小时前'
      && u.currentWindow(cached.antigravityPlan.windows[0], afterReset).usedPercent === 0 && u.resetLine(cached.antigravityPlan.windows[0], afterReset) === '已重置'
      && !savedText.includes('token') && !savedText.includes('"x"'),
    'AI·用量：Antigravity 关掉以后（或重新打开浮窗）还显示上次的额度，注明是多久以前的；过了重置时间算从零开始；不存令牌和账号');
  } finally {
    server.close();
  }

  // Antigravity：今天的对话数和步数
  const counter = u.newCounter();
  u.updateCounter(counter, { a: 10, b: 4 }, '2026-12-08', t0);
  check(u.stepsToday(counter, { a: 10, b: 4 }) === 0, 'AI·用量：第一次打开时，Antigravity 的步数从现在开始算');
  u.updateCounter(counter, { a: 15, b: 4, c: 7 }, '2026-12-08', t0);
  check(u.stepsToday(counter, { a: 15, b: 4, c: 7 }) === 12, 'AI·用量：涨的步数 + 今天新开的对话的步数');
  u.updateCounter(counter, { a: 16, b: 4, c: 7 }, '2026-12-09', t0 + 86400000);
  check(u.stepsToday(counter, { a: 16, b: 4, c: 7 }) === 1 && eq(counter.base, { a: 15, b: 4, c: 7 }) && counter.from === null,
    'AI·用量：换了一天，从昨天最后看到的步数重新算（新的一天里走的 1 步）');

  const morning = local(2026, 12, 8, 9, 0);
  const row = (id, steps, modified, nested = false) => ({ id, steps, modified, nested });
  let ag = reader.countAntigravity([row('x', 20, morning), row('y', 5, morning - 86400000), row('sub', 3, morning, true)], t0);
  check(eq(ag, { conversations: 1, steps: 0, stepsSince: t0 }) && fs.existsSync(state), 'AI·用量：今天动过的顶层对话算 1 个；起点存进浮窗自己的数据文件夹');
  check(u.antigravityText(ag) === '今天 1 个对话 · 10:00 以来 0 步', 'AI·用量：第一天写明步数从几点算起');
  ag = reader.countAntigravity([row('x', 26, t0), row('y', 5, morning - 86400000), row('sub', 5, t0, true), row('new', 4, t0)], t0 + 5000);
  check(ag.conversations === 2 && ag.steps === 12, `AI·用量：Antigravity 今天 2 个对话、12 步（子对话的步数也算）：${JSON.stringify(ag)}`);
  const reopened = new u.AIUsageReader({ home, stateFile: state });
  check(reopened.counter.day === '2026-12-08' && reopened.counter.base.x === 20 && reopened.counter.from === t0
    && reopened.state.claudeWeeklyReset === local(2026, 12, 10, 21, 0), 'AI·用量：重新打开浮窗，今天的起点和 Claude 每周几点重置都还在');
  check(u.antigravityText({ conversations: 2, steps: 12, stepsSince: null }) === '今天 2 个对话 · 12 步'
    && u.antigravityText({ conversations: 0, steps: 0, stepsSince: null }) === '今天还没用', 'AI·用量：Antigravity 那一行的写法');

  // 和 Mac 版一样的显示
  const demo = u.usageDemo(t0);
  const lines = mview.aiUsage(demo, t0).lines;
  check(eq(lines.map((l) => l.name), ['Claude', 'Codex', 'Antigravity'])
    && eq(lines[0].gauges.map((g) => `${g.label} ${g.text} ${g.level} ${g.reset}`), ['5 小时 22% green 13:20 重置', '每周 46% green 周六 15:00 重置'])
    && eq(lines[1].gauges.map((g) => `${g.label} ${g.text} ${g.level} ${g.reset}`), ['5 小时 38% green 12:15 重置', '每周 81% orange 周五 10:00 重置'])
    && eq(lines[2].gauges.map((g) => `${g.label} ${g.text} ${g.level} ${g.reset}`), ['Gemini 64% green 明天 06:00 重置', 'Claude 12% green 15:10 重置'])
    && eq(lines.map((l) => l.note), [null, '5 小时前', null])
    && lines[2].tip.includes('Gemini 还剩 36%') && lines[2].tip.includes('今天 3 个对话 · 126 步'),
  `AI·用量：浮窗上每个工具一行；数是一小时以前的，在工具名下面注明：${JSON.stringify(lines.map((l) => [l.note, l.text || l.gauges.map((g) => g.reset).join('/')]))}`);
  const agOnlyCount = mview.aiUsage({ ...demo, antigravityPlan: null }, t0).lines[2];
  check(agOnlyCount.text === '今天 3 个对话 · 126 步' && !agOnlyCount.gauges && agOnlyCount.tip.includes('开着时'),
    'AI·用量：Antigravity 还没问到过额度时，写今天的对话数和步数');
  const limited = mview.aiUsage(u.usageDemo(t0, true), t0).lines[0];
  check(limited.warn && limited.text.startsWith('每周额度用完了 · ') && !limited.gauges, 'AI·用量：Claude 撞到上限时那一行变橙色，写几点恢复');
  const noPlan = mview.aiUsage({ ...demo, claudePlan: null }, t0).lines[0];
  check(noPlan.text === '没碰到上限' && !noPlan.warn && noPlan.tip.includes('Claude 图标'), 'AI·用量：Claude 应用没存过用量时写「没碰到上限」，提示点一下 Claude 图标');
  check(mview.aiSection([], t0, { usage: demo, folded: true }).usage === null && mview.aiSection([], t0, { usage: demo }).usage.lines.length === 3
    && mview.aiUsage({ claudePresent: false, claudeLimit: null, codex: null, antigravity: null, antigravityPlan: null }, t0) === null,
  'AI·用量：这一栏折叠时不显示；三个工具都没有时也不显示');
}

module.exports = { run };
