/*
 * 灵画师 iOS 版面板：跟安卓壳里那块原生面板等价，只是改用 DOM 画。
 * 依赖引擎注入的 window.LHS_SPEED：
 *   LHS_SPEED.set(n) / setMode('anim'|'full') / setHud(bool) / get() / status()
 * 存储：localStorage（lhs_speed_ios.v1）
 */
(function () {
  if (window.__LHS_PANEL_READY__) { return; }
  window.__LHS_PANEL_READY__ = true;
  if (window.LHS_HOST !== 'ios') { return; }

  var STORE_KEY = 'lhs_speed_ios.v1';
  var PRESETS = [1, 2, 3, 5, 10, 50, 100];

  var state = { speed: 1, safe: false, hud: false };

  try {
    var saved = JSON.parse(localStorage.getItem(STORE_KEY) || '{}');
    if (saved && typeof saved === 'object') {
      if (typeof saved.speed === 'number') { state.speed = saved.speed; }
      state.safe = !!saved.safe;
      state.hud = !!saved.hud;
    }
  } catch (e) { }

  function save() {
    try { localStorage.setItem(STORE_KEY, JSON.stringify(state)); } catch (e) { }
  }

  function applyAll() {
    if (!window.LHS_SPEED) { return; }
    try {
      window.LHS_SPEED.setHud(state.hud);
      window.LHS_SPEED.setMode(state.safe ? 'anim' : 'full');
      window.LHS_SPEED.set(state.speed);
    } catch (e) { }
  }

  function waitEngine(times) {
    if (window.LHS_SPEED) { applyAll(); return; }
    if (times <= 0) { return; }
    setTimeout(function () { waitEngine(times - 1); }, 500);
  }

  // ---------- 样式 ----------
  var css = document.createElement('style');
  css.textContent = [
    '#lhs-ball{position:fixed;z-index:2147483000;right:6px;top:96px;width:64px;height:64px;',
    'border-radius:50%;background:rgba(23,28,39,.72);border:1px solid rgba(228,201,142,.55);',
    'color:#e4c98e;font:13px/64px -apple-system,system-ui,sans-serif;text-align:center;',
    'box-shadow:0 4px 14px rgba(0,0,0,.4);user-select:none;-webkit-user-select:none;touch-action:none}',
    '#lhs-panel{position:fixed;z-index:2147483001;left:50%;top:50%;transform:translate(-50%,-50%);',
    'width:min(88vw,340px);max-height:80vh;overflow-y:auto;background:rgba(20,24,33,.97);',
    'border:1px solid rgba(228,201,142,.35);border-radius:16px;padding:16px;box-sizing:border-box;',
    'color:#e6e9ef;font:14px/1.45 -apple-system,system-ui,sans-serif;display:none;',
    'box-shadow:0 12px 40px rgba(0,0,0,.6)}',
    '.lhs-title{font-size:17px;font-weight:600;color:#f0dcae;margin:0 0 6px}',
    '.lhs-status{font-size:12px;color:#9aa3b2;margin:0 0 12px;word-break:break-all}',
    '.lhs-row{display:flex;flex-wrap:wrap;gap:8px;margin-bottom:12px}',
    '.lhs-btn{flex:1 0 26%;min-width:64px;padding:10px 0;border-radius:10px;background:#242b38;',
    'color:#dfe4ec;text-align:center;font-size:15px;user-select:none;-webkit-user-select:none}',
    '.lhs-btn.on{background:#e4c98e;color:#1b1f27;font-weight:600}',
    '.lhs-line{display:flex;align-items:center;justify-content:space-between;padding:10px 0;',
    'border-top:1px solid rgba(255,255,255,.07);font-size:14px}',
    '.lhs-pill{padding:6px 16px;border-radius:999px;background:#39414f;color:#cfd6e2;font-size:13px}',
    '.lhs-pill.on{background:#e4c98e;color:#1b1f27;font-weight:600}',
    '.lhs-note{font-size:11.5px;color:#8b94a4;margin-top:10px;line-height:1.5}',
    '.lhs-foot{display:flex;gap:8px;margin-top:14px}',
    '.lhs-foot .lhs-btn{flex:1}'
  ].join('');
  (document.head || document.documentElement).appendChild(css);

  // ---------- 悬浮球 ----------
  var ball = document.createElement('div');
  ball.id = 'lhs-ball';
  ball.textContent = '速1x';
  ball.style.display = 'none';
  (document.body || document.documentElement).appendChild(ball);

  // ---------- 面板 ----------
  var panel = document.createElement('div');
  panel.id = 'lhs-panel';
  panel.innerHTML = [
    '<div class="lhs-title">变速控制</div>',
    '<div class="lhs-status" id="lhs-status">准备中…</div>',
    '<div class="lhs-row" id="lhs-presets"></div>',
    '<div class="lhs-line"><span>安全模式：只加速动画（抽奖/过场）</span>',
    '<span class="lhs-pill" id="lhs-safe">关</span></div>',
    '<div class="lhs-line"><span>显示页内倍率 HUD</span>',
    '<span class="lhs-pill" id="lhs-hud">关</span></div>',
    '<div class="lhs-note">安全模式只把画面播放速度提上去，游戏逻辑时间、任务计时、结算与发包节奏都保持真实 1×。' +
    '倍数越高帧率压力越大，建议 2–5 倍。</div>',
    '<div class="lhs-foot">',
    '<div class="lhs-btn" id="lhs-reload">重载</div>',
    '<div class="lhs-btn" id="lhs-update">检查更新</div>',
    '<div class="lhs-btn" id="lhs-reset">恢复 1x</div>',
    '</div>',
    '<div class="lhs-foot"><div class="lhs-btn" id="lhs-close">关闭面板</div></div>'
  ].join('');
  (document.body || document.documentElement).appendChild(panel);

  var statusEl = panel.querySelector('#lhs-status');
  var safeEl = panel.querySelector('#lhs-safe');
  var hudEl = panel.querySelector('#lhs-hud');
  var presetBox = panel.querySelector('#lhs-presets');

  PRESETS.forEach(function (value) {
    var btn = document.createElement('div');
    btn.className = 'lhs-btn';
    btn.textContent = value + 'x';
    btn.setAttribute('data-speed', String(value));
    btn.addEventListener('click', function (event) {
      event.stopPropagation();
      setSpeed(value);
    }, false);
    presetBox.appendChild(btn);
  });

  function paint() {
    ball.textContent = '速' + (state.speed % 1 ? state.speed.toFixed(1) : state.speed) + 'x';
    Array.prototype.forEach.call(presetBox.children, function (node) {
      var value = Number(node.getAttribute('data-speed'));
      node.className = 'lhs-btn' + (Math.abs(value - state.speed) < 0.001 ? ' on' : '');
    });
    safeEl.textContent = state.safe ? '开' : '关';
    safeEl.className = 'lhs-pill' + (state.safe ? ' on' : '');
    hudEl.textContent = state.hud ? '开' : '关';
    hudEl.className = 'lhs-pill' + (state.hud ? ' on' : '');
  }

  function setSpeed(value) {
    state.speed = value;
    save();
    if (window.LHS_SPEED) { window.LHS_SPEED.set(value); }
    paint();
  }

  safeEl.addEventListener('click', function (event) {
    event.stopPropagation();
    state.safe = !state.safe;
    save();
    if (window.LHS_SPEED) { window.LHS_SPEED.setMode(state.safe ? 'anim' : 'full'); }
    paint();
  }, false);

  hudEl.addEventListener('click', function (event) {
    event.stopPropagation();
    state.hud = !state.hud;
    save();
    if (window.LHS_SPEED) { window.LHS_SPEED.setHud(state.hud); }
    paint();
  }, false);

  panel.querySelector('#lhs-reset').addEventListener('click', function (event) {
    event.stopPropagation();
    setSpeed(1);
  }, false);

  panel.querySelector('#lhs-close').addEventListener('click', function (event) {
    event.stopPropagation();
    togglePanel(false);
  }, false);

  panel.querySelector('#lhs-reload').addEventListener('click', function (event) {
    event.stopPropagation();
    location.reload();
  }, false);

  panel.querySelector('#lhs-update').addEventListener('click', function (event) {
    event.stopPropagation();
    if (typeof window.LHS_CMD_UPDATE === 'function') { window.LHS_CMD_UPDATE(); }
  }, false);

  panel.addEventListener('touchstart', function (event) { event.stopPropagation(); }, false);
  panel.addEventListener('touchend', function (event) { event.stopPropagation(); }, false);

  function togglePanel(open) {
    var visible = typeof open === 'boolean' ? open : panel.style.display !== 'block';
    panel.style.display = visible ? 'block' : 'none';
    if (visible) { refreshStatus(); }
  }

  // ---------- 悬浮球拖动 / 点击 ----------
  var dragging = false, moved = false, startX = 0, startY = 0, originX = 0, originY = 0;

  ball.addEventListener('touchstart', function (event) {
    var touch = event.touches[0];
    dragging = true;
    moved = false;
    startX = touch.clientX;
    startY = touch.clientY;
    var rect = ball.getBoundingClientRect();
    originX = rect.left;
    originY = rect.top;
    event.stopPropagation();
  }, { passive: true });

  ball.addEventListener('touchmove', function (event) {
    if (!dragging) { return; }
    var touch = event.touches[0];
    var dx = touch.clientX - startX;
    var dy = touch.clientY - startY;
    if (Math.abs(dx) > 6 || Math.abs(dy) > 6) { moved = true; }
    var left = Math.max(4, Math.min(window.innerWidth - 68, originX + dx));
    var top = Math.max(40, Math.min(window.innerHeight - 88, originY + dy));
    ball.style.left = left + 'px';
    ball.style.top = top + 'px';
    ball.style.right = 'auto';
    event.preventDefault();
  }, { passive: false });

  ball.addEventListener('touchend', function (event) {
    event.stopPropagation();
    if (dragging && !moved) { togglePanel(); }
    dragging = false;
  }, false);

  ball.addEventListener('click', function (event) {
    event.stopPropagation();
  }, false);

  // ---------- 状态轮询 ----------
  function refreshStatus() {
    if (!window.LHS_SPEED) {
      statusEl.textContent = '引擎尚未接管（等游戏加载完）';
      return;
    }
    var status = {};
    try { status = window.LHS_SPEED.status() || {}; } catch (e) { }
    var speed = typeof status.speed === 'number' ? status.speed : state.speed;
    var fps = Math.round(status.fps || 0);
    var mode = status.mode === 'anim' ? '安全(动画 ' + speed + '×)' : '全程 ' + speed + '×';
    var measured = status.mode === 'anim' ? '逻辑 1.00×' : '实测 ' + (status.measured || 1).toFixed(2) + '×';
    statusEl.textContent = mode + ' · ' + measured + ' · ' + fps + 'fps · ' + (status.wrapped ? '已接管' : '等待接管');
  }

  setInterval(function () {
    if (panel.style.display === 'block') { refreshStatus(); }
  }, 800);

  // ---------- 启动 ----------
  function boot() {
    ball.style.display = 'block';
    paint();
    waitEngine(60);      // 最多等 30 秒，游戏加载完引擎会自己接上
  }

  if (document.body) {
    boot();
  } else {
    document.addEventListener('DOMContentLoaded', boot, false);
  }
})();
