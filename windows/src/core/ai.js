'use strict';
// 「AI 安排」（和 Mac 版 AIPlanner.swift 一样）：把用户的一段话交给 Claude / GPT / 兼容 OpenAI 的接口，
// 要它按固定的 JSON 格式拆成一条条待办。

const { decodeEnvelope } = require('./plan');

const PROVIDERS = {
  claude: {
    title: 'Claude', shortTitle: 'Claude', defaultModel: 'claude-opus-5-5', defaultBaseURL: 'https://api.anthropic.com',
    keyHint: '在 platform.claude.com 的 API Keys 里新建一个（以 sk-ant- 开头）。',
  },
  openai: {
    title: 'GPT（OpenAI）', shortTitle: 'GPT', defaultModel: 'gpt-6.2-sol', defaultBaseURL: 'https://api.openai.com/v1',
    keyHint: '在 platform.openai.com 的 API keys 里新建一个（以 sk- 开头）。',
  },
  compatible: {
    title: '其他（兼容 OpenAI 的接口）', shortTitle: '兼容接口', defaultModel: 'deepseek-chat', defaultBaseURL: 'https://api.deepseek.com',
    keyHint: '填那家服务给的 Key；本机的 Ollama 这类不需要 Key，随便填一个就行。',
  },
};

class AIPlanError extends Error {
  constructor(code, detail = '', status = 0) {
    super(AIPlanError.describe(code, detail, status));
    this.code = code;
    this.detail = detail;
    this.status = status;
  }

  static describe(code, detail, status) {
    switch (code) {
      case 'noKey': return '还没有填 API Key。点下面的「设置」填一个。';
      case 'emptyText': return '先写几句要做的事。';
      case 'badURL': return `接口地址看不懂：${detail}`;
      case 'network': return `连不上 AI 服务（${detail}）。检查一下网络；在国内连 Claude / GPT 一般要开代理（浮窗用的是 Windows 的代理设置），或者在设置里换成 DeepSeek 这类国内的服务。`;
      case 'http':
        if (status === 401 || status === 403) return `API Key 不对或没有权限（${status}）：${detail}`;
        if (status === 404) return `找不到这个模型或地址（404），检查一下模型名：${detail}`;
        if (status === 429) return `请求太多或额度用完了（429），过一会儿再试：${detail}`;
        return `AI 服务出错（${status}）：${detail}`;
      case 'refused': return 'AI 没有接这个请求' + (detail ? `：${detail}` : '。');
      case 'truncated': return 'AI 的回复太长被截断了，少写几件事再试一次。';
      case 'cancelled': return '已取消。';
      default: return `AI 的回复看不懂：${detail}`;
    }
  }
}

/** 发给 AI 的背景：现在几点、有哪些类型、清单里已经有什么。 */
function planContext(store, now, include) {
  const names = store.categories.map((c) => c.name);
  if (!include) return { now, categories: names, scheduled: [], pending: [] };
  const open = store.items.filter((i) => !i.done);
  const scheduled = store.byTime(open.filter((i) => i.due && i.due.dayOffset(now) >= 0))
    .slice(0, 40)
    .map((i) => `${i.due.string} ${i.title}${i.dueKind === 'deadline' ? '（截止）' : ''}`);
  const pending = open.filter((i) => !i.due).slice(0, 40).map((i) => i.title);
  return { now, categories: names, scheduled, pending };
}

