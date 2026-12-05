'use strict';
// 「AI 安排」窗口：写一段话 → 交给 AI → 看一遍拆出来的待办 → 加进浮窗。

const api = window.floattodo;
const $ = (selector) => document.querySelector(selector);
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const colorVar = (color) => `var(--c-${/^[a-z]+$/.test(color || '') ? color : 'gray'})`;

const page = {
  providers: {},
  settings: null,
  hasKey: false,
  keepsKeys: false,
  running: false,
  drafts: [],
};

// ---------------------------------------------------------------------------
// 画

function renderFooter() {
  const s = page.settings;
  const p = page.providers[s.provider];
  const key = s.provider === 'compatible' && !page.hasKey ? '不用 Key 或还没填' : page.hasKey ? 'Key 已存好' : '还没填 Key';
  $('#summary').textContent = `${p.shortTitle} · ${s.model} · ${key}`;
  $('#key-icon').innerHTML = ICON.key;
}

/** force：连正在打字的输入框也换掉（换了服务时）。 */
function renderSettings(force = false) {
  const s = page.settings;
  const p = page.providers[s.provider];
  $('#providers').innerHTML = Object.entries(page.providers)
    .map(([id, info]) => `<button data-provider="${id}" class="${id === s.provider ? 'on' : ''}">${esc(info.shortTitle)}</button>`).join('');
  const model = $('#model');
  if (force || document.activeElement !== model) model.value = s.model;
  model.placeholder = p.defaultModel;
  const url = $('#base-url');
  if (force || document.activeElement !== url) url.value = s.baseURL;
  url.placeholder = p.defaultBaseURL;
  $('#key').placeholder = page.hasKey ? '已存好（重新填会换掉）' : (s.provider === 'compatible' ? '本机的服务可以不填' : '粘贴你的 API Key');
  $('#remove-key').hidden = !page.hasKey;
  let hint = p.keyHint || '';
  if (s.provider === 'compatible') hint += ' DeepSeek、通义千问、Kimi、本机的 Ollama 等兼容 OpenAI 接口的服务都可以，接口地址写到 /v1 之类的那一层。';
  $('#key-hint').textContent = hint;
  $('#key-where').textContent = page.keepsKeys
    ? 'Key 用 Windows 自带的加密保存在这台电脑上，只有你的 Windows 账户能解开；不会写进待办的数据文件夹。'
    : 'Key 只在这次打开时有效，关掉浮窗就忘了。';
}

function stateClass(draft) {
  if (!draft.state) return 'state-none';
  if (draft.symbol === 'hourglass') return `state-${draft.state === 'upcoming' ? 'today' : draft.state}`;
  return `plan state-${draft.state}`;
}

function renderDrafts() {
  const box = $('#drafts');
  box.innerHTML = page.drafts.map((d, index) => {
    const pill = d.category ? `<span class="pill" style="--c:${colorVar(d.category.color)}">${esc(d.category.name)}</span>` : '';
    return `<div class="draft ${d.on ? '' : 'off'}" data-index="${index}">`
      + `<button class="tick" data-tick title="${d.on ? '不要这条' : '要这条'}">${icon(d.on ? 'checkboxOn' : 'checkbox')}</button>`
      + `<div class="body"><div class="title">${esc(d.title)}</div>`
      + `<div class="meta"><span class="when ${stateClass(d)}">${icon(d.symbol)}${esc(d.label)}</span>${pill}`
      + `${d.urgent ? `<span class="flag" title="紧急">${ICON.flagFill}</span>` : ''}`
      + `${d.daily ? `<span class="daily" title="每天重复">${ICON.repeat}</span>` : ''}</div>`
      // 子项：加进去以后在浮窗里还能改。
      + (d.steps || []).map((s) => `<div class="step" style="padding-left:${s.depth * 14}px">◦ ${esc(s.title)}</div>`).join('')
      + '</div></div>';
  }).join('');
  const count = page.drafts.filter((d) => d.on).length;
  $('#result-bar').hidden = page.drafts.length === 0;
  const apply = $('#apply');
  apply.textContent = `加进浮窗（${count} 条）`;
  apply.disabled = count === 0;
  $('#help').hidden = page.drafts.length > 0 || page.running || !$('#error').hidden || !$('#done').hidden;
}

function setRunning(running) {
  page.running = running;
  $('#status').hidden = !running;
  const run = $('#run');
  run.disabled = running;
  run.innerHTML = `${icon('sparkles')}${running ? '正在安排…' : '让 AI 安排'}`;
  renderDrafts();
}

function showError(message, code) {
  const box = $('#error');
  if (!message) { box.hidden = true; box.innerHTML = ''; return; }
  const fix = ['noKey', 'http', 'badURL'].includes(code) ? ' <button class="link" data-open-settings>打开设置</button>' : '';
  box.innerHTML = `${icon('warning')}<div>${esc(message)}${fix}</div>`;
  box.hidden = false;
}

// ---------------------------------------------------------------------------
// 做

