'use strict';
// 待办的时间（和 Mac 版 DueDate.swift 一样）：某一天，可以再具体到几点几分，还可以写到几点结束。
// 记的是本地的「墙上时间」，在文件里写成 "2026-12-05"、"2026-12-05 15:00" 或 "2026-12-05 14:00-16:00"。
// 这个时间是「安排在这天做」(plan) 还是「截止日期」(deadline)，由待办上的 dueKind 决定。

const WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
const DAY_MS = 24 * 60 * 60 * 1000;

function pad(n, width = 2) { return String(n).padStart(width, '0'); }

/** 900 → "15:00" */
function clock(minuteOfDay) { return pad(Math.floor(minuteOfDay / 60)) + ':' + pad(minuteOfDay % 60); }

/** 本地时间的某一刻（年份小于 100 也不会被当成 19xx 年）。 */
function localDate(year, month, day, hour = 0, minute = 0) {
  const d = new Date(2000, 0, 1, hour, minute, 0, 0);
  d.setFullYear(year, month - 1, day);
  return d;
}

function isValidDay(year, month, day) {
  if (![year, month, day].every(Number.isInteger)) return false;
  if (year < 1 || year > 9999 || month < 1 || month > 12 || day < 1) return false;
  return day <= localDate(year, month + 1, 0).getDate();
}

/** "15:00" → 900；不是这种写法就是 null。 */
function minuteOfClock(text) {
  const parts = String(text).split(':');
  if (parts.length < 2 || parts.length > 3 || !parts.every((p) => /^\d+$/.test(p))) return null;
  const hour = Number(parts[0]);
  const minute = Number(parts[1]);
  if (hour > 23 || minute > 59) return null;
  return hour * 60 + minute;
}

class DueDate {
  constructor(year, month, day, minute = null, end = null) {
    this.year = year;
    this.month = month;
    this.day = day;
    this.minute = minute == null ? null : minute;
    this.end = this.minute == null ? null : DueDate.validEnd(end, this.minute);
  }

  /** 结束时间要比开始晚；不然就当没写。 */
  static validEnd(end, start) {
    if (end == null || start == null) return null;
    if (!Number.isInteger(end) || end < 0 || end >= 24 * 60 || end <= start) return null;
    return end;
  }

  /** 取这个时刻所在的那一天；withTime 为真时连几点几分一起记下。 */
  static of(date, withTime = false) {
    return new DueDate(date.getFullYear(), date.getMonth() + 1, date.getDate(),
      withTime ? date.getHours() * 60 + date.getMinutes() : null);
  }

  /** 读 "2026-12-05"、"2026-12-05 15:00" 或 "2026-12-05 14:00-16:00"（中间写成 T 也认）。读不懂是 null。 */
  static parse(string) {
    if (typeof string !== 'string') return null;
    const pieces = string.trim().split(/[ T]/).filter((p) => p !== '');
    if (pieces.length === 0 || pieces.length > 2) return null;
    const ymd = pieces[0].split('-');
    if (ymd.length !== 3 || !ymd.every((p) => /^\d+$/.test(p))) return null;
    const [year, month, day] = ymd.map(Number);
    if (!isValidDay(year, month, day)) return null;
    let minute = null;
    let end = null;
    if (pieces.length === 2) {
      const range = pieces[1].split('-');
      if (range.length > 2) return null;
      minute = minuteOfClock(range[0]);
      if (minute == null) return null;
      if (range.length === 2) {
        end = minuteOfClock(range[1]);
        if (end == null) return null;
      }
    }
    return new DueDate(year, month, day, minute, end);
  }

  get hasTime() { return this.minute != null; }

  get string() {
    let text = `${pad(this.year, 4)}-${pad(this.month)}-${pad(this.day)}`;
    if (this.minute != null) {
      text += ' ' + clock(this.minute);
      if (this.end != null) text += '-' + clock(this.end);
    }
    return text;
  }

  /** 只有日期部分："2026-12-05" */
  get dateString() { return `${pad(this.year, 4)}-${pad(this.month)}-${pad(this.day)}`; }

  /** "14:00–16:00"、"15:00"；没写几点是 null。 */
  get timeText() {
    if (this.minute == null) return null;
    return this.end == null ? clock(this.minute) : clock(this.minute) + '–' + clock(this.end);
  }

  toJSON() { return this.string; }

  equals(other) {
    return !!other && this.year === other.year && this.month === other.month && this.day === other.day
      && this.minute === other.minute && this.end === other.end;
  }

