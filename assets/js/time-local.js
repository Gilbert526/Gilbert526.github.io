/* 时区显示：
 * 1. 所有带 data-local-time 的 <time> 元素，把 datetime 里的绝对时刻渲染成「访客本地时区」；
 * 2. 所有带 data-created-at 的元素，渲染成「写作时的时区」的墙上时间，格式 UTC+9, 2026.11.25 18:30。
 * 无 JS 时：<time> 保留服务端按 site.timezone 渲染的文本，创建时间整行隐藏。
 */
(function () {
  'use strict';

  function pad(n) {
    return String(n).padStart(2, '0');
  }

  // minutes: 与 UTC 的偏移分钟数（东八区 = 480）
  function offsetLabel(minutes) {
    var sign = minutes < 0 ? '-' : '+';
    var abs = Math.abs(minutes);
    var h = Math.floor(abs / 60);
    var m = abs % 60;
    return 'UTC' + sign + h + (m ? ':' + pad(m) : '');
  }

  // 按 UTC 取值，用于「已经偏移过的时刻」
  function formatUTC(d) {
    return d.getUTCFullYear() + '.' + pad(d.getUTCMonth() + 1) + '.' + pad(d.getUTCDate()) +
      ' ' + pad(d.getUTCHours()) + ':' + pad(d.getUTCMinutes());
  }

  function parseOffset(str) {
    var m = /^([+-])(\d{2}):?(\d{2})$/.exec((str || '').trim());
    if (!m) { return null; }
    var mins = parseInt(m[2], 10) * 60 + parseInt(m[3], 10);
    return m[1] === '-' ? -mins : mins;
  }

  function initLocalTimes() {
    document.querySelectorAll('time[data-local-time]').forEach(function (el) {
      var d = new Date(el.getAttribute('datetime'));
      if (isNaN(d.getTime())) { return; }
      var target = el.querySelector('.js-local-time');
      if (!target) { return; }
      var localOffset = -d.getTimezoneOffset();
      target.textContent = formatUTC(new Date(d.getTime() + localOffset * 60000)) +
        ' (' + offsetLabel(localOffset) + ')';
      el.setAttribute('title', '你的本地时间 · ' + el.getAttribute('datetime'));
    });
  }

  function initCreatedAt() {
    document.querySelectorAll('[data-created-at]').forEach(function (el) {
      var d = new Date(el.getAttribute('data-created-at'));
      var offset = parseOffset(el.getAttribute('data-created-tz'));
      if (isNaN(d.getTime()) || offset === null) { return; }
      var text = el.querySelector('.js-created-text');
      if (!text) { return; }
      var wallClock = new Date(d.getTime() + offset * 60000);
      text.textContent = offsetLabel(offset) + ', ' + formatUTC(wallClock);
      el.hidden = false;
    });
  }

  function init() {
    initLocalTimes();
    initCreatedAt();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
