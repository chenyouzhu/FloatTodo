'use strict';
// 在后台线程里扫描 AI 对话记录（翻文件夹、拷数据库都在这里做，浮窗不会因此卡一下）。
// 主程序发 { now }，这里回 { snapshots, usage }。

const { parentPort, workerData } = require('worker_threads');
const { AIScanner } = require('./aiscan');
const { AIUsageReader } = require('./aiusage');

const options = workerData || {};
const scanner = new AIScanner(options);
const reader = new AIUsageReader({ home: options.home, env: options.env || {}, stateFile: options.usageState || null });
parentPort.on('message', (message) => {
  const now = message && message.now ? message.now : Date.now();
  let snapshots = [];
  let usage = null;
  try { snapshots = scanner.scan(now); } catch { snapshots = []; }
  try { usage = reader.read(now, scanner.antigravityRows()); } catch { usage = null; }
  parentPort.postMessage({ snapshots, usage });
});