  sameDay(other) {
    return !!other && this.year === other.year && this.month === other.month && this.day === other.day;
  }

  withTime(minute, end = null) { return new DueDate(this.year, this.month, this.day, minute, end); }
  withoutEnd() { return new DueDate(this.year, this.month, this.day, this.minute, null); }

  // 换算成时刻

  startOfDay() { return localDate(this.year, this.month, this.day); }

  /** 写明的那个时刻；没写几点的按当天零点算。 */
  moment() {
    if (this.minute == null) return this.startOfDay();
    return localDate(this.year, this.month, this.day, Math.floor(this.minute / 60), this.minute % 60);
  }

  /** 过了这个时刻就算过期：写了几点的就是那个时刻，没写的是当天结束（第二天零点）。 */
  deadline() {
    if (this.hasTime) return this.moment();
    return localDate(this.year, this.month, this.day + 1);
  }

  isOverdue(now) { return now.getTime() >= this.deadline().getTime(); }

  /** 离今天几天：0 是今天，1 是明天，-1 是昨天。 */
  dayOffset(now) {
    const a = Date.UTC(this.year, this.month - 1, this.day);
    const b = Date.UTC(now.getFullYear(), now.getMonth(), now.getDate());
    return Math.round((a - b) / DAY_MS);
  }

  /** 当作截止日期看：'overdue' | 'today' | 'upcoming'。 */
  state(now) {
    if (this.isOverdue(now)) return 'overdue';
    return this.dayOffset(now) === 0 ? 'today' : 'upcoming';
  }

  /** 当作「安排在这天做」看：'upcoming' | 'today' | 'now' | 'overdue'。
   *  只写了几点没写到几点的，到点以后当天都算「正在做」；过了那天才算过去了。 */
  planState(now) {
    const offset = this.dayOffset(now);
    if (offset > 0) return 'upcoming';
    if (offset < 0) return 'overdue';
    if (this.minute == null) return 'today';
    const current = now.getHours() * 60 + now.getMinutes();
    if (current < this.minute) return 'today';
    if (this.end != null && current >= this.end) return 'overdue';
    return 'now';
  }

  endMoment() {
    if (this.end == null) return null;
    return localDate(this.year, this.month, this.day, Math.floor(this.end / 60), this.end % 60);
  }

  /** 往后（或往前）挪几天，几点几分不变。 */
  addingDays(days) {
    const d = localDate(this.year, this.month, this.day + days);
    return new DueDate(d.getFullYear(), d.getMonth() + 1, d.getDate(), this.minute, this.end);
  }

  /** 换到另一个日期所在的那一天，几点几分不变。 */
  movedToDayOf(date) {
    return new DueDate(date.getFullYear(), date.getMonth() + 1, date.getDate(), this.minute, this.end);
  }

  weekdayName() { return WEEKDAYS[this.startOfDay().getDay()]; }

  /** 只说哪一天："今天" "明天" "周五" "12月15日"。 */
  dayLabel(now) {
    const offset = this.dayOffset(now);
    switch (offset) {
      case 0: return '今天';
      case 1: return '明天';
      case 2: return '后天';
      case -1: return '昨天';
      case -2: return '前天';
      default:
        if (offset >= 3 && offset <= 6) return this.weekdayName();
        return this.year === now.getFullYear() ? `${this.month}月${this.day}日` : `${this.year}年${this.month}月${this.day}日`;
    }
  }

  /** "今天" "明天 15:00" "周五 14:00–16:00" */
  label(now) {
    const time = this.timeText;
    return this.dayLabel(now) + (time ? ' ' + time : '');
  }
}

// ---------------------------------------------------------------------------
// 把「明天」「周五」「12-5」「15:00」「明天下午3点」「14:00-16:00」这样的写法读成时间。

/** 全角的数字和符号换成半角，去掉空格。 */
function normalize(raw) {
  let text = '';
  for (const ch of String(raw)) {
    const code = ch.codePointAt(0);
    if (code >= 0xFF01 && code <= 0xFF5E) text += String.fromCodePoint(code - 0xFEE0);
    else if (code === 0x3000 || code === 0x20) continue;
    else text += ch;
  }
  return text;
}

const PERIOD_WORDS = [
  ['凌晨', 'morning'], ['早上', 'morning'], ['早晨', 'morning'], ['上午', 'morning'],
  ['中午', 'noon'], ['下午', 'evening'], ['傍晚', 'evening'], ['晚上', 'evening'],
];

