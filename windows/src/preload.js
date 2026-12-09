'use strict';
// 界面和主程序之间的桥：界面只能通过这几个函数改清单，碰不到文件和系统。
const { contextBridge, ipcRenderer } = require('electron');

const CHANNELS = new Set(['state', 'ui', 'due', 'notice', 'plan:text', 'monitors', 'flash', 'sound', 'sync:state']);

contextBridge.exposeInMainWorld('floattodo', {
  getState: () => ipcRenderer.invoke('state'),
  getMonitors: () => ipcRenderer.invoke('monitors'),
  act: (name, ...args) => ipcRenderer.invoke('act', name, ...args),
  menu: (kind, ...args) => ipcRenderer.invoke('menu', kind, ...args),
  openPlanner: (text) => ipcRenderer.invoke('plan:open', text),
  rendered: () => ipcRenderer.send('rendered'),
  on(channel, fn) {
    if (!CHANNELS.has(channel)) return;
    ipcRenderer.on(channel, (event, ...args) => fn(...args));
  },
  plan: {
    init: () => ipcRenderer.invoke('plan:init'),
    settings: (provider) => ipcRenderer.invoke('plan:settings', provider),
    saveSettings: (settings) => ipcRenderer.invoke('plan:saveSettings', settings),
    saveKey: (provider, key) => ipcRenderer.invoke('plan:saveKey', provider, key),
    removeKey: (provider) => ipcRenderer.invoke('plan:removeKey', provider),
    run: (text, includeContext) => ipcRenderer.invoke('plan:run', text, includeContext),
    cancel: () => ipcRenderer.invoke('plan:cancel'),
    apply: (tasks) => ipcRenderer.invoke('plan:apply', tasks),
  },
  sync: {
    state: () => ipcRenderer.invoke('sync:state'),
    create: (server) => ipcRenderer.invoke('sync:create', server),
    join: (link) => ipcRenderer.invoke('sync:join', link),
    now: () => ipcRenderer.invoke('sync:now'),
    pair: () => ipcRenderer.invoke('sync:pair'),
    closePairing: () => ipcRenderer.invoke('sync:closePairing'),
    devices: () => ipcRenderer.invoke('sync:devices'),
    copyLink: () => ipcRenderer.invoke('sync:copyLink'),
    remove: (id, name) => ipcRenderer.invoke('sync:remove', id, name),
    disconnect: () => ipcRenderer.invoke('sync:disconnect'),
    resize: (height) => ipcRenderer.send('sync:resize', height),
  },
});
