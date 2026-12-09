/*
 * 灵画师 · 帧内时间变速引擎 (engine.js)
 * ------------------------------------------------------------------
 * 设计原则（稳妥优先）：
 *   1. 只接管「帧内时间」——即 Egret 每帧回调里读到的时钟（Date.now / performance.now）。
 *   2. 帧外（网络回调、WebSocket 消息、上报、埋点、广告计时、本地登录令牌）一律返回真实时间。
 *      游戏里 `serverTimeMilli` 校时、`reportPlantSpeedUpServerLog` 上报都在帧外，
 *      因此不会因为变速而产生假的客户端时间差。
 *   3. 不改服务器、不改协议、不改请求内容，只影响本机的画面推进速度。
 *
 * 注入位置：由壳在 release/index.html 的 <head> 最前面插入 <script src="/speed/engine.js">。
 * 对外接口：window.LHS_SPEED.{set,get,setTimers,setSubSteps,setHud,status}
 */
(function () {
  'use strict';
  if (window.__LHS_SPEED_ENGINE__) { return; }
  window.__LHS_SPEED_ENGINE__ = true;

  var W = window;

  /* ---------- 1. 备份真实时间源 ---------- */
  var perf = W.performance;
  var realPerfNow = (perf && perf.now)
    ? perf.now.bind(perf)
    : function () { return Date.now(); };
  var RealDate = W.Date;
  var realDateNow = RealDate.now.bind(RealDate);
  var nativeSetInterval = W.setInterval;
  var nativeClearInterval = W.clearInterval;
  var nativeSetTimeout = W.setTimeout;
  var nativeClearTimeout = W.clearTimeout;

  /* ---------- 2. 配置与状态 ---------- */
  var CFG = {
    speed: 1,          // 目标倍率
    subSteps: 0,       // 每帧子步数，0 = 自动
    maxSubSteps: 8,    // 自动模式下的子步上限
    boostTimers: false,// 是否同时压缩 setTimeout/setInterval（默认关，稳妥）
    hud: false,        // 页内小 HUD
    mode: 'full'       // full = 全程加速（收益快，有风险）；local = 只加速本地画面（安全）
  };

  var QUIET_MS = 1500;  // local 模式：最后一次发包后这么多毫秒内强制 1x

  var S = {
    inTick: 0,          // >0 表示当前在帧回调内
    virtual: 0,         // 帧内虚拟经过时间（ms）
    realStart: realPerfNow(),
    dateStart: realDateNow(),
    lastReal: realPerfNow(),
    frames: 0,
    measured: 1,        // 实测倍率
    fps: 0,
    wrapped: false,
    dynK: 0,            // 自适应子步（0 = 未初始化）
    lastError: '',
    lastSend: -1e9,     // 最近一次向服务器发包的真实时刻
    eff: 1              // 本帧实际生效倍率（local 模式下会被门控压回 1）
  };

  function vPerfNow() { return S.realStart + S.virtual; }
  function vDateNow() { return S.dateStart + S.virtual; }

  /* ---------- 3. 接管时间源（仅帧内生效） ---------- */
  function installClockHooks() {
    try {
      var proto = Object.getPrototypeOf(perf);
      Object.defineProperty(proto, 'now', {
        configurable: true,
        writable: true,
        value: function now() {
          return S.inTick > 0 ? vPerfNow() : realPerfNow();
        }
      });
    } catch (e1) {
      try {
        perf.now = function now() {
          return S.inTick > 0 ? vPerfNow() : realPerfNow();
        };
      } catch (e2) { S.lastError = 'performance.now 接管失败'; }
    }

    try {
      RealDate.now = function now() {
        return S.inTick > 0 ? vDateNow() : realDateNow();
      };
    } catch (e) { S.lastError = 'Date.now 接管失败'; }
  }

  /* ---------- 4. 定时器压缩（可选，默认关闭） ---------- */
  function installTimerHooks() {
    W.setTimeout = function (fn, delay) {
      if (typeof fn === 'function' && CFG.boostTimers && CFG.speed > 1.0001) {
        var d = Number(delay) || 0;
        if (d >= 32) {
          var args = Array.prototype.slice.call(arguments, 2);
          return nativeSetTimeout.apply(W, [fn, Math.max(0, Math.round(d / CFG.speed))].concat(args));
        }
      }
      return nativeSetTimeout.apply(W, arguments);
    };
    W.setInterval = function (fn, delay) {
      if (typeof fn === 'function' && CFG.boostTimers && CFG.speed > 1.0001) {
        var d = Number(delay) || 0;
        if (d >= 32) {
          var args = Array.prototype.slice.call(arguments, 2);
          return nativeSetInterval.apply(W, [fn, Math.max(0, Math.round(d / CFG.speed))].concat(args));
        }
      }
      return nativeSetInterval.apply(W, arguments);
    };
    W.clearTimeout = nativeClearTimeout;
    W.clearInterval = nativeClearInterval;
  }

  /* ---------- 5. 记录发包时刻（local 模式的门控依据） ---------- */
  function installNetHooks() {
    try {
      var XP = W.XMLHttpRequest && W.XMLHttpRequest.prototype;
      if (XP && typeof XP.send === 'function' && !XP.__lhsWrapped) {
        var oSend = XP.send;
        XP.send = function () { S.lastSend = realPerfNow(); return oSend.apply(this, arguments); };
        XP.__lhsWrapped = true;
      }
    } catch (e) { }
    try {
      var WP = W.WebSocket && W.WebSocket.prototype;
      if (WP && typeof WP.send === 'function' && !WP.__lhsWrapped) {
        var wSend = WP.send;
        WP.send = function () { S.lastSend = realPerfNow(); return wSend.apply(this, arguments); };
        WP.__lhsWrapped = true;
      }
    } catch (e) { }
    try {
      if (typeof W.fetch === 'function' && !W.fetch.__lhsWrapped) {
        var oFetch = W.fetch;
        var nf = function () { S.lastSend = realPerfNow(); return oFetch.apply(W, arguments); };
        nf.__lhsWrapped = true;
        W.fetch = nf;
      }
    } catch (e) { }
  }

  /* 本帧该用多大倍率：
     full  —— 直接用目标倍率（逻辑时间也跟着快）
     anim  —— 只加速「动画画面」：帧内逻辑时间固定 1×，动画系统（spine / Tween）单独按倍数播
              抽奖、过场、弹窗、结算演出都会明显变快，但逻辑、结算、发包节奏一律不变。 */
  function effectiveSpeed(now) {
    if (CFG.mode === 'anim') { return 1; }
    return CFG.speed;
  }

  /* ---------- 5.1 只动画面：spine + egret.Tween ---------- */
  var ANIM = { spineHooked: false, tweenHooked: false, timerHooked: false };

  function animK() { return CFG.mode === 'anim' ? CFG.speed : 1; }

  function applyAnimSpeed() {
    var k = animK();
    try {
      if (W.egret && W.egret.tween && typeof W.egret.tween.setTimeScale === 'function') {
        W.egret.tween.setTimeScale(k);
      }
    } catch (e) { }
    try {
      if (W.egret && W.egret.Tween && typeof W.egret.Tween.setTimeScale === 'function') {
        W.egret.Tween.setTimeScale(k);
      }
    } catch (e) { }
  }

  /* spine 的 AnimationState.update(delta) 只推进骨骼动画时间，纯表现层；
     改这一处即可让全部 spine 动画（角色动作、抽奖演出、法术特效）同步加速。 */
  function hookSpine() {
    if (ANIM.spineHooked) { return true; }
    var sp = W.spine;
    if (!sp || !sp.AnimationState || !sp.AnimationState.prototype) { return false; }
    var proto = sp.AnimationState.prototype;
    if (typeof proto.update !== 'function') { return false; }
    if (proto.__lhsAnim) { ANIM.spineHooked = true; return true; }
    var orig = proto.update;
    proto.update = function (delta) {
      return orig.call(this, delta * animK());
    };
    proto.__lhsAnim = true;
    ANIM.spineHooked = true;
    return true;
  }

  /* Tween 是 UI 演出/等待的骨架：抽奖流程里的 wait(300)、to(x,200) 全走它。
     只改 $tick 收到的 delta，不动逻辑时间 —— 整段演出（含"等"）一起快。 */
  function hookTween() {
    if (ANIM.tweenHooked) { return true; }
    var T = W.egret && W.egret.Tween;
    var proto = T && T.prototype;
    if (!proto || typeof proto.$tick !== 'function') { return false; }
    if (proto.__lhsTween) { ANIM.tweenHooked = true; return true; }
    var orig = proto.$tick;
    proto.$tick = function (delta) {
      return orig.call(this, delta * animK());
    };
    proto.__lhsTween = true;
    ANIM.tweenHooked = true;
    return true;
  }

  /* 游戏里大量"等 X 秒再播下一步"用的是 egret.setTimeout；
     只压这一个（页面原生 setTimeout 不动），演出排队才会跟着快。 */
  function hookEgretTimers() {
    if (ANIM.timerHooked) { return true; }
    var eg = W.egret;
    if (!eg || typeof eg.setTimeout !== 'function') { return false; }
    if (eg.__lhsTimers) { ANIM.timerHooked = true; return true; }
    var st = eg.setTimeout;
    eg.setTimeout = function (fn, thisObj, delay) {
      var d = Number(delay) || 0;
      if (CFG.mode === 'anim' && CFG.speed > 1.0001 && d > 0) {
        d = Math.max(0, Math.round(d / CFG.speed));
      }
      var args = Array.prototype.slice.call(arguments, 3);
      return st.apply(eg, [fn, thisObj, d].concat(args));
    };
    eg.__lhsTimers = true;
    ANIM.timerHooked = true;
    return true;
  }

  /* ---------- 6. 接管 Egret 帧循环 ---------- */
  function noopRender() { /* 中间子步不重复渲染 */ }

  function hookEgret() {
    if (S.wrapped) { return true; }
    var eg = W.egret;
    if (!eg || !eg.ticker || typeof eg.ticker.update !== 'function') { return false; }

    var ticker = eg.ticker;
    var origUpdate = ticker.update;
    var origRender = ticker.render;

    ticker.update = function (force) {
      var now0 = realPerfNow();
      var eff = effectiveSpeed(now0);
      if (eff !== S.eff) {
        // 倍率跳变（门控进出）时重置统计基线，避免实测值出现 100× 这种瞬时假读数
        S.eff = eff;
        statReal = now0;
        statVirtual = S.virtual;
        statFrames = S.frames;
      }

      // full 模式下的 1x：完全走原逻辑（真实时钟），仍计帧便于显示帧率
      // local 模式即使被门控压回 1x，也继续走虚拟时钟（按真实速度推进），保证帧内时间单调、不回退
      if (eff <= 1.0001 && CFG.mode !== 'local') {
        S.lastReal = now0;
        S.frames++;
        return origUpdate.apply(ticker, arguments);
      }
      if (S.inTick > 0) { return origUpdate.apply(ticker, arguments); } // 防重入

      var now = realPerfNow();
      var delta = now - S.lastReal;
      S.lastReal = now;
      if (!(delta > 0)) { delta = 16.7; }
      if (delta > 100) { delta = 100; }   // 切后台回来不追帧，避免瞬间狂跑

      var total = delta * eff;
      var autoK = Math.min(CFG.maxSubSteps, Math.max(1, Math.round(eff)));
      if (CFG.subSteps <= 0) {
        if (S.dynK < 1) { S.dynK = autoK; }
        var k = S.dynK;
      } else {
        var k = CFG.subSteps;
      }
      var step = total / k;
      var tickStart = realPerfNow();

      S.frames++;
      for (var i = 0; i < k; i++) {
        S.virtual += step;
        S.inTick++;
        try {
          ticker.render = (i === k - 1) ? origRender : noopRender;
          origUpdate.call(ticker, false);
        } catch (err) {
          S.lastError = String(err && err.message || err);
          ticker.render = origRender;
          S.inTick--;
          break;
        }
        S.inTick--;
      }
      ticker.render = origRender;

      // 自适应子步：一帧算太久就减子步，算得轻松再加回来，避免高倍数把渲染线程压死
      if (CFG.subSteps <= 0) {
        var spent = realPerfNow() - tickStart;
        if (spent > 40 && S.dynK > 1) { S.dynK--; }
        else if (spent < 12 && S.dynK < autoK) { S.dynK++; }
      }
    };

    S.wrapped = true;
    hookSpine();
    hookTween();
    hookEgretTimers();
    applyAnimSpeed();
    return true;
  }

  /* 引擎在 <head> 里先于 egret 执行，一直等到 egret.ticker 出现为止。
     注意：这游戏是「登录后」才加载 egret 的，等待可能持续几分钟，不能设超时放弃。 */
  function waitEgret() {
    if (hookEgret()) { return; }
    var timer = nativeSetInterval(function () {
      if (hookEgret()) { nativeClearInterval(timer); }
    }, 100);
  }

  /* ---------- 6. 统计与上报 ---------- */
  var statReal = realPerfNow();
  var statVirtual = 0;
  var statFrames = 0;
  var hudEl = null;

  function ensureHud() {
    if (hudEl || !document.body) { return; }
    hudEl = document.createElement('div');
    hudEl.setAttribute('id', '__lhs_speed_hud');
    hudEl.style.cssText = 'position:fixed;left:8px;top:8px;z-index:2147483647;' +
      'padding:3px 8px;border-radius:8px;background:rgba(23,28,39,.72);color:#e4c98e;' +
      'font:12px/1.4 system-ui,-apple-system,sans-serif;pointer-events:none;' +
      'text-shadow:0 1px 2px #000;opacity:.92;white-space:nowrap';
    document.body.appendChild(hudEl);
  }

  function updateHud() {
    if (!CFG.hud) {
      if (hudEl) { hudEl.style.display = 'none'; }
      return;
    }
    ensureHud();
    if (!hudEl) { return; }
    hudEl.style.display = 'block';
    hudEl.textContent = CFG.speed.toFixed(CFG.speed % 1 ? 1 : 0) + '× 实测 ' +
      S.measured.toFixed(2) + '× · ' + Math.round(S.fps) + 'fps' +
      (CFG.mode === 'anim' ? ' · 动画加速' : '');
  }

  function report() {
    updateHud();
    var payload = {
      speed: CFG.speed,
      measured: CFG.mode === 'anim' ? 1 : Number(S.measured.toFixed(2)),
      fps: Math.round(S.fps),
      virtual: Math.round(S.virtual),
      timers: CFG.boostTimers,
      sub: CFG.subSteps,
      hud: CFG.hud,
      mode: CFG.mode,
      eff: Number(S.eff.toFixed(2)),
      quiet: Math.round(realPerfNow() - S.lastSend),
      wrapped: S.wrapped,
      error: S.lastError
    };
    try {
      if (W.LHSStatus && typeof W.LHSStatus.onStatus === 'function') {
        W.LHSStatus.onStatus(JSON.stringify(payload));
      }
    } catch (e) { /* 桥不存在就忽略 */ }
  }

  function statLoop() {
    if (!S.wrapped) { hookEgret(); }
    hookSpine();
    hookTween();
    hookEgretTimers();
    applyAnimSpeed();
    var r = realPerfNow();
    var dr = r - statReal;
    if (dr >= 500) {
      var dv = S.virtual - statVirtual;
      S.measured = CFG.speed <= 1.0001 ? 1 : (dr > 0 ? dv / dr : 1);
      var df = S.frames - statFrames;
      S.fps = dr > 0 ? df * 1000 / dr : 0;
      statReal = r; statVirtual = S.virtual; statFrames = S.frames;
      report();
    }
  }

  /* ---------- 7. 对外接口 ---------- */
  W.LHS_SPEED = {
    version: '1.0.0',
    set: function (n) {
      n = Number(n);
      if (!isFinite(n) || n <= 0) { n = 1; }
      CFG.speed = Math.max(0.25, Math.min(200, n));
      S.lastReal = realPerfNow();
      applyAnimSpeed();
      // 立即刷新一次实测基线，避免切换瞬间误报
      statReal = realPerfNow();
      statVirtual = S.virtual;
      report();
      return CFG.speed;
    },
    get: function () { return CFG.speed; },
    setTimers: function (b) { CFG.boostTimers = !!b; report(); return CFG.boostTimers; },
    setSubSteps: function (n) { CFG.subSteps = Number(n) || 0; report(); return CFG.subSteps; },
    setHud: function (b) { CFG.hud = !!b; report(); return CFG.hud; },
    setMode: function (m) {
      CFG.mode = (m === 'anim') ? 'anim' : 'full';
      S.lastReal = realPerfNow();
      statReal = realPerfNow();
      statVirtual = S.virtual;
      hookSpine();
      hookTween();
      hookEgretTimers();
      applyAnimSpeed();
      report();
      return CFG.mode;
    },
    status: function () {
      return {
        speed: CFG.speed, measured: CFG.mode === 'anim' ? 1 : S.measured, fps: S.fps,
        virtual: S.virtual, timers: CFG.boostTimers, sub: CFG.subSteps,
        hud: CFG.hud, mode: CFG.mode, eff: S.eff, anim: ANIM.spineHooked,
        quiet: Math.round(realPerfNow() - S.lastSend),
        wrapped: S.wrapped, error: S.lastError
      };
    }
  };

  /* ---------- 8. 启动 ---------- */
  installClockHooks();
  installTimerHooks();
  installNetHooks();
  waitEgret();
  nativeSetInterval(statLoop, 500);

  // 页面脚本跑起来后补一次 HUD
  nativeSetTimeout(function () { updateHud(); }, 1500);
})();
