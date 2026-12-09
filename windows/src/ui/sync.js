'use strict';
// 「同步」窗口：连上自己的服务器、添加设备（二维码 / 配对链接）、看设备列表、断开。
// 真正干活的在主程序里（core/syncengine.js）；这里只画、只把点击转过去。

const api = window.floattodo.sync;
const $ = (selector) => document.querySelector(selector);
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

const DEVICE_ICONS = {
  phone: '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3"><rect x="4.5" y="1.5" width="7" height="13" rx="1.6"/><path d="M7 12.5h2"/></svg>',
  laptop: '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3"><rect x="2.5" y="3" width="11" height="7.5" rx="1"/><path d="M1 13h14"/></svg>',
  pc: '<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3"><rect x="1.5" y="2.5" width="13" height="8.5" rx="1"/><path d="M6 14h4M8 11v3"/></svg>',
};

const page = { state: null, busy: false, message: '', copied: false };

function deviceIcon(name) {
  const lower = String(name).toLowerCase();
  if (lower.includes('iphone') || lower.includes('ipad') || lower.includes('手机')) return DEVICE_ICONS.phone;
  if (lower.includes('windows') || lower.includes('desktop') || lower.includes('pc')) return DEVICE_ICONS.pc;
  return DEVICE_ICONS.laptop;
}

function ago(ms, now = Date.now()) {
  const seconds = (now - ms) / 1000;
  if (seconds < 60) return '刚刚';
  if (seconds < 3600) return `${Math.floor(seconds / 60)} 分钟前`;
  if (seconds < 86400) return `${Math.floor(seconds / 3600)} 小时前`;
  const d = new Date(ms);
  return `${d.getMonth() + 1}月${d.getDate()}日`;
}

function hostOf(server) {
  try { return new URL(server).host; } catch { return server; }
}

function status(s) {
  switch (s.phase.kind) {
    case 'connecting': return { text: '正在连接…', dot: 'wait' };
    case 'ok': return { text: '已同步' + (s.lastSync ? `（${ago(s.lastSync)}）` : ''), dot: 'ok' };
    case 'offline': return { text: `暂时连不上，会自动重试：${s.phase.text}`, dot: 'wait' };
    case 'failed': return { text: s.phase.text, dot: 'bad' };
    case 'revoked': return { text: '这台电脑已经被移出同步。断开以后可以重新配对。', dot: 'bad' };
    default: return { text: '没有连上', dot: '' };
  }
}

function render() {
  const s = page.state;
  if (!s) return;
  $('#setup').hidden = s.connected;
  $('#connected').hidden = !s.connected;
  $('#busy').hidden = !page.busy || s.connected;
  $('#message').hidden = !page.message;
  $('#message').textContent = page.message;
  $('#join').disabled = page.busy || !$('#link').value.trim();
  $('#create').disabled = page.busy || !$('#server').value.trim();

  if (s.connected) {
    const st = status(s);
    $('#dot').className = 'dot ' + st.dot;
    $('#status-title').textContent = st.text;
    $('#status-detail').textContent = `${hostOf(s.server)} · 本机叫「${s.deviceName}」` + (s.pendingCount > 0 ? ` · ${s.pendingCount} 处改动待上传` : '');
    $('#sync-now').disabled = s.phase.kind === 'revoked';

    $('#pairing').hidden = !s.pairing;
    if (s.pairing) {
      if ($('#qr').dataset.link !== s.pairing.link) {
        $('#qr').innerHTML = s.pairing.qr || '';
        $('#qr').dataset.link = s.pairing.link;
      }
      const e = new Date(s.pairing.expires);
      $('#expiry').textContent = `只能用一次，${String(e.getHours()).padStart(2, '0')}:${String(e.getMinutes()).padStart(2, '0')} 前有效。`;
      $('#copy').textContent = page.copied ? '已复制' : '复制配对链接';
    } else {
      $('#qr').dataset.link = '';
    }

    const box = $('#devices');
    if (!s.devices.length) {
      box.innerHTML = `<p class="hint">${s.phase.kind === 'ok' ? '正在读设备列表…' : '连上以后显示'}</p>`;
    } else {
      box.innerHTML = s.devices.map((d) => `
        <div class="device">
          <span class="kind">${deviceIcon(d.name)}</span>
          <span class="name">${esc(d.name)}</span>
          ${d.current ? '<span class="tag">本机</span>' : ''}
          <span class="spacer"></span>
          ${d.current ? '' : `<span class="ago">${esc(ago(d.lastSeen * 1000))}</span><button class="link" data-remove="${esc(d.id)}" data-name="${esc(d.name)}">移出</button>`}
        </div>`).join('');
    }
    $('#add-device').hidden = !!s.pairing;
    $('#add-device').disabled = page.busy || s.phase.kind === 'revoked';
    $('#key-where').textContent = s.keyWhere || '';
  }
  requestAnimationFrame(() => {
    api.resize(Math.ceil(document.getElementById('page').getBoundingClientRect().height));
    window.floattodo.rendered();
  });
}

/** 做一件可能要等的事：期间按钮变灰，出错了在下面用红字写出来。 */
async function run(fn) {
  page.busy = true;
  page.message = '';
  render();
  try {
    const result = await fn();
    if (result && result.error) page.message = result.error;
    return result;
  } finally {
    page.busy = false;
    render();
  }
}

$('#link').addEventListener('input', render);
$('#server').addEventListener('input', render);
$('#link').addEventListener('keydown', (e) => { if (e.key === 'Enter' && !$('#join').disabled) $('#join').click(); });
$('#server').addEventListener('keydown', (e) => { if (e.key === 'Enter' && !$('#create').disabled) $('#create').click(); });
$('#join').addEventListener('click', async () => {
  const result = await run(() => api.join($('#link').value));
  if (result && !result.error) $('#link').value = '';
  render();
});
$('#create').addEventListener('click', () => run(() => api.create($('#server').value)));
$('#sync-now').addEventListener('click', () => api.now());
$('#add-device').addEventListener('click', () => { page.copied = false; run(() => api.pair()); });
$('#pair-done').addEventListener('click', () => {
  api.closePairing();
  api.devices();
});
$('#copy').addEventListener('click', async () => {
  await api.copyLink();
  page.copied = true;
  render();
});
$('#disconnect').addEventListener('click', () => run(() => api.disconnect()));
$('#devices').addEventListener('click', (e) => {
  const button = e.target.closest('[data-remove]');
  if (button) run(() => api.remove(button.dataset.remove, button.dataset.name));
});

// 刚连上（新建、加入）或者刚打开窗口：读一次设备列表。
let knownDevice = '';
function receive(state) {
  page.state = state;
  render();
  const device = state.connected ? state.device : '';
  if (device && device !== knownDevice) api.devices();
  knownDevice = device;
}

window.floattodo.on('sync:state', receive);
api.state().then(receive);
// 「几分钟前」跟着时间变。
setInterval(render, 30000);

// 界面测试用
window.__sync = { page, render };
