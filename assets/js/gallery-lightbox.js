/* 画廊灯箱：点缩略图全屏看原图，支持左右切换、Esc 关闭、点背景关闭。
 * 依赖 gallery.html 里的 #lightbox 结构和 [data-gallery-item] 链接。
 * 无 JS 时链接退回默认行为（新标签页打开原图）。
 */
(function () {
  'use strict';

  var overlay = document.getElementById('lightbox');
  if (!overlay) { return; }

  var links = Array.prototype.slice.call(document.querySelectorAll('[data-gallery-item]'));
  if (!links.length) { return; }

  var imgEl = overlay.querySelector('.lightbox-img');
  var captionEl = overlay.querySelector('.lightbox-caption');
  var counterEl = overlay.querySelector('.lightbox-counter');
  var btnClose = overlay.querySelector('.lightbox-close');
  var btnPrev = overlay.querySelector('.lightbox-prev');
  var btnNext = overlay.querySelector('.lightbox-next');

  var current = 0;
  var lastFocus = null;

  function itemAt(index) {
    var link = links[(index + links.length) % links.length];
    return {
      src: link.getAttribute('href'),
      caption: link.getAttribute('data-caption') || '',
      alt: link.querySelector('img') ? link.querySelector('img').alt : '',
    };
  }

  function render() {
    var item = itemAt(current);
    imgEl.src = item.src;
    imgEl.alt = item.alt || item.caption;
    captionEl.textContent = item.caption;
    captionEl.hidden = !item.caption;
    counterEl.textContent = (current + 1) + ' / ' + links.length;
    var many = links.length > 1;
    btnPrev.hidden = !many;
    btnNext.hidden = !many;
  }

  function open(index) {
    current = index;
    lastFocus = document.activeElement;
    render();
    overlay.hidden = false;
    overlay.setAttribute('aria-hidden', 'false');
    document.body.classList.add('lightbox-open');
    btnClose.focus();
  }

  function close() {
    overlay.hidden = true;
    overlay.setAttribute('aria-hidden', 'true');
    document.body.classList.remove('lightbox-open');
    imgEl.removeAttribute('src');
    if (lastFocus && typeof lastFocus.focus === 'function') { lastFocus.focus(); }
  }

  function step(delta) {
    current = (current + delta + links.length) % links.length;
    render();
  }

  links.forEach(function (link, index) {
    link.addEventListener('click', function (event) {
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.button !== 0) { return; }
      event.preventDefault();
      open(index);
    });
  });

  btnClose.addEventListener('click', close);
  btnPrev.addEventListener('click', function () { step(-1); });
  btnNext.addEventListener('click', function () { step(1); });

  overlay.addEventListener('click', function (event) {
    if (event.target === overlay || event.target.classList.contains('lightbox-stage')) { close(); }
  });

  document.addEventListener('keydown', function (event) {
    if (overlay.hidden) { return; }
    if (event.key === 'Escape') { close(); }
    else if (event.key === 'ArrowLeft') { step(-1); }
    else if (event.key === 'ArrowRight') { step(1); }
  });

  // 触屏左右滑动
  var touchStartX = null;
  overlay.addEventListener('touchstart', function (event) {
    if (event.touches.length === 1) { touchStartX = event.touches[0].clientX; }
  }, { passive: true });
  overlay.addEventListener('touchend', function (event) {
    if (touchStartX === null) { return; }
    var delta = event.changedTouches[0].clientX - touchStartX;
    if (Math.abs(delta) > 50) { step(delta > 0 ? -1 : 1); }
    touchStartX = null;
  }, { passive: true });
})();
