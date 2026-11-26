/* 站外链接自动在新标签打开，站内链接保持原样（不开新标签）。
 * 只处理以 http/https 开头的绝对地址；相对路径、锚点、mailto: 一律不动。
 * 已经显式写了 target 的链接尊重作者意图，不覆盖。
 */
(function () {
  'use strict';

  var internalHosts = [window.location.hostname];

  var canonical = document.querySelector('link[rel="canonical"]');
  if (canonical) {
    try {
      internalHosts.push(new URL(canonical.href, window.location.href).hostname);
    } catch (e) { /* ignore */ }
  }

  function isExternal(link) {
    if (!link.hostname) { return false; }
    return internalHosts.indexOf(link.hostname) === -1;
  }

  function enhance() {
    document.querySelectorAll('a[href^="http"]').forEach(function (link) {
      if (!isExternal(link)) { return; }
      if (link.hasAttribute('target')) { return; }

      link.setAttribute('target', '_blank');

      var rel = (link.getAttribute('rel') || '').split(/\s+/).filter(Boolean);
      ['noopener', 'noreferrer'].forEach(function (token) {
        if (rel.indexOf(token) === -1) { rel.push(token); }
      });
      link.setAttribute('rel', rel.join(' '));
    });
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', enhance);
  } else {
    enhance();
  }
})();
