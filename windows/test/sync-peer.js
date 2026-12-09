'use strict';
// 测试用的「Windows 设备」：Mac 版的自检用它检查 Mac 和 Windows 真的能互相同步（经过一个本机起的同步服务）。
// 运行：ELECTRON_RUN_AS_NODE=1 <Electron> test/sync-peer.js <数据文件夹>
// 一行一个 JSON 命令，回一行 JSON：{"id":1,"cmd":"join","link":"floattodo://pair?…"} → {"id":1,"ok":true}
//   join {link} / add {title} / toggle {title} / rename {title,to} / addSub {item,title} / toggleSub {item,title}
//   / delete {title} / state → {titles, flat, phase, pending} / stop

const path = require('path');
const readline = require('readline');
const { TodoStore } = require('../src/core/store');
const { SyncEngine, FileSecretStore } = require('../src/core/syncengine');
const { SyncMap } = require('../src/core/sync');

const dir = path.resolve(process.argv[2] || '.');
const store = new TodoStore(dir);
const engine = new SyncEngine({
  store, secrets: new FileSecretStore(path.join(dir, 'sync-secrets.json')), fetch: globalThis.fetch,
  deviceName: 'Windows 测试', pollWait: 3, debounce: 100,
});

const item = (title) => {
  const found = store.items.find((i) => i.title === title);
  if (!found) throw new Error(`没有「${title}」`);
  return found;
};
const sub = (itemTitle, title) => {
  const walk = (list) => { for (const n of list) { if (n.title === title) return n; const r = walk(n.children); if (r) return r; } return null; };
  const found = walk(item(itemTitle).children);
  if (!found) throw new Error(`没有子项「${title}」`);
  return found;
};
const subs = (list) => list.map((n) => (n.done ? '✓' : '') + n.title + (n.children.length ? `(${subs(n.children)})` : '')).join(',');

const commands = {
  join: (c) => engine.join(c.link),
  add: (c) => { if (!store.add(c.title)) throw new Error('加不进去'); },
  toggle: (c) => store.toggle(item(c.title).id),
  rename: (c) => store.rename(item(c.title).id, c.to),
  delete: (c) => store.delete(item(c.title).id),
  addSub: (c) => { if (!store.addSubItem(c.title, item(c.item).id)) throw new Error('加不进去'); },
  toggleSub: (c) => store.toggleSub(sub(c.item, c.title).id),
  state: () => ({
    titles: store.items.map((i) => (i.done ? '✓' : '') + i.title + (i.children.length ? `(${subs(i.children)})` : '')),
    flat: SyncMap.flatten({ items: store.items, categories: store.categories }),
    phase: engine.phase.kind,
    pending: engine.pendingCount,
  }),
  stop: () => { engine.stop(); setTimeout(() => process.exit(0), 50); },
};

const reply = (value) => process.stdout.write(JSON.stringify(value) + '\n');
readline.createInterface({ input: process.stdin }).on('line', async (line) => {
  let c;
  try { c = JSON.parse(line); } catch { return; }
  try {
    const result = await commands[c.cmd](c);
    reply({ id: c.id, ok: true, ...(result || {}) });
  } catch (error) {
    reply({ id: c.id, ok: false, error: error && error.message ? error.message : String(error) });
  }
});
process.stdin.on('end', () => { engine.stop(); process.exit(0); });