/** 读「15:00」「3点」「3点半」「下午3点20」「3pm」，返回一天里的第几分钟；读不懂是 null。 */
function parseTime(raw) {
  let text = normalize(raw).toLowerCase();
  let period = null;
  for (const [word, value] of PERIOD_WORDS) {
    if (text.startsWith(word)) {
      period = value;
      text = text.slice(word.length);
      break;
    }
  }
  if (period == null) {
    for (const [suffix, value] of [['am', 'morning'], ['pm', 'evening']]) {
      if (text.endsWith(suffix)) {
        period = value;
        text = text.slice(0, -suffix.length);
        if (!text.includes(':') && !text.includes('点')) text += '点';
        break;
      }
    }
  }
  let hour;
  let minute = 0;
  let m = /^(\d{1,2}):(\d{2})$/.exec(text);
  if (m) {
    hour = Number(m[1]);
    minute = Number(m[2]);
  } else if ((m = /^(\d{1,2})点(半|\d{1,2})?分?$/.exec(text))) {
    hour = Number(m[1]);
    if (m[2] === '半') minute = 30;
    else if (m[2]) minute = Number(m[2]);
  } else {
    return null;
  }
  if (period === 'evening' && hour < 12) hour += 12;
  else if (period === 'noon' && hour < 11) hour += 12;
  else if (period === 'morning' && hour === 12) hour = 0;
  if (hour > 23 || minute > 59) return null;
  return hour * 60 + minute;
}

const RANGE_MARKS = ['-', '~', '～', '—', '–', '到', '至'];

/** 读一个时间，或者「14:00-16:00」「下午2点到4点」「9-11点」这样的一段时间：{start, end}；读不懂是 null。 */
function parseTimeRange(raw) {
  const text = normalize(raw);
  const single = parseTime(text);
  if (single != null) return { start: single, end: null };
  for (const mark of RANGE_MARKS) {
    const pieces = text.split(mark);
    if (pieces.length !== 2 || !pieces[0] || !pieces[1]) continue;
    let end = parseTime(pieces[1]);
    if (end == null) continue;
    // 「9-11点」「下午2-4点」：前半没写「点」的，借后半的。
    let start = parseTime(pieces[0]);
    if (start == null) start = parseTime(pieces[0] + '点');
    if (start == null) continue;
    // 「下午2点到4点」：后半没写上午下午、读出来比开始早的，按下午算。
    if (end <= start && end < 12 * 60) end += 12 * 60;
    return { start, end: DueDate.validEnd(end, start) };
  }
  return null;
}

const DAY_WORDS = [['大后天', 3], ['后天', 2], ['明天', 1], ['明日', 1], ['今天', 0], ['今日', 0]];
/** 「下周」这类前缀：第二项是往后数几周；null 表示「最近的那个周几」（今天也算）。 */
const WEEK_WORDS = [
  ['下周', 1], ['下星期', 1], ['下礼拜', 1],
  ['本周', 0], ['这周', 0], ['本星期', 0], ['这星期', 0], ['这礼拜', 0],
  ['周', null], ['星期', null], ['礼拜', null],
];
const WEEKDAY_INDEX = { '一': 1, '二': 2, '三': 3, '四': 4, '五': 5, '六': 6, '日': 7, '天': 7,
  '1': 1, '2': 2, '3': 3, '4': 4, '5': 5, '6': 6, '7': 7 };

/** 开头能读成日期的所有读法，连同剩下的文字：[{date, rest}]。 */
function leadingDates(text, now) {
  const today = DueDate.of(now);
  for (const [word, offset] of DAY_WORDS) {
    if (text.startsWith(word)) return [{ date: today.addingDays(offset), rest: text.slice(word.length) }];
  }
  for (const [word, weeks] of WEEK_WORDS) {
    if (!text.startsWith(word)) continue;
    const after = text.slice(word.length);
    const target = WEEKDAY_INDEX[after[0]];
    if (!target) continue;
    const todayIndex = (now.getDay() + 6) % 7 + 1; // 周一是 1，周日是 7
    const offset = weeks != null ? (target - todayIndex) + 7 * weeks : (target - todayIndex + 7) % 7;
    return [{ date: today.addingDays(offset), rest: after.slice(1) }];
  }
  const results = [];
  for (const dayDigits of ['\\d{2}', '\\d']) {
    const m = new RegExp(`^(\\d{4})[-/.年](\\d{1,2})[-/.月](${dayDigits})[日号]?`).exec(text);
    if (m) {
      const [year, month, day] = [Number(m[1]), Number(m[2]), Number(m[3])];
      if (isValidDay(year, month, day)) results.push({ date: new DueDate(year, month, day), rest: text.slice(m[0].length) });
    }
  }
  for (const dayDigits of ['\\d{2}', '\\d']) {
    const m = new RegExp(`^(\\d{1,2})[-/.月](${dayDigits})[日号]?`).exec(text);
    if (m) {
      const month = Number(m[1]);
      const day = Number(m[2]);
      // 没写年份：今年的这一天已经过了，就是明年的。
      let year = today.year;
      if (month < today.month || (month === today.month && day < today.day)) year += 1;
      if (isValidDay(year, month, day)) results.push({ date: new DueDate(year, month, day), rest: text.slice(m[0].length) });
    }
  }
  const m = /^(\d{1,2})[日号]/.exec(text);
  if (m) {
    const day = Number(m[1]);
    // 只写了几号：这个月的这一天已经过了，就是下个月的。
    let year = today.year;
    let month = today.month;
    if (day < today.day) {
      month += 1;
      if (month > 12) { month = 1; year += 1; }
    }
    if (isValidDay(year, month, day)) results.push({ date: new DueDate(year, month, day), rest: text.slice(m[0].length) });
  }
  return results;
}

