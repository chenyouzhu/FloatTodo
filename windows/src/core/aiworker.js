'use strict';
// 在后台线程里扫描 AI 对话记录（翻文件夹、拷数据库都在这里做，浮窗不会因此卡一下）。
// 主程序发 { now }，这里回 { snapshots }。

const { parentPort, workerData } = require('worker_threads');
const { AIScanner } = require('./aiscan');

const scanner = new AIScanner(workerData || {});
parentPort.on('message', (message) => {
  let snapshots = [];
  try { snapshots = scanner.scan(message && message.now ? message.now : Date.now()); } catch { snapshots = []; }
  parentPort.postMessage({ snapshots });
});
