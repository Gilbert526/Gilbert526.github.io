/* 把画廊排成「等高行、按比例分配宽度」的密排（类似 Google Photos）。
 * 行高在 220px 左右浮动，每行宽度铺满容器；最后一行不拉伸，保持目标行高。
 * 依赖 .gallery-item > .gallery-link > img[width][height]；缺尺寸时退回 naturalWidth。
 * 没有 JS 时 index 的 CSS 网格仍然可用。
 */
(function () {
  'use strict';

  var grid = document.querySelector('[data-justified-gallery]');
  if (!grid) { return; }

  var GAP = 8;
  var TARGET_ROW_HEIGHT = 220;
  var items = Array.prototype.slice.call(grid.querySelectorAll('.gallery-item'));
  if (!items.length) { return; }

  function ratioOf(item) {
    var img = item.querySelector('img');
    if (!img) { return 1; }
    var w = parseFloat(img.getAttribute('width'));
    var h = parseFloat(img.getAttribute('height'));
    if (w > 0 && h > 0) { return w / h; }
    if (img.naturalWidth > 0 && img.naturalHeight > 0) { return img.naturalWidth / img.naturalHeight; }
    return 1;
  }

  var ratios = items.map(ratioOf);

  function flush(row, isLast, width) {
    if (!row.length) { return; }
    var sum = 0;
    for (var i = 0; i < row.length; i++) { sum += ratios[row[i]]; }
    var available = width - GAP * (row.length - 1);
    var height = available / sum;
    if (isLast) { height = Math.min(TARGET_ROW_HEIGHT, height); }
    height = Math.max(60, Math.floor(height));
    row.forEach(function (index) {
      items[index].style.width = Math.max(1, Math.floor(ratios[index] * height)) + 'px';
      items[index].style.height = height + 'px';
    });
  }

  function layout() {
    var width = grid.clientWidth;
    if (!width) { return; }
    grid.classList.add('is-justified');

    var row = [];
    var sum = 0;

    for (var i = 0; i < items.length; i++) {
      row.push(i);
      sum += ratios[i];
      if (sum * TARGET_ROW_HEIGHT + GAP * (row.length - 1) >= width) {
        flush(row, false, width);
        row = [];
        sum = 0;
      }
    }
    flush(row, true, width);
  }

  var frame = null;
  function schedule() {
    if (frame) { return; }
    frame = window.requestAnimationFrame(function () {
      frame = null;
      layout();
    });
  }

  window.addEventListener('resize', schedule);

  if ('ResizeObserver' in window) {
    new ResizeObserver(schedule).observe(grid);
  } else {
    window.addEventListener('load', schedule);
  }

  // 没有 width/height 的图片（手动登记的条目）加载完成后再排一次
  items.forEach(function (item) {
    var img = item.querySelector('img');
    if (!img || img.getAttribute('width')) { return; }
    if (img.complete) { return; }
    img.addEventListener('load', function () {
      ratios = items.map(ratioOf);
      schedule();
    }, { once: true });
  });

  layout();
})();