/** 读出来的几部分：{date: DueDate|null, minute, endMinute}。哪一天和几点至少有一样；读不懂是 null。 */
function parseParts(raw, now) {
  const words = String(raw).split(/\s+/).filter((w) => w !== '').map(normalize);
  if (words.length === 1) {
    const text = words[0];
    // 整个是一段时间（「9-11点」）的，不要读成「9月1日 1点」。
    const whole = parseTimeRange(text);
    if (whole && whole.end != null) return { date: null, minute: whole.start, endMinute: whole.end };
    for (const { date, rest } of leadingDates(text, now)) {
      if (rest === '') return { date, minute: null, endMinute: null };
      const range = parseTimeRange(rest);
      if (range) return { date, minute: range.start, endMinute: range.end };
    }
    if (whole) return { date: null, minute: whole.start, endMinute: whole.end };
    return null;
  }
  if (words.length === 2) {
    // 「12-5 15:00」：前一个词是日期，后一个词是时间（或者时间段）。
    const hit = leadingDates(words[0], now).find((d) => d.rest === '');
    const range = parseTimeRange(words[1]);
    if (!hit || !range) return null;
    return { date: hit.date, minute: range.start, endMinute: range.end };
  }
  return null;
}

/** 只写了几点、没写哪一天的：今天这段时间还没过去就是今天，已经过了就是明天。 */
function compose(parts, now) {
  if (!parts) return null;
  if (parts.date) {
    const d = parts.date;
    return new DueDate(d.year, d.month, d.day, parts.minute, parts.minute == null ? null : parts.endMinute);
  }
  if (parts.minute == null) return null;
  const today = DueDate.of(now);
  let date = new DueDate(today.year, today.month, today.day, parts.minute, parts.endMinute);
  const last = date.endMoment() || date.moment();
  if (last.getTime() <= now.getTime()) date = date.addingDays(1);
  return date;
}

function parseDue(raw, now) { return compose(parseParts(raw, now), now); }

/** 菜单里那几个现成的选项：今天、明天、后天、下周一、一周后。current 定了几点的话，换日期时几点不变。 */
function presets(now, current = null) {
  const base = DueDate.of(now);
  const today = new DueDate(base.year, base.month, base.day, current ? current.minute : null, current ? current.end : null);
  const day = (n) => today.addingDays(n);
  const list = [
    { title: '今天', due: today },
    { title: `明天 · ${day(1).weekdayName()}`, due: day(1) },
    { title: `后天 · ${day(2).weekdayName()}`, due: day(2) },
  ];
  const todayIndex = (now.getDay() + 6) % 7 + 1;
  const toMonday = 8 - todayIndex;
  if (toMonday > 2) {
    const monday = day(toMonday);
    list.push({ title: `下周一 · ${monday.month}月${monday.day}日`, due: monday });
  }
  if (toMonday !== 7) {
    const week = day(7);
    list.push({ title: `一周后 · ${week.month}月${week.day}日`, due: week });
  }
  return list;
}

/** "2026-12-03"（本地日期） */
function dayString(date) { return DueDate.of(date).dateString; }

module.exports = {
  DueDate, WEEKDAYS, clock, pad, localDate, isValidDay, minuteOfClock, normalize,
  parseTime, parseTimeRange, parseParts, compose, parseDue, presets, dayString,
};