const INSTRUCTIONS = `你是待办小工具「浮窗待办」里的安排助手。用户会用一段话说接下来要做的几件事，你把它们拆成一条条待办交回来。

每一条的字段：
- title：简短的待办标题，用用户的语言。日期、时间、紧急这些已经单独填了的信息不要再写进标题。
- category：从用户给的「类型」里选一个最合适的名字；都不合适或没有类型时填 null。不要自己造类型。
- urgent：只有用户明确说紧急、很急、尽快、马上时才是 true。
- kind：
  - "plan"：安排在某一天（或某个时间段）去做的事。到那天才会出现在用户的清单里。
  - "deadline"：要在某天（某个时刻）之前完成的事，比如「周五前交稿」。会一直显示，倒数到期限。
  - "todo"：没有具体日子、随时要做的事。会一直显示。
- date：YYYY-MM-DD。「今天」「明天」「周五」「下周一」都按下面给的「现在」换算成具体日期。kind 是 "todo" 时填 null。
- start、end：24 小时制 HH:MM。用户说了几点就填 start；说了到几点或者多长时间就填 end；没说时间就都填 null。截止的事不填 end。
- daily：每天都要做的事才是 true。
- children：这件事下面要一样一样做或准备的子项（比如「订实验用品」下面的「抗体」「枪头」），每个子项可以再分一层 children。只有用户提到了具体的几样、或者明确让你拆成步骤时才填；没有就填 []，不要为了拆而拆。子项只写简短的标题。

安排时：
- 用户让你帮忙排时间（比如「帮我排一下」「安排一下时间」）时，给每件事在合适的日子里排一个合理的时间段：一般在 9:00 到 18:00 之间，避开「已经排了时间的」那些，事和事之间留点空。用户没让你排、也没说时间的，就不要自己加时间。
- 不要重复加「清单里还没做完的」已经有的事。
- 一句话里有几件事就拆成几条；只是补充说明的话不要单独成一条。

note：用一两句话（用户的语言）告诉用户你是怎么安排的，或者哪里拿不准需要用户确认。没什么要说的就写一句简短的总结。`;

/** 要求 AI 按这个格式回答（JSON Schema）。类型名做成枚举，免得它自己造。 */
function schema(categories) {
  const nullable = (s) => ({ anyOf: [s, { type: 'null' }] });
  const category = categories.length
    ? nullable({ type: 'string', enum: categories })
    : { type: 'null', description: '没有类型，填 null' };
  // 子项最多两层（连同待办本身三级）。
  const leaf = {
    type: 'object',
    properties: { title: { type: 'string' } },
    required: ['title'],
    additionalProperties: false,
  };
  const step = {
    type: 'object',
    properties: { title: { type: 'string' }, children: { type: 'array', items: leaf } },
    required: ['title', 'children'],
    additionalProperties: false,
  };
  const task = {
    type: 'object',
    properties: {
      title: { type: 'string', description: '简短的待办标题' },
      category,
      urgent: { type: 'boolean' },
      kind: { type: 'string', enum: ['plan', 'deadline', 'todo'] },
      date: nullable({ type: 'string', description: 'YYYY-MM-DD' }),
      start: nullable({ type: 'string', description: 'HH:MM，24 小时制' }),
      end: nullable({ type: 'string', description: 'HH:MM，24 小时制' }),
      daily: { type: 'boolean' },
      children: { type: 'array', items: step, description: '子项；没有就是空数组' },
    },
    required: ['title', 'category', 'urgent', 'kind', 'date', 'start', 'end', 'daily', 'children'],
    additionalProperties: false,
  };
  return {
    type: 'object',
    properties: { tasks: { type: 'array', items: task }, note: { type: 'string' } },
    required: ['tasks', 'note'],
    additionalProperties: false,
  };
}

const WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
const pad = (n) => String(n).padStart(2, '0');

function timeZoneName() {
  try { return Intl.DateTimeFormat().resolvedOptions().timeZone || 'local'; } catch { return 'local'; }
}

/** 每次都不一样的部分（放在用户消息里）。 */
function userMessage(text, context) {
  const n = context.now;
  const now = `${n.getFullYear()}-${pad(n.getMonth() + 1)}-${pad(n.getDate())} ${WEEKDAYS[n.getDay()]} ${pad(n.getHours())}:${pad(n.getMinutes())}`;
  const lines = [`现在：${now}（时区 ${timeZoneName()}）`];
  lines.push('类型：' + (context.categories.length ? context.categories.join('、') : '（没有）'));
  if (context.scheduled.length) {
    lines.push('已经排了时间的：');
    for (const s of context.scheduled) lines.push('- ' + s);
  }
  if (context.pending.length) {
    lines.push('清单里还没做完的：');
    for (const p of context.pending) lines.push('- ' + p);
  }
  lines.push('', '我要安排的事：', text);
  return lines.join('\n');
}

/** 这些模型支持服务器端的「被拒时换一个模型重试」（fallbacks）。 */
const FALLBACK_MODELS = new Set(['claude-opus-5-5', 'claude-opus-5', 'claude-fable-5-2', 'claude-fable-5-1', 'claude-sonnet-5-5']);

