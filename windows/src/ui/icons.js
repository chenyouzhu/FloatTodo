'use strict';
// 界面上的小图标（16×16，跟着文字颜色）。
(function () {
  const s = (body) => `<svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round">${body}</svg>`;
  window.ICON = {
    circle: s('<circle cx="8" cy="8" r="6.2"/>'),
    checked: '<svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="7" fill="currentColor"/><path d="M4.9 8.3l2.1 2.1 4.1-4.6" fill="none" stroke="#fff" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    checkbox: s('<rect x="2.5" y="2.5" width="11" height="11" rx="2.5"/>'),
    checkboxOn: '<svg viewBox="0 0 16 16"><rect x="2" y="2" width="12" height="12" rx="3" fill="currentColor"/><path d="M4.9 8.2l2 2 4.2-4.4" fill="none" stroke="#fff" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    flag: s('<path d="M3.8 14V2.6M3.8 3h8.4l-1.9 3.1 1.9 3.1H3.8"/>'),
    flagFill: '<svg viewBox="0 0 16 16"><path d="M3.8 14V2.6" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/><path d="M3.8 2.4h8.9l-2 3.4 2 3.4H3.8z" fill="currentColor"/></svg>',
    tag: s('<path d="M2.5 3.2v4.1l6.3 6.3 4.8-4.8-6.3-6.3H3.2z"/><circle cx="5.4" cy="5.4" r="0.9" fill="currentColor" stroke="none"/>'),
    tagFill: '<svg viewBox="0 0 16 16"><path d="M2.5 3.2v4.1l6.3 6.3 4.8-4.8-6.3-6.3H3.2z" fill="currentColor"/><circle cx="5.4" cy="5.4" r="1" fill="var(--bg)"/></svg>',
    calendar: s('<rect x="2.5" y="3.4" width="11" height="10.1" rx="2"/><path d="M2.5 6.6h11M5.5 2v2.6M10.5 2v2.6"/>'),
    calendarClock: s('<path d="M13.5 7V5.4a2 2 0 0 0-2-2h-7a2 2 0 0 0-2 2v6.1a2 2 0 0 0 2 2H7M2.5 6.6h11M5.5 2v2.6M10.5 2v2.6"/><circle cx="11.6" cy="11.6" r="2.9"/><path d="M11.6 10.3v1.4l.9.6"/>'),
    clock: s('<circle cx="8" cy="8" r="6"/><path d="M8 4.8V8l2.1 1.4"/>'),
    hourglass: s('<path d="M4.2 2.3h7.6M4.2 13.7h7.6M5.1 2.3c0 3.1 5.8 3.4 5.8 5.7s-5.8 2.6-5.8 5.7M10.9 2.3c0 3.1-5.8 3.4-5.8 5.7s5.8 2.6 5.8 5.7"/>'),
    repeat: s('<path d="M2.8 7.4v-1a2.4 2.4 0 0 1 2.4-2.4h7.6M10.8 1.9 12.9 4l-2.1 2.1M13.2 8.6v1a2.4 2.4 0 0 1-2.4 2.4H3.2M5.2 14.1 3.1 12l2.1-2.1"/>'),
    x: s('<path d="M4.2 4.2l7.6 7.6M11.8 4.2l-7.6 7.6" stroke-width="1.4"/>'),
    chevronUp: s('<path d="M4 10l4-4 4 4" stroke-width="1.5"/>'),
    chevronDown: s('<path d="M4 6l4 4 4-4" stroke-width="1.5"/>'),
    chevronRight: s('<path d="M6 4l4 4-4 4" stroke-width="1.4"/>'),
    more: '<svg viewBox="0 0 16 16" fill="currentColor"><circle cx="3.3" cy="8" r="1.35"/><circle cx="8" cy="8" r="1.35"/><circle cx="12.7" cy="8" r="1.35"/></svg>',
    sparkles: s('<path d="M6.5 2.2l1.1 3.1 3.1 1.1-3.1 1.1-1.1 3.1-1.1-3.1-3.1-1.1 3.1-1.1z"/><path d="M12 9.6l.6 1.5 1.5.6-1.5.6-.6 1.5-.6-1.5-1.5-.6 1.5-.6z"/>'),
    sliders: s('<path d="M2.5 5h3.2M8.9 5h4.6M2.5 11h6.6M12.3 11h1.2"/><circle cx="7.3" cy="5" r="1.6"/><circle cx="10.7" cy="11" r="1.6"/>'),
    inbox: s('<path d="M2.5 9.2 4.3 4h7.4l1.8 5.2v3.3a1 1 0 0 1-1 1h-9a1 1 0 0 1-1-1z"/><path d="M2.6 9.2h3.1l.8 1.5h3l.8-1.5h3.1"/>'),
    plus: s('<path d="M8 3v10M3 8h10" stroke-width="1.5"/>'),
    // 子项
    checklist: s('<path d="M2.4 4.1l1.1 1.1 2-2.2M2.4 10.1l1.1 1.1 2-2.2M7.6 4.4h6M7.6 10.4h6" stroke-width="1.5"/>'),
    circleDashed: s('<circle cx="8" cy="8" r="6.2" stroke-dasharray="2.1 2.3"/>'),
    trash: s('<path d="M2.8 4.2h10.4M6.2 4.2V2.8h3.6v1.4M4 4.2l.7 9h6.6l.7-9M6.6 6.7v4.2M9.4 6.7v4.2"/>'),
    arrowUp: s('<path d="M8 13V3.5M4.2 7.2 8 3.4l3.8 3.8"/>'),
    arrowDown: s('<path d="M8 3v9.5M4.2 8.8 8 12.6l3.8-3.8"/>'),
    key: s('<circle cx="5.2" cy="10.8" r="2.7"/><path d="M7.2 8.8l5.6-5.6M10.6 5.4l1.7 1.7M12 4l1.4 1.4"/>'),
    gear: s('<circle cx="8" cy="8" r="2.2"/><path d="M8 1.8v1.6M8 12.6v1.6M14.2 8h-1.6M3.4 8H1.8M12.4 3.6l-1.1 1.1M4.7 11.3l-1.1 1.1M12.4 12.4l-1.1-1.1M4.7 4.7 3.6 3.6"/>'),
    warning: s('<path d="M8 2.4 14.2 13H1.8z"/><path d="M8 6.6v3M8 11.4v.1" stroke-width="1.5"/>'),
    // 「AI 对话」一栏
    bell: '<svg viewBox="0 0 16 16"><path d="M8 1.5c-2.5 0-4.2 1.9-4.2 4.4v2.6L2.6 10.6c-.3.5 0 1.1.6 1.1h9.6c.6 0 .9-.6.6-1.1l-1.2-2.1V5.9c0-2.5-1.7-4.4-4.2-4.4z" fill="currentColor"/><path d="M6.2 12.6a1.9 1.9 0 0 0 3.6 0z" fill="currentColor"/></svg>',
    aiFinished: '<svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="7" fill="currentColor"/><path d="M4.9 8.3l2.1 2.1 4.1-4.6" fill="none" stroke="#fff" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    aiInterrupted: '<svg viewBox="0 0 16 16"><path d="M8 1.5c.5 0 .9.3 1.2.7l5.6 9.8c.5.9-.1 2-1.2 2H2.4c-1 0-1.7-1.1-1.2-2l5.6-9.8c.3-.4.7-.7 1.2-.7z" fill="currentColor"/><path d="M8 5.5v3.7" stroke="#fff" stroke-width="1.6" stroke-linecap="round"/><circle cx="8" cy="11.5" r="0.95" fill="#fff"/></svg>',
    aiNeedsInput: '<svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="7" fill="currentColor"/><path d="M5.9 9.4V6.1a.75.75 0 0 1 1.5 0V8M7.4 7.6V4.6a.75.75 0 0 1 1.5 0v3M8.9 7.6V5a.75.75 0 0 1 1.5 0v3M10.4 8V6.4a.7.7 0 0 1 1.4 0v3.3c0 1.9-1.3 3.1-3 3.1-1.3 0-2-.5-2.7-1.5L4.6 9.1a.75.75 0 0 1 1.1-1z" fill="none" stroke="#fff" stroke-width="1.05" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    aiRunning: '<svg viewBox="0 0 16 16"><circle cx="8" cy="8" r="7" fill="currentColor"/><circle cx="4.9" cy="8" r="1.05" fill="#fff"/><circle cx="8" cy="8" r="1.05" fill="#fff"/><circle cx="11.1" cy="8" r="1.05" fill="#fff"/></svg>',
    aiIdle: s('<circle cx="8" cy="8" r="6.3"/><path d="M5.3 8.2l1.8 1.8 3.6-4"/>'),
  };
  window.icon = (name, cls = '') => `<span class="icon ${cls}">${window.ICON[name] || ''}</span>`;
})();