async function run() {
  const text = $('#text').value.trim();
  if (!text) { showError('先写几句要做的事。'); $('#text').focus(); return; }
  if (page.running) return;
  showError(null);
  $('#done').hidden = true;
  $('#note').hidden = true;
  page.drafts = [];
  setRunning(true);
  const result = await api.plan.run(text, $('#context').checked);
  setRunning(false);
  if (!result.ok) {
    if (result.code !== 'cancelled') showError(result.error, result.code);
    renderDrafts();
    return;
  }
  page.drafts = result.drafts.map((d) => ({ ...d, on: true }));
  $('#note').textContent = result.note || '';
  $('#note').hidden = !result.note;
  if (!page.drafts.length) showError('AI 没有拆出要加的待办。换个说法再试试？');
  renderDrafts();
}

async function apply() {
  const chosen = page.drafts.filter((d) => d.on).map((d) => d.task);
  if (!chosen.length) return;
  const count = await api.plan.apply(chosen);
  page.drafts = [];
  $('#note').hidden = true;
  $('#text').value = '';
  const done = $('#done');
  done.textContent = `已经加进浮窗 ${count} 条。还有要安排的，接着写就行。`;
  done.hidden = false;
  renderDrafts();
}

async function switchProvider(provider) {
  await saveSettings();
  const result = await api.plan.settings(provider);
  page.settings = result.settings;
  page.hasKey = result.hasKey;
  await api.plan.saveSettings(page.settings);
  $('#key').value = '';
  renderSettings(true);
  renderFooter();
}

async function saveSettings() {
  const s = page.settings;
  s.model = $('#model').value.trim() || page.providers[s.provider].defaultModel;
  s.baseURL = $('#base-url').value.trim() || page.providers[s.provider].defaultBaseURL;
  s.includeContext = $('#context').checked;
  await api.plan.saveSettings(s);
  renderFooter();
}

function openSettings(open) {
  $('#settings').hidden = !open;
  if (open) {
    renderSettings(true);
    $(page.hasKey || page.settings.provider === 'compatible' ? '#model' : '#key').focus();
  }
}

// ---------------------------------------------------------------------------
// 事件

function wire() {
  $('#run').addEventListener('click', run);
  $('#cancel').addEventListener('click', () => api.plan.cancel());
  $('#apply').addEventListener('click', apply);
  $('#discard').addEventListener('click', () => { page.drafts = []; $('#note').hidden = true; renderDrafts(); });
  $('#drafts').addEventListener('click', (event) => {
    const row = event.target.closest('.draft');
    if (!row) return;
    const d = page.drafts[Number(row.dataset.index)];
    d.on = !d.on;
    renderDrafts();
  });
  $('#text').addEventListener('keydown', (event) => {
    if (event.isComposing || event.keyCode === 229) return;
    if (event.key === 'Enter' && (event.ctrlKey || event.metaKey)) { event.preventDefault(); run(); }
  });
  $('#context').addEventListener('change', saveSettings);
  $('#toggle-settings').addEventListener('click', () => openSettings($('#settings').hidden));
  $('#close-settings').addEventListener('click', async () => { await saveSettings(); openSettings(false); });
  $('#error').addEventListener('click', (event) => { if (event.target.closest('[data-open-settings]')) openSettings(true); });
  $('#providers').addEventListener('click', (event) => {
    const b = event.target.closest('[data-provider]');
    if (b && b.dataset.provider !== page.settings.provider) switchProvider(b.dataset.provider);
  });
  $('#model').addEventListener('change', saveSettings);
  $('#base-url').addEventListener('change', saveSettings);
  const saveKey = async () => {
    const key = $('#key').value.trim();
    if (!key) { $('#key').focus(); return; }
    await api.plan.saveKey(page.settings.provider, key);
    $('#key').value = '';
    page.hasKey = true;
    renderSettings();
    renderFooter();
    showError(null);
    openSettings(false);
  };
  $('#save-key').addEventListener('click', saveKey);
  $('#key').addEventListener('keydown', (event) => { if (event.key === 'Enter') { event.preventDefault(); saveKey(); } });
  $('#remove-key').addEventListener('click', async () => {
    await api.plan.removeKey(page.settings.provider);
    page.hasKey = false;
    renderSettings();
    renderFooter();
  });
  document.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    if (!$('#settings').hidden) { saveSettings(); openSettings(false); } else if (page.running) api.plan.cancel();
  });
  api.on('plan:text', (text) => {
    if (text) { $('#text').value = text; $('#done').hidden = true; }
    $('#text').focus();
  });
}

// 给界面测试用。
window.__plan = { page, run, apply };

async function start() {
  wire();
  const init = await api.plan.init();
  page.providers = init.providers;
  page.settings = init.settings;
  page.hasKey = init.hasKey[init.settings.provider];
  page.keepsKeys = init.keepsKeys;
  $('#context').checked = init.settings.includeContext;
  const initial = new URLSearchParams(location.search).get('text');
  if (initial) $('#text').value = initial;
  if (init.demo) {
    $('#text').value = init.demo.text;
    $('#note').textContent = init.demo.note;
    $('#note').hidden = false;
    page.drafts = init.demo.drafts.map((d) => ({ ...d, on: true }));
  }
  setRunning(false);
  renderFooter();
  renderDrafts();
  $('#text').focus();
  const end = $('#text').value.length;
  $('#text').setSelectionRange(end, end);
  requestAnimationFrame(() => api.rendered());
}

start();