/** 老一些的模型不认 effort 参数。 */
function supportsEffort(model) {
  return !['claude-3', 'haiku-4', 'sonnet-4-5', 'sonnet-4-0', 'opus-4-0', 'opus-4-1', 'sonnet-4-2', 'opus-4-2']
    .some((old) => model.includes(old));
}

function baseURL(raw) {
  const base = String(raw || '').trim().replace(/[/ ]+$/, '');
  if (!/^https?:\/\//i.test(base)) throw new AIPlanError('badURL', raw);
  return base;
}

/** Claude（Messages API）的请求：{url, headers, body}。 */
function anthropicRequest(settings, key, text, context) {
  const url = baseURL(settings.baseURL) + '/v1/messages';
  const model = String(settings.model || '').trim();
  const output = { format: { type: 'json_schema', schema: schema(context.categories) } };
  if (supportsEffort(model)) output.effort = 'medium';
  const body = {
    model,
    max_tokens: 16000,
    system: INSTRUCTIONS,
    messages: [{ role: 'user', content: userMessage(text, context) }],
    output_config: output,
  };
  const headers = { 'content-type': 'application/json', 'x-api-key': key, 'anthropic-version': '2026-10-21' };
  if (FALLBACK_MODELS.has(model)) {
    // 万一被安全检查拒了，由服务器换一个模型接着做，不用我们再发一次。
    body.fallbacks = 'default';
    headers['anthropic-beta'] = 'server-side-fallback-2026-07-01';
  }
  return { url, headers, body };
}

/** GPT 和兼容接口（Chat Completions）的请求。 */
function openAIRequest(settings, key, text, context, { strictSchema, jsonMode = true }) {
  const url = baseURL(settings.baseURL) + '/chat/completions';
  let system = INSTRUCTIONS;
  if (!strictSchema) {
    // 兼容接口不一定支持按 JSON Schema 回答：把格式写进说明里。
    system += '\n\n只回答一个 JSON 对象（不要别的文字），格式符合这个 JSON Schema：\n' + JSON.stringify(schema(context.categories));
  }
  const body = {
    model: String(settings.model || '').trim(),
    messages: [{ role: 'system', content: system }, { role: 'user', content: userMessage(text, context) }],
  };
  if (strictSchema) {
    body.response_format = { type: 'json_schema', json_schema: { name: 'todo_plan', strict: true, schema: schema(context.categories) } };
  } else if (jsonMode) {
    body.response_format = { type: 'json_object' };
  }
  const headers = { 'content-type': 'application/json' };
  if (key) headers.authorization = `Bearer ${key}`;
  return { url, headers, body };
}

/** 出错时服务返回的说明。 */
function errorMessage(text) {
  try {
    const object = JSON.parse(text);
    if (object && object.error && typeof object.error.message === 'string') return object.error.message;
    if (object && typeof object.error === 'string') return object.error;
    if (object && typeof object.message === 'string') return object.message;
  } catch { /* 不是 JSON */ }
  return String(text || '').slice(0, 300);
}

/** 从回复的文字里取出 JSON：容忍前后多了几句话或 ```json 代码块。 */
function envelopeFromText(text) {
  let body = String(text || '').trim();
  const open = body.search(/[{[]/);
  const close = Math.max(body.lastIndexOf('}'), body.lastIndexOf(']'));
  if (open >= 0 && close > open) body = body.slice(open, close + 1);
  if (!body) throw new AIPlanError('badReply', '回复是空的');
  try {
    return decodeEnvelope(body);
  } catch {
    throw new AIPlanError('badReply', body.slice(0, 200));
  }
}

function parseAnthropic(text, status) {
  if (status < 200 || status >= 300) throw new AIPlanError('http', errorMessage(text), status);
  let object;
  try { object = JSON.parse(text); } catch { throw new AIPlanError('badReply', '不是 JSON'); }
  if (object.stop_reason === 'refusal') {
    throw new AIPlanError('refused', (object.stop_details && object.stop_details.explanation) || '');
  }
  if (object.stop_reason === 'max_tokens') throw new AIPlanError('truncated');
  const blocks = Array.isArray(object.content) ? object.content : [];
  return envelopeFromText(blocks.filter((b) => b && b.type === 'text').map((b) => b.text || '').join(''));
}

function parseOpenAI(text, status) {
  if (status < 200 || status >= 300) throw new AIPlanError('http', errorMessage(text), status);
  let object;
  try { object = JSON.parse(text); } catch { throw new AIPlanError('badReply', '没有找到回复内容'); }
  const choice = Array.isArray(object.choices) ? object.choices[0] : null;
  const message = choice && choice.message;
  if (!message) throw new AIPlanError('badReply', '没有找到回复内容');
  if (typeof message.refusal === 'string' && message.refusal) throw new AIPlanError('refused', message.refusal);
  if (choice.finish_reason === 'length') throw new AIPlanError('truncated');
  return envelopeFromText(typeof message.content === 'string' ? message.content : '');
}

/** 发出去。options.fetch 可以换成假的（测试用）；options.signal 用来取消。 */
async function runPlanner(settings, key, text, context, options = {}) {
  const doFetch = options.fetch || globalThis.fetch;
  const clean = String(text || '').trim();
  if (!clean) throw new AIPlanError('emptyText');
  const apiKey = String(key || '').trim();
  if (settings.provider !== 'compatible' && !apiKey) throw new AIPlanError('noKey');

  const send = async (request) => {
    let response;
    try {
      const signals = [AbortSignal.timeout(180000)];
      if (options.signal) signals.push(options.signal);
      response = await doFetch(request.url, {
        method: 'POST', headers: request.headers, body: JSON.stringify(request.body), signal: AbortSignal.any(signals),
      });
      return { text: await response.text(), status: response.status };
    } catch (error) {
      if (options.signal && options.signal.aborted) throw new AIPlanError('cancelled');
      throw new AIPlanError('network', error && error.cause ? `${error.message}（${error.cause.code || error.cause.message}）` : String(error && error.message || error));
    }
  };

  if (settings.provider === 'claude') {
    const r = await send(anthropicRequest(settings, apiKey, clean, context));
    return parseAnthropic(r.text, r.status);
  }
  if (settings.provider === 'openai') {
    const r = await send(openAIRequest(settings, apiKey, clean, context, { strictSchema: true }));
    return parseOpenAI(r.text, r.status);
  }
  const first = await send(openAIRequest(settings, apiKey, clean, context, { strictSchema: false }));
  // 有的服务不认 response_format：去掉它再试一次。
  if (first.status === 400 || first.status === 422) {
    const retry = await send(openAIRequest(settings, apiKey, clean, context, { strictSchema: false, jsonMode: false }));
    return parseOpenAI(retry.text, retry.status);
  }
  return parseOpenAI(first.text, first.status);
}

/** AI 设置（存在 settings.json 的 ai 里）：每家各记各的模型和地址。 */
function loadAISettings(saved, provider = null) {
  const ai = saved || {};
  const p = provider || (PROVIDERS[ai.provider] ? ai.provider : 'claude');
  const models = ai.models || {};
  const urls = ai.baseURLs || {};
  return {
    provider: p,
    model: (models[p] && String(models[p]).trim()) || PROVIDERS[p].defaultModel,
    baseURL: (urls[p] && String(urls[p]).trim()) || PROVIDERS[p].defaultBaseURL,
    includeContext: ai.includeContext !== false,
  };
}

function saveAISettings(saved, settings) {
  const ai = { ...(saved || {}) };
  ai.provider = settings.provider;
  ai.includeContext = !!settings.includeContext;
  ai.models = { ...(ai.models || {}) };
  ai.baseURLs = { ...(ai.baseURLs || {}) };
  const p = PROVIDERS[settings.provider];
  const model = String(settings.model || '').trim();
  const url = String(settings.baseURL || '').trim();
  if (!model || model === p.defaultModel) delete ai.models[settings.provider]; else ai.models[settings.provider] = model;
  if (!url || url === p.defaultBaseURL) delete ai.baseURLs[settings.provider]; else ai.baseURLs[settings.provider] = url;
  return ai;
}

module.exports = {
  PROVIDERS, AIPlanError, planContext, INSTRUCTIONS, schema, userMessage, supportsEffort,
  anthropicRequest, openAIRequest, errorMessage, envelopeFromText, parseAnthropic, parseOpenAI, runPlanner,
  loadAISettings, saveAISettings,
};
