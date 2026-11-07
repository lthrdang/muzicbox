// The browser remote: one self-contained page (no external files, works offline on the LAN),
// styled like a digital mixing console — channel strips with faders, knobs, LED meters, and a
// "screen" with one page per processing block.
enum RemotePage {
    static let html = #"""
<!doctype html>
<html lang="vi">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover, user-scalable=no">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-status-bar-style" content="black">
<meta name="theme-color" content="#111315">
<title>MuzicBox Console</title>
<style>
:root{
 --bg:#111315;--panel:#1d2024;--panel2:#262a2f;--edge:#ffffff12;--screen:#07090b;
 --lab:#ffffff80;--val:#ffffffeb;
 --input:#f2bf40;--hpf:#4dcccc;--gate:#59bff2;--pre:#ff9940;--fb:#fa7359;--tune:#bf8cff;--eq:#73d966;
 --comp:#6699ff;--dly:#facc4d;--rev:#59d9bf;--main:#f2596b;--app:#f280cc;--sub:#bfd94d;
 --mono:ui-monospace,"SF Mono",Menlo,Consolas,monospace;
}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none}
html{touch-action:manipulation;-webkit-text-size-adjust:100%}
html,body{margin:0;background:var(--bg);color:var(--val);font:13px/1.25 -apple-system,system-ui,Roboto,sans-serif}
body{padding:calc(6px + env(safe-area-inset-top)) calc(6px + env(safe-area-inset-right)) calc(16px + env(safe-area-inset-bottom)) calc(6px + env(safe-area-inset-left));
 background:radial-gradient(ellipse at top,#1b1e22,#0d0f11 70%)}
button{font:inherit;color:inherit;border:0;cursor:pointer;touch-action:manipulation}

/* ---------- top bar ---------- */
.top{display:flex;align-items:center;gap:8px;background:linear-gradient(#24282d,#1a1d21);border:1px solid var(--edge);border-radius:8px;padding:5px 8px;margin-bottom:6px;position:sticky;top:0;z-index:5}
.logo{font-weight:900;color:var(--main);letter-spacing:1px;font-size:14px}
.ind{display:flex;flex-direction:column;line-height:1.05;min-width:0}
.ind b{font-size:8px;color:var(--lab);letter-spacing:.5px}
.ind span{font:600 11px var(--mono);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.grow{flex:1;min-width:0}
.run{font-weight:800;font-size:12px;padding:8px 10px;border-radius:6px;min-width:70px;background:#2fbf4f;color:#000;box-shadow:inset 0 -2px #0005}
.run.stop{background:#4a4f56;color:#fff}
.cpuvu{display:flex;flex-direction:column;gap:1px;flex:none;width:52px}
.cpuvu b{font-size:8px;color:var(--lab);letter-spacing:.5px}
.cpuvu span{font:600 9px var(--mono);line-height:1}
.cbar{position:relative;height:6px;border-radius:2px;background:#000;box-shadow:inset 0 0 0 1px #ffffff14;overflow:hidden}
.cbar i{position:absolute;left:0;top:0;bottom:0;width:0;background:linear-gradient(90deg,#3d4 0,#3d4 50%,#fc3 70%,#f33 90%);background-size:52px 100%;transition:width .12s linear}
.cbar em{position:absolute;top:0;bottom:0;width:2px;left:0;background:#fff}
.sdot{width:9px;height:9px;border-radius:50%;background:#555;flex:none;box-shadow:0 0 6px currentColor}
.sdot.on{background:#3d3;color:#3d3}.sdot.warn{background:#f93;color:#f93}.sdot.err{background:#e33;color:#e33}
@media(max-width:560px){.ind.opt{display:none}}

/* ---------- desk ---------- */
.desk{display:flex;gap:6px;align-items:stretch}
.bank{display:flex;gap:4px;flex:none;overflow-x:auto;scrollbar-width:none}
.bank::-webkit-scrollbar{display:none}
.screen{flex:1;min-width:0}
@media(max-width:999px){.desk{flex-direction:column}}
.bank>:first-child{margin-left:auto}.bank>:last-child{margin-right:auto}
/* Phones (portrait): fader layers like a console's bank keys; MAIN stays pinned; strips stretch to fill. */
.layers{display:none;gap:4px;margin-bottom:6px}
.layers .btn{flex:1;padding:9px 2px;font-size:11px}
.narrow .layers{display:flex}
.narrow .bank{width:100%;overflow-x:auto}
.narrow .bank>*{margin:0!important}
.narrow .bank .strip{flex:1 0 auto}
/* Phones in landscape (short screen): compact strips that fit the height; details live on the screen pages. */
@media (max-height:500px) and (orientation:landscape){
  .opt{display:none!important}
  .top{position:static;margin-bottom:4px;padding:3px 8px}
  .bank{height:calc(100vh - 52px - env(safe-area-inset-top) - env(safe-area-inset-bottom));
        height:calc(100dvh - 52px - env(safe-area-inset-top) - env(safe-area-inset-bottom))}
  .bank .strip{flex:1 0 auto;padding:4px 4px 6px;gap:4px}
  .fwrap{min-height:120px}
  .btn{padding:6px 2px}
  .scrib{padding:2px}
  .scrib span{display:none}
}
/* iOS zooms into a focused <select> whose text is under 16 px. */
@supports (-webkit-touch-callout:none){.strip select{font-size:16px;padding:3px 2px}}
@media(min-width:1000px){.desk{height:calc(100vh - 60px - env(safe-area-inset-top) - env(safe-area-inset-bottom));height:calc(100dvh - 60px - env(safe-area-inset-top) - env(safe-area-inset-bottom));min-height:560px}.lcd{flex:1;overflow-y:auto}.graph{height:260px}.pknobs .knob{--w:56px!important}}

.strip{background:linear-gradient(90deg,#202328,#2a2e34 50%,#202328);border:1px solid var(--edge);border-radius:8px;padding:6px 5px 8px;display:flex;flex-direction:column;gap:5px;flex:none}
.strip.ch{width:136px}.strip.ap{width:96px}.strip.fx{width:66px}.strip.mn{width:96px}
.strip select{font:600 10px -apple-system,system-ui,sans-serif;color:#ddd;background:#0008;border:1px solid #ffffff20;border-radius:4px;padding:5px 2px;width:100%}
.stat{font-size:8px;color:#f93;text-align:center;min-height:10px}
.scrib{border-radius:4px;padding:4px 3px;text-align:center;color:#000;box-shadow:inset 0 1px #fff6,inset 0 -2px #0003}
.scrib b{display:block;font-size:11px;font-weight:900;letter-spacing:.5px}
.scrib span{display:block;font-size:8px;opacity:.75;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.cap{font-size:8px;font-weight:800;color:var(--lab);letter-spacing:1px;text-align:center;border-top:1px solid var(--edge);padding-top:4px}

/* buttons with LEDs */
.btn{background:linear-gradient(#3a3f46,#2b2f35);border-radius:5px;padding:7px 2px;font-size:10px;font-weight:800;letter-spacing:.5px;box-shadow:inset 0 1px #fff2,0 1px 2px #0008;color:#ddd;text-align:center}
.btn.lit{background:var(--c,#e33);color:#000;box-shadow:0 0 10px var(--c,#e33),inset 0 1px #fff6}
.btn:active{transform:translateY(1px)}
.btnrow{display:flex;gap:4px}.btnrow .btn{flex:1}

/* processing rows */
.rows{display:flex;flex-direction:column;gap:3px}
.prow{display:flex;align-items:center;gap:4px;background:#0006;border-radius:4px;padding:2px 3px 2px 2px;border:1px solid transparent}
.prow.sel{border-color:var(--c)}
.led{width:16px;height:16px;border-radius:3px;background:#ffffff14;flex:none;padding:0;box-shadow:inset 0 1px 2px #000}
.led.on{background:var(--c);box-shadow:0 0 6px var(--c)}
.prow .nm{flex:1;font-size:10px;font-weight:800;padding:4px 0;color:#ddd;white-space:nowrap}
.prow .ro{font:10px var(--mono);color:var(--lab);white-space:nowrap}
.prow.off .nm{color:#ffffff66}

/* knobs */
.knobs{display:flex;justify-content:space-around;gap:2px;flex-wrap:wrap}
.knob{display:flex;flex-direction:column;align-items:center;width:calc(var(--w,44px) * var(--ks,1));touch-action:none;cursor:ns-resize}
.knob svg{width:calc(var(--w,44px) * var(--ks,1));height:calc(var(--w,44px) * var(--ks,1));overflow:visible}
/* Phones: bigger knobs (fingers, not a mouse). */
.narrow .knob{--ks:1.4}
.narrow .knob .kl{font-size:9px}.narrow .knob .kv{font-size:10px}
.narrow .pknobs .knob{--ks:1.45}
.narrow .strip.ap .knobs[style*="nowrap"] .knob{--ks:1.3}
@media (max-height:500px) and (orientation:landscape){.knob{--ks:1.25}}
.knob .kl{font-size:8px;font-weight:800;color:var(--lab);letter-spacing:.5px;margin-top:1px;white-space:nowrap}
.knob .kv{font:600 9px var(--mono);color:var(--val);white-space:nowrap}
.knob.drag .kv{color:var(--c)}

/* faders */
.fwrap{display:flex;gap:3px;justify-content:center;flex:1;min-height:200px}
.fader{position:relative;width:46px;touch-action:none;cursor:ns-resize}
.fader .slot{position:absolute;left:50%;top:14px;bottom:14px;width:6px;margin-left:-3px;background:#000;border-radius:3px;box-shadow:inset 0 1px 2px #000,0 0 0 1px #ffffff10}
.fader .fill{position:absolute;left:50%;bottom:14px;width:2px;margin-left:-1px;background:var(--c);opacity:.8}
.fader .marks{position:absolute;left:0;top:14px;bottom:14px;width:100%;pointer-events:none}
.fader .marks i{position:absolute;left:0;font:normal 7px var(--mono);color:#ffffff70;transform:translateY(-50%)}
.fader .marks i::after{content:"";position:absolute;left:14px;top:50%;width:4px;border-top:1px solid #ffffff40}
.fader .marks i.r::after{left:auto;right:-26px}
.fader .capx{position:absolute;left:50%;width:34px;height:28px;margin-left:-17px;margin-top:-14px;border-radius:3px;
 background:linear-gradient(#e9e9e9,#bdbdbd 45%,#8d8d8d 50%,#c9c9c9 55%,#f2f2f2);box-shadow:0 3px 6px #000a,inset 0 0 0 1px #0004}
.fader .capx::after{content:"";position:absolute;left:3px;right:3px;top:13px;height:2px;background:var(--c)}
.fval{font:700 11px var(--mono);text-align:center}
.meter{width:9px;background:#000;border-radius:2px;margin:14px 0;position:relative;box-shadow:inset 0 0 0 1px #ffffff10}
.meter canvas{position:absolute;inset:0;width:100%;height:100%}

/* ---------- screen ---------- */
.screen{background:linear-gradient(#25292e,#1b1e22);border:1px solid var(--edge);border-radius:8px;padding:6px;display:flex;flex-direction:column;gap:6px}
.tabs{display:flex;gap:3px;overflow-x:auto;scrollbar-width:none}
.tabs::-webkit-scrollbar{display:none}
.tab{flex:1 0 auto;background:#ffffff0d;border-radius:4px;padding:7px 8px;font-size:10px;font-weight:800;color:var(--c);white-space:nowrap}
.tab.on{background:var(--c);color:#000}
.lcd{background:var(--screen);border:1px solid #000;box-shadow:inset 0 2px 8px #000,0 0 0 1px #ffffff0d;border-radius:6px;padding:10px;min-height:260px}
.ph{display:flex;align-items:center;gap:8px;margin-bottom:8px}
.ph h3{margin:0;font-size:14px;letter-spacing:1px;color:var(--c)}
.ph .note{flex:1;font-size:10px;color:var(--lab)}
.onb{padding:6px 10px}
.pg{display:none}.pg.on{display:block}
.pknobs{display:flex;flex-wrap:wrap;gap:10px 14px;justify-content:center;margin:8px 0}
.graph{width:100%;height:150px;display:block;background:#0b0e11;border-radius:4px;border:1px solid #ffffff0d}
.bar{height:10px;background:#000;border-radius:2px;overflow:hidden;position:relative;box-shadow:inset 0 0 0 1px #ffffff12}
.bar i{position:absolute;top:0;bottom:0;right:0;background:var(--c)}
.bar.l i{right:auto;left:0}
.bar b{position:absolute;top:-2px;bottom:-2px;width:2px;background:#fff}
.ml{display:flex;justify-content:space-between;font-size:9px;color:var(--lab);margin:6px 0 2px;font-family:var(--mono)}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(64px,1fr));gap:4px;margin:8px 0}
.grid .btn{padding:9px 2px}
.big{font:800 40px var(--mono);text-align:center;color:var(--c);text-shadow:0 0 12px var(--c)}
.small{font-size:10px;color:var(--lab)}

/* ---------- overlays ---------- */
#login{position:fixed;inset:0;background:#000d;display:none;align-items:center;justify-content:center;z-index:20}
#login.show{display:flex}
#login .box{width:min(320px,90vw);text-align:center;background:var(--panel2);border:1px solid var(--edge);border-radius:10px;padding:16px}
#pin{font:700 34px var(--mono);letter-spacing:12px;text-align:center;width:100%;background:#000;color:#fff;border:1px solid #444;border-radius:8px;padding:10px;-webkit-user-select:text;user-select:text}
#loginMsg{color:#f88;min-height:20px;font-size:12px;margin:8px 0}
#off{position:fixed;left:0;right:0;bottom:0;background:#a22;color:#fff;text-align:center;padding:10px;font-weight:700;display:none;z-index:10}
#off.show{display:block}
</style>
</head>
<body>
<div class="top">
  <span class="sdot" id="dot"></span><span class="logo">MUZICBOX</span>
  <button class="run" id="run">START</button>
  <button class="btn" id="topMute" style="--c:#f33;padding:8px 8px">MUTE</button>
  <div class="ind grow"><b id="stLab">TRẠNG THÁI</b><span id="status">Đang kết nối…</span></div>
  <div class="ind opt"><b>TRỄ</b><span id="lat">—</span></div>
  <div class="cpuvu" title="CPU: thời gian xử lý / thời gian buffer (100% = rớt tiếng)"><b>CPU</b>
    <div class="cbar"><i id="cpuFill"></i><em id="cpuPk"></em></div><span id="cpu">—</span></div>
</div>

<div class="layers" id="layers"></div>
<div class="desk">
  <div class="bank" id="bank"></div>
  <div class="screen" id="screen">
    <div class="tabs" id="tabs"></div>
    <div class="lcd" id="lcd"></div>
  </div>
</div>

<div id="login"><div class="box">
  <div style="font-weight:800;letter-spacing:1px;margin-bottom:6px">NHẬP PIN</div>
  <div class="small" style="margin-bottom:10px">PIN hiện trên máy Mac: trang SETUP → Điều khiển từ xa</div>
  <input id="pin" inputmode="numeric" maxlength="4" autocomplete="off">
  <div id="loginMsg"></div>
  <button class="btn" id="pinOk" style="width:100%;padding:12px;--c:var(--main)">VÀO</button>
</div></div>
<div id="off">Mất kết nối với máy Mac — âm thanh vẫn chạy bình thường. Đang kết nối lại…</div>

<script>
"use strict";
const $ = id => document.getElementById(id);
const h = (tag, cls, html) => { const e = document.createElement(tag); if (cls) e.className = cls; if (html !== undefined) e.innerHTML = html; return e; };
let PIN = localStorage.getItem("livemic.pin") || "";
let S = null, M = [];
let es = null;
const controls = [];     // {apply(state)}
const ticks = [];        // called on every meter frame

// ---------- tapers (position 0..1 ↔ value) ----------
const lin = (lo, hi) => ({to: v => (v - lo) / (hi - lo), from: p => lo + p * (hi - lo)});
const logT = (lo, hi) => ({to: v => Math.log(v / lo) / Math.log(hi / lo), from: p => lo * Math.pow(hi / lo, p)});
const pts = P => ({
  to: v => { if (v <= P[0][0]) return P[0][1]; for (let i = 1; i < P.length; i++) if (v <= P[i][0]) { const a = P[i-1], b = P[i]; return a[1] + (b[1]-a[1]) * (v-a[0]) / (b[0]-a[0]); } return 1; },
  from: p => { if (p <= P[0][1]) return P[0][0]; for (let i = 1; i < P.length; i++) if (p <= P[i][1]) { const a = P[i-1], b = P[i]; return a[0] + (b[0]-a[0]) * (p-a[1]) / (b[1]-a[1]); } return P[P.length-1][0]; }
});
const CH_T = pts([[-90,0],[-60,.06],[-40,.18],[-30,.30],[-20,.45],[-10,.62],[-5,.71],[0,.80],[5,.90],[10,1]]);
const MA_T = pts([[-60,0],[-50,.08],[-40,.20],[-30,.35],[-20,.55],[-10,.76],[-5,.88],[0,1]]);
const clamp = (v, a, b) => Math.max(a, Math.min(b, v));

const get = (o, path) => path.split(".").reduce((a, k) => a == null ? a : a[k], o);
const nest = (path, v) => path.split(".").reduceRight((acc, k) => ({[k]: acc}), v);
const merge = (a, b) => { for (const k in b) { if (b[k] && typeof b[k] === "object" && !Array.isArray(b[k]) && a[k] && typeof a[k] === "object") merge(a[k], b[k]); else a[k] = b[k]; } return a; };

// ---------- sending (one request in flight; moves are merged) ----------
let pending = null, inFlight = false;
function send(cmd) { pending = merge(pending || {}, cmd); flush(); }
async function flush() {
  if (inFlight || !pending) return;
  const body = pending; pending = null; inFlight = true;
  try {
    const r = await fetch("/api/cmd", {method: "POST", headers: {"Content-Type": "application/json", "X-PIN": PIN}, body: JSON.stringify(body)});
    if (r.status === 401 || r.status === 429) showLogin(await r.text());
    else if (r.ok) applyState(await r.json());
  } catch (e) { /* the event stream shows the offline banner */ }
  inFlight = false;
  if (pending) setTimeout(flush, 30);
}
const setting = (path, v) => send({settings: nest(path, v)});

// ---------- formatting ----------
const fDb = v => v <= -89.5 ? "−∞" : (v > 0 ? "+" : "") + v.toFixed(1);
const fHz = v => v >= 1000 ? (v / 1000).toFixed(v >= 10000 ? 0 : 1) + "k" : Math.round(v) + "";
const fPct = v => Math.round(v) + "%";
const fMs = v => Math.round(v) + "ms";

// Binding helper: o.path (in settings) or o.get/o.set.
const reader = o => s => o.path ? get(s.settings, o.path) : o.get(s);
const writer = o => v => o.path ? setting(o.path, v) : o.set(v);

// ---------- knob ----------
// Arc from −135° to +135°. Drag up/down (relative); double-tap = default.
function arcPath(cx, cy, r, a0, a1) {
  const p = a => [cx + r * Math.sin(a), cy - r * Math.cos(a)];
  const [x0, y0] = p(a0), [x1, y1] = p(a1);
  return `M${x0.toFixed(2)} ${y0.toFixed(2)}A${r} ${r} 0 ${a1 - a0 > Math.PI ? 1 : 0} 1 ${x1.toFixed(2)} ${y1.toFixed(2)}`;
}
function knob(parent, o) {
  const t = o.taper || lin(o.min, o.max), c = o.c || "#ccc", w = o.w || 44;
  const el = h("div", "knob");
  el.style.setProperty("--c", c); el.style.setProperty("--w", w + "px");
  const A = 2.356; // 135°
  const zero = o.bipolar ? t.to(0) : 0;
  el.innerHTML = `<svg viewBox="0 0 60 60">
    <path d="${arcPath(30, 30, 25, -A, A)}" stroke="#000" stroke-width="5" fill="none" stroke-linecap="round"/>
    <path class="arc" stroke="${c}" stroke-width="4" fill="none" stroke-linecap="round" style="filter:drop-shadow(0 0 3px ${c})"/>
    <circle cx="30" cy="30" r="18" fill="url(#kg)" stroke="#000" stroke-width="1"/>
    <line class="ptr" x1="30" y1="30" x2="30" y2="15" stroke="#fff" stroke-width="2.5" stroke-linecap="round"/>
  </svg><div class="kl">${o.label}</div><div class="kv"></div>`;
  parent.appendChild(el);
  const arc = el.querySelector(".arc"), ptr = el.querySelector(".ptr"), kv = el.querySelector(".kv");
  const fmt = o.fmt || (v => v.toFixed(o.step < 1 ? 1 : 0));
  let cur = null, busyUntil = 0;
  const draw = v => {
    const p = clamp(t.to(v), 0, 1), a = -A + 2 * A * p, z = -A + 2 * A * zero;
    arc.setAttribute("d", Math.abs(a - z) < 0.01 ? "" : arcPath(30, 30, 25, Math.min(a, z), Math.max(a, z)));
    ptr.setAttribute("transform", `rotate(${a * 180 / Math.PI} 30 30)`);
    kv.textContent = fmt(v);
  };
  const commit = v => {
    if (o.snap) v = o.snap(v); else if (o.step) v = Math.round(v / o.step) * o.step;
    v = clamp(v, o.min, o.max);
    if (v === cur) return;
    cur = v; draw(v); writer(o)(v);
  };
  let y0 = 0, p0 = 0, lastTap = 0, moved = false;
  el.addEventListener("pointerdown", e => {
    e.preventDefault(); el.setPointerCapture(e.pointerId);
    y0 = e.clientY; p0 = clamp(t.to(cur ?? o.min), 0, 1); moved = false;
    el.classList.add("drag"); busyUntil = Infinity;
  });
  el.addEventListener("pointermove", e => {
    if (!el.hasPointerCapture(e.pointerId)) return;
    const dy = y0 - e.clientY;
    if (Math.abs(dy) > 2) moved = true;
    commit(t.from(clamp(p0 + dy / 180, 0, 1)));
  });
  const up = e => {
    el.classList.remove("drag"); busyUntil = Date.now() + 600;
    if (!moved) {
      const now = Date.now();
      if (now - lastTap < 350 && o.def !== undefined) { cur = null; commit(o.def); }
      lastTap = now;
    }
  };
  el.addEventListener("pointerup", up); el.addEventListener("pointercancel", up);
  controls.push({apply: s => { if (Date.now() < busyUntil) return; const v = reader(o)(s); if (v !== undefined && v !== null) { cur = v; draw(v); } }});
  return el;
}

// ---------- meter (segmented LED, canvas) ----------
function meter(parent, getDb) {
  const m = h("div", "meter"); const cv = h("canvas"); m.appendChild(cv); parent.appendChild(m);
  let hold = -90, holdT = 0;
  ticks.push(() => {
    const W = m.clientWidth, H = m.clientHeight; if (!W || !H) return;
    const dpr = window.devicePixelRatio || 1;
    if (cv.width !== Math.round(W * dpr) || cv.height !== Math.round(H * dpr)) { cv.width = Math.round(W * dpr); cv.height = Math.round(H * dpr); }
    const g = cv.getContext("2d"); g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, W, H);
    const [pk, rms] = getDb();
    const now = Date.now();
    if (pk >= hold || now - holdT > 1500) { hold = pk; holdT = now; }
    const n = Math.max(12, Math.floor(H / 4)), seg = H / n;
    const toSeg = db => Math.round(clamp((db + 60) / 60, 0, 1) * n);
    const lit = toSeg(rms), pkS = toSeg(pk), hs = toSeg(hold);
    for (let i = 0; i < n; i++) {
      const f = i / n, col = f > .95 ? "#f33" : f > .8 ? "#fc3" : "#3d4";
      const on = i < lit || (i < pkS);
      g.fillStyle = on ? col : "#ffffff10";
      g.globalAlpha = i < lit ? 1 : (i < pkS ? .55 : 1);
      g.fillRect(1, H - (i + 1) * seg + 0.5, W - 2, seg - 1.2);
    }
    g.globalAlpha = 1;
    if (hs > 0) { g.fillStyle = hs / n > .95 ? "#f33" : "#fff"; g.fillRect(1, H - hs * seg + 0.5, W - 2, Math.max(1.5, seg - 1.2)); }
  });
  return m;
}

// ---------- fader (relative drag: touching never jumps the level) ----------
function fader(parent, o) {
  const t = o.taper || lin(o.min, o.max), c = o.c || "#ccc";
  const wrap = h("div", "fwrap"), f = h("div", "fader");
  f.style.setProperty("--c", c);
  f.innerHTML = `<div class="slot"></div><div class="fill"></div><div class="marks"></div><div class="capx"></div>`;
  const marks = f.querySelector(".marks");
  (o.marks || []).forEach(([v, label]) => { const i = h("i", "", label); i.style.top = ((1 - t.to(v)) * 100) + "%"; marks.appendChild(i); });
  wrap.appendChild(f);
  if (o.meters) o.meters.forEach(gm => meter(wrap, gm));
  parent.appendChild(wrap);
  const val = h("div", "fval"); val.style.color = c; parent.appendChild(val);
  const capx = f.querySelector(".capx"), fill = f.querySelector(".fill");
  const fmt = o.fmt || fDb;
  let cur = null, busyUntil = 0;
  const draw = v => {
    const p = clamp(t.to(v), 0, 1);
    capx.style.top = `calc(14px + (100% - 28px) * ${1 - p})`;
    fill.style.height = `calc((100% - 28px) * ${p})`;
    val.textContent = fmt(v) + (o.unit || "");
  };
  const commit = v => {
    if (o.step) v = Math.round(v / o.step) * o.step;
    v = clamp(v, o.min, o.max);
    if (v === cur) return;
    cur = v; draw(v); writer(o)(v);
  };
  let y0 = 0, p0 = 0, lastTap = 0, moved = false;
  f.addEventListener("pointerdown", e => {
    e.preventDefault(); f.setPointerCapture(e.pointerId);
    y0 = e.clientY; p0 = clamp(t.to(cur ?? o.min), 0, 1); moved = false; busyUntil = Infinity;
  });
  f.addEventListener("pointermove", e => {
    if (!f.hasPointerCapture(e.pointerId)) return;
    const dy = y0 - e.clientY;
    if (Math.abs(dy) > 2) moved = true;
    commit(t.from(clamp(p0 + dy / (f.clientHeight - 28), 0, 1)));
  });
  const up = () => {
    busyUntil = Date.now() + 600;
    if (!moved) { const now = Date.now(); if (now - lastTap < 350 && o.def !== undefined) { cur = null; commit(o.def); } lastTap = now; }
  };
  f.addEventListener("pointerup", up); f.addEventListener("pointercancel", up);
  controls.push({apply: s => { if (Date.now() < busyUntil) return; const v = reader(o)(s); if (v !== undefined) { cur = v; draw(v); } }});
}

// ---------- buttons ----------
function btn(parent, label, c, isLit, onTap, cls) {
  const b = h("button", "btn" + (cls ? " " + cls : ""), label);
  b.style.setProperty("--c", c); b.onclick = onTap; parent.appendChild(b);
  if (isLit) controls.push({apply: s => b.classList.toggle("lit", !!isLit(s))});
  return b;
}
const toggle = path => () => setting(path, !(S && get(S.settings, path)));

// ---------- PEQ (Yamaha-style 4 band) ----------
const R40 = [1.00,1.06,1.12,1.18,1.25,1.32,1.40,1.50,1.60,1.70,1.80,1.90,2.00,2.12,2.24,2.36,2.50,2.65,2.80,3.00,3.15,3.35,3.55,3.75,
             4.00,4.25,4.50,4.75,5.00,5.30,5.60,6.00,6.30,6.70,7.10,7.50,8.00,8.50,9.00,9.50];
const GRID = (() => { const g = []; [10, 100, 1000, 10000].forEach(d => R40.forEach(m => { const f = Math.round(m * d * 100) / 100; if (f >= 20 && f <= 20000) g.push(f); })); if (g[g.length - 1] !== 20000) g.push(20000); return g; })();
const snapF = f => { const t = Math.log2(clamp(f, 20, 20000)); let best = GRID[0]; for (const x of GRID) if (Math.abs(Math.log2(x) - t) < Math.abs(Math.log2(best) - t)) best = x; return best; };
const peqHz = f => f >= 10000 ? (f / 1000).toFixed(1) + "k" : f >= 1000 ? (f / 1000).toFixed(2) + "k" : f >= 100 ? Math.round(f) + "" : f.toFixed(1);
const BAND_KEYS = ["low", "lowMid", "highMid", "high"], BAND_NAMES = ["LOW", "LOW-MID", "HIGH-MID", "HIGH"];
const BAND_DEF = [125, 1000, 4000, 10000];
const BAND_TYPES = [["lowShelf", "peak", "highPass"], ["peak"], ["peak"], ["highShelf", "peak", "lowPass"]];
const TYPE_LABEL = {lowShelf: "SHELF", highShelf: "SHELF", peak: "PEAK", highPass: "HPF", lowPass: "LPF"};
const usesGain = b => b.type !== "highPass" && b.type !== "lowPass";
const bandBiquad = (b, sr) => b.type === "lowShelf" ? biq("ls", b.frequency, b.gainDb, 0, sr) : b.type === "highShelf" ? biq("hs", b.frequency, b.gainDb, 0, sr)
  : b.type === "peak" ? biq("peak", b.frequency, b.gainDb, b.q, sr) : b.type === "highPass" ? biq("hp", b.frequency, 0, Math.SQRT1_2, sr) : biq("lp", b.frequency, 0, Math.SQRT1_2, sr);

/// One PEQ editor (graph with draggable points + 4 band columns). getEq(s) → PEQ, patch(obj) sends a partial PEQ.
function peqEditor(el, c, getEq, patch, extra) {
  const cv = h("canvas", "graph"); el.appendChild(cv);
  const cols = h("div", "pknobs"); cols.style.alignItems = "flex-start"; el.appendChild(cols);
  BAND_KEYS.forEach((k, i) => {
    const col = h("div", ""); col.style.cssText = "display:flex;flex-direction:column;align-items:center;gap:4px;background:#ffffff08;border-radius:6px;padding:6px";
    col.appendChild(h("div", "", `<b style="font-size:9px;color:${c}">${BAND_NAMES[i]}</b>`));
    const tr = h("div", "btnrow"); col.appendChild(tr);
    if (BAND_TYPES[i].length > 1) BAND_TYPES[i].forEach(t => { const b = btn(tr, TYPE_LABEL[t], c, s => getEq(s)[k].type === t, () => patch({[k]: {type: t}})); b.style.cssText += ";padding:4px 5px;font-size:9px"; });
    else tr.appendChild(h("div", "small", "PEAK"));
    const kr = h("div", "knobs"); kr.style.flexWrap = "nowrap"; col.appendChild(kr);
    const get = f => s => getEq(s)[k][f], set = f => v => patch({[k]: {[f]: v}});
    knob(kr, {label: "FREQ", min: 20, max: 20000, def: BAND_DEF[i], taper: logT(20, 20000), snap: snapF, c, fmt: peqHz, w: 36, get: get("frequency"), set: set("frequency")});
    const gk = knob(kr, {label: "GAIN", min: -18, max: 18, step: 0.1, def: 0, c, fmt: v => (v > 0 ? "+" : "") + v.toFixed(1), bipolar: true, w: 36, get: get("gainDb"), set: set("gainDb")});
    const qk = knob(kr, {label: "Q", min: 0.1, max: 16, def: 0.7, taper: logT(0.1, 16), snap: v => Math.round(v * 100) / 100, c, fmt: v => v < 1 ? v.toFixed(2) : v.toFixed(1), w: 36, get: get("q"), set: set("q")});
    controls.push({apply: s => { const b = getEq(s)[k]; gk.style.opacity = usesGain(b) ? 1 : .3; gk.style.pointerEvents = usesGain(b) ? "" : "none"; qk.style.opacity = b.type === "peak" ? 1 : .3; qk.style.pointerEvents = b.type === "peak" ? "" : "none"; }});
    cols.appendChild(col);
  });
  const fl = h("div", "btnrow"); el.appendChild(fl);
  btn(fl, "FLAT (gain về 0)", c, null, () => patch(Object.fromEntries(BAND_KEYS.map(k => [k, {gainDb: 0}]))));
  const draw = () => S && drawPEQ(cv, getEq(S), c, extra ? extra(S) : null);
  controls.push({apply: draw});
  // Drag the points on the graph: horizontal = frequency (1/12-oct grid), vertical = gain.
  let band = -1;
  const R = 18, pos = e => { const r = cv.getBoundingClientRect(); return [e.clientX - r.left, e.clientY - r.top, r.width, r.height]; };
  cv.style.touchAction = "none";
  cv.addEventListener("pointerdown", e => {
    if (!S) return;
    const [x, y, W, H] = pos(e), eq = getEq(S);
    const fx = f => Math.log(f / 20) / Math.log(1000) * W, fy = d => H / 2 - d / R * (H / 2 - 6);
    let best = 1e9; band = -1;
    BAND_KEYS.forEach((k, i) => { const b = eq[k]; const d = Math.hypot(fx(b.frequency) - x, fy(usesGain(b) ? b.gainDb : 0) - y); if (d < best) { best = d; band = i; } });
    if (best > 40) { band = -1; return; }
    cv.setPointerCapture(e.pointerId); e.preventDefault();
  });
  cv.addEventListener("pointermove", e => {
    if (band < 0 || !cv.hasPointerCapture(e.pointerId) || !S) return;
    const [x, y, W, H] = pos(e), k = BAND_KEYS[band], b = getEq(S)[k];
    const f = snapF(20 * Math.pow(1000, clamp(x, 0, W) / W));
    const p = {frequency: f};
    if (usesGain(b)) p.gainDb = Math.round(clamp((H / 2 - y) / (H / 2 - 6) * R, -18, 18) * 10) / 10;
    Object.assign(b, p); draw();
    patch({[k]: p});
  });
  const end = () => band = -1;
  cv.addEventListener("pointerup", end); cv.addEventListener("pointercancel", end);
  return draw;
}

// ---------- screen pages ----------
const PAGES = [];
let page = localStorage.getItem("livemic.page") || "eq";
function selectPage(id) {
  page = id; localStorage.setItem("livemic.page", id);
  PAGES.forEach(p => { p.tab.classList.toggle("on", p.id === id); p.el.classList.toggle("on", p.id === id); });
  document.querySelectorAll(".prow").forEach(r => r.classList.toggle("sel", r.dataset.page === id));
  PAGES.forEach(p => p.id === id && p.onShow && p.onShow());
}
function addPage(id, title, c, enPath, note, build, onShow) {
  const tab = h("button", "tab", title); tab.style.setProperty("--c", c); tab.onclick = () => selectPage(id); $("tabs").appendChild(tab);
  const el = h("div", "pg"); el.style.setProperty("--c", c);
  const ph = h("div", "ph", `<h3>${title}</h3><div class="note">${note || ""}</div>`);
  if (enPath) btn(ph, "BYPASS", c, s => get(s.settings, enPath), toggle(enPath), "onb");
  el.appendChild(ph);
  if (enPath) controls.push({apply: s => { const on = get(s.settings, enPath); ph.querySelector(".onb").textContent = on ? "ON" : "BYPASS"; el.style.opacity = on ? 1 : .7; }});
  $("lcd").appendChild(el);
  build(el, c);
  PAGES.push({id, tab, el, onShow});
}
function pk(parent) { const d = h("div", "pknobs"); parent.appendChild(d); return d; }
function grBar(parent, label, idx, c) {
  const ml = h("div", "ml", `<span>${label}</span><span></span>`), bar = h("div", "bar"); bar.style.setProperty("--c", c);
  const i = h("i"); bar.appendChild(i); parent.appendChild(ml); parent.appendChild(bar);
  ticks.push(() => { const v = Math.min(20, -(M[idx] || 0)); i.style.width = (v / 20 * 100) + "%"; ml.lastChild.textContent = (M[idx] || 0).toFixed(1) + " dB"; });
}

// ---------- strips ----------
const bank = $("bank");
const NOTE = ["C","C♯","D","E♭","E","F","F♯","G","A♭","A","B♭","B"];
const noteName = m => m < 0 ? "—" : NOTE[((Math.round(m) % 12) + 12) % 12] + (Math.floor(Math.round(m) / 12) - 1);
const rowReadouts = [];

// CH 1
{
  const st = h("div", "strip ch"); st.dataset.layer = "ch"; bank.appendChild(st);
  const sc = h("div", "scrib", `<b>CH 1 · MIC</b><span id="chDev">—</span>`); sc.style.background = "var(--input)"; st.appendChild(sc);
  const k = h("div", "knobs"); st.appendChild(k);
  knob(k, {label: "GAIN", path: "inputGainDb", min: -12, max: 24, step: 0.5, def: 0, c: "var(--input)", fmt: v => fDb(v), w: 42});
  const pkx = h("div", "", `<div class="led" id="clipLed" style="--c:#f33;margin:10px auto 2px;width:14px;height:14px;border-radius:50%"></div><div class="kl" style="font-size:8px;color:var(--lab);font-weight:800">PEAK</div><div class="kv" id="inPk" style="font:9px var(--mono)">−∞</div>`);
  pkx.style.textAlign = "center"; k.appendChild(pkx);
  st.appendChild(h("div", "cap opt", "XỬ LÝ"));
  const rows = h("div", "rows opt"); st.appendChild(rows);
  const row = (name, c, enPath, pageId, readout) => {
    const r = h("div", "prow"); r.style.setProperty("--c", c); r.dataset.page = pageId;
    const led = h("button", "led"); led.onclick = toggle(enPath);
    const nm = h("div", "nm", name), ro = h("div", "ro", "");
    nm.onclick = ro.onclick = () => selectPage(pageId);
    r.append(led, nm, ro); rows.appendChild(r);
    controls.push({apply: s => { const on = !!get(s.settings, enPath); led.classList.toggle("on", on); r.classList.toggle("off", !on); }});
    rowReadouts.push(() => { if (S) ro.textContent = readout(S, M); });
  };
  row("HPF", "var(--hpf)", "highPass.enabled", "hpf", s => fHz(s.settings.highPass.frequency));
  row("GATE", "var(--gate)", "gate.enabled", "gate", (s, m) => !s.settings.gate.enabled ? "—" : (m[6] ? "MỞ" : "ĐÓNG"));
  row("PRE COMP", "var(--pre)", "preampComp.enabled", "pre", (s, m) => s.settings.preampComp.enabled ? (m[4] || 0).toFixed(1) : "—");
  row("CHỐNG HÚ", "var(--fb)", "feedback.enabled", "fb", (s, m) => s.learning ? "HỌC" : (m[13] || 0) + "+" + (m[14] || 0));
  row("TUNE", "var(--tune)", "autotune.enabled", "tune", (s, m) => !s.settings.autotune.enabled ? (s.settings.autotune.hardTune ? "HARD" : "—") : (m[7] > 0 ? noteName(m[8]) : "—"));
  row("EQ", "var(--eq)", "eq.enabled", "eq", s => BAND_KEYS.map(k => { const b = s.settings.eq[k]; return b.type === "highPass" ? "HP" : b.type === "lowPass" ? "LP" : (b.gainDb > 0 ? "+" : "") + b.gainDb.toFixed(0); }).join(" "));
  row("COMP", "var(--comp)", "compressor.enabled", "comp", (s, m) => s.settings.compressor.enabled ? (m[5] || 0).toFixed(1) : "—");
  st.appendChild(h("div", "cap opt", "FX SEND"));
  const sk = h("div", "knobs opt"); st.appendChild(sk);
  knob(sk, {label: "DLY", path: "delay.mixPercent", min: 0, max: 60, step: 1, def: 12, c: "var(--dly)", fmt: fPct, w: 34});
  knob(sk, {label: "REV", path: "reverb.mixPercent", min: 0, max: 80, step: 1, def: 10, c: "var(--rev)", fmt: fPct, w: 34});
  const br = h("div", "btnrow"); st.appendChild(br);
  btn(br, "MUTE", "#f33", s => s.channelMuted, () => send({channelMuted: !(S && S.channelMuted)}));
  btn(br, "SEL", "var(--input)", null, () => selectPage("eq"));
  fader(st, {min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--input)", get: s => s.channelDb, set: v => send({channelDb: v}),
    marks: [[10,"+10"],[5,"+5"],[0,"0"],[-10,"10"],[-20,"20"],[-40,"40"],[-90,"∞"]], meters: [() => [M[0] ?? -90, M[1] ?? -90]]});
}
// CH 2 · APP (audio of other apps)
{
  const st = h("div", "strip ap"); st.dataset.layer = "ch"; bank.appendChild(st);
  const sc = h("div", "scrib", `<b>CH 2 · APP</b><span id="appLab">—</span>`); sc.style.background = "var(--app)"; st.appendChild(sc);
  const sel = h("select"); st.appendChild(sel);
  let busy = 0, sig = "";
  sel.onfocus = () => busy = Date.now() + 60000;
  sel.onblur = () => { if (busy > Date.now() + 3000) busy = 0; };
  sel.onchange = () => { busy = Date.now() + 4000; send({appSource: sel.value}); };
  const stat = h("div", "stat", ""); st.appendChild(stat);
  controls.push({apply: s => {
    const a = s.app || {}; const ch = a.choices || [];
    const k = JSON.stringify(ch);
    if (k !== sig) { sig = k; sel.innerHTML = ""; ch.forEach(([id, label, playing]) => { const o = h("option"); o.value = id; o.textContent = (playing ? "▶ " : "") + label; sel.appendChild(o); }); }
    if (busy && a.source === sel.value) busy = 0;
    if (Date.now() > busy) sel.value = a.source;
    $("appLab").textContent = a.label || "—";
    stat.textContent = a.status ? a.status : (a.source !== "off" && !a.active ? (s.run === "running" ? "đang chờ…" : "bấm START") : "");
    st.style.opacity = a.source === "off" ? .7 : 1;
  }});
  const k = h("div", "knobs"); st.appendChild(k);
  knob(k, {label: "TRIM", path: "appChannel.trimDb", min: -20, max: 12, step: 0.5, def: 0, c: "var(--app)", fmt: fDb, bipolar: true, w: 38});
  st.appendChild(h("div", "cap opt", "EQ"));
  btn(st, "EQ", "var(--eq)", s => s.settings.appChannel.eq.enabled, toggle("appChannel.eq.enabled")).classList.add("opt");
  const ek = h("div", "knobs opt"); ek.style.flexWrap = "nowrap"; st.appendChild(ek);
  knob(ek, {label: "LO", path: "appChannel.eq.lowGainDb", min: -12, max: 12, step: 0.5, def: 0, c: "var(--eq)", fmt: v => (v > 0 ? "+" : "") + v.toFixed(0), bipolar: true, w: 28});
  knob(ek, {label: "MI", path: "appChannel.eq.midGainDb", min: -12, max: 12, step: 0.5, def: 0, c: "var(--eq)", fmt: v => (v > 0 ? "+" : "") + v.toFixed(0), bipolar: true, w: 28});
  knob(ek, {label: "HI", path: "appChannel.eq.highGainDb", min: -12, max: 12, step: 0.5, def: 0, c: "var(--eq)", fmt: v => (v > 0 ? "+" : "") + v.toFixed(0), bipolar: true, w: 28});
  btn(st, "MUTE", "#f33", s => s.app && s.app.muted, () => send({appMuted: !(S && S.app && S.app.muted)}));
  fader(st, {min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--app)", get: s => s.app ? s.app.faderDb : 0, set: v => send({appDb: v}),
    marks: [[10,"+10"],[0,"0"],[-10,"10"],[-20,"20"],[-40,"40"],[-90,"∞"]], meters: [() => [M[15] ?? -90, M[16] ?? -90]]});
}
// FX 1 DELAY
{
  const st = h("div", "strip fx"); st.dataset.layer = "fx"; bank.appendChild(st);
  const sc = h("div", "scrib", `<b>FX 1</b><span>DELAY</span>`); sc.style.background = "var(--dly)"; st.appendChild(sc);
  btn(st, "ON", "var(--dly)", s => s.settings.delay.enabled, toggle("delay.enabled"));
  const k = h("div", "knobs opt"); st.appendChild(k);
  knob(k, {label: "TIME", path: "delay.timeMs", min: 20, max: 1000, step: 5, def: 180, taper: logT(20, 1000), c: "var(--dly)", fmt: fMs, w: 36});
  knob(k, {label: "FDBK", path: "delay.feedbackPercent", min: 0, max: 90, step: 1, def: 20, c: "var(--dly)", fmt: fPct, w: 36});
  btn(st, "EDIT", "var(--dly)", null, () => selectPage("dly"));
  fader(st, {path: "delay.mixPercent", min: 0, max: 60, step: 1, def: 12, c: "var(--dly)", fmt: v => "MIX " + Math.round(v), unit: "%",
    marks: [[60,"60"],[40,"40"],[20,"20"],[0,"0"]]});
}
// FX 2 REVERB
{
  const st = h("div", "strip fx"); st.dataset.layer = "fx"; bank.appendChild(st);
  const sc = h("div", "scrib", `<b>FX 2</b><span>REVERB</span>`); sc.style.background = "var(--rev)"; st.appendChild(sc);
  btn(st, "ON", "var(--rev)", s => s.settings.reverb.enabled, toggle("reverb.enabled"));
  const name = h("div", "small opt", "—"); name.style.cssText = "text-align:center;font-size:9px;min-height:24px"; st.appendChild(name);
  controls.push({apply: s => { const p = (s.reverbPresets || []).find(x => x[0] === s.settings.reverb.preset); name.textContent = p ? p[1] : ""; }});
  btn(st, "EDIT", "var(--rev)", null, () => selectPage("rev"));
  fader(st, {path: "reverb.mixPercent", min: 0, max: 80, step: 1, def: 10, c: "var(--rev)", fmt: v => "MIX " + Math.round(v), unit: "%",
    marks: [[80,"80"],[60,"60"],[40,"40"],[20,"20"],[0,"0"]]});
}
// SUB
const subSet = (k, v) => send({sub: nest(k, v)});
const subGet = k => s => get(s.sub.settings, k);
{
  const st = h("div", "strip ap"); st.dataset.layer = "out"; bank.appendChild(st);
  const sc = h("div", "scrib", `<b>SUB</b><span id="subLab">—</span>`); sc.style.background = "var(--sub)"; st.appendChild(sc);
  const sel = h("select"); st.appendChild(sel);
  let busy = 0, sig = "";
  sel.onfocus = () => busy = Date.now() + 60000;
  sel.onblur = () => { if (busy > Date.now() + 3000) busy = 0; };
  sel.onchange = () => { busy = Date.now() + 4000; send({subDevice: sel.value}); };
  const stat = h("div", "stat", ""); st.appendChild(stat);
  controls.push({apply: s => {
    const u = s.sub || {}; const ch = u.choices || [];
    const k = JSON.stringify(ch);
    if (k !== sig) { sig = k; sel.innerHTML = ""; ch.forEach(([id, label]) => { const o = h("option"); o.value = id; o.textContent = label; sel.appendChild(o); }); }
    if (busy && u.device === sel.value) busy = 0;
    if (Date.now() > busy) sel.value = u.device;
    $("subLab").textContent = u.deviceName || "chưa chọn";
    stat.textContent = u.status || (u.device && !u.active ? (s.run === "running" ? "đang chờ…" : "bấm START") : "");
    st.style.opacity = u.settings && u.settings.enabled && u.active ? 1 : .75;
  }});
  btn(st, "ON", "var(--sub)", s => s.sub.settings.enabled, () => subSet("enabled", !(S && S.sub.settings.enabled)));
  const k = h("div", "knobs opt"); st.appendChild(k);
  knob(k, {label: "X-OVER", min: 40, max: 200, step: 1, def: 90, taper: logT(40, 200), c: "var(--sub)", fmt: v => Math.round(v) + "Hz", w: 38,
    get: subGet("crossoverHz"), set: v => subSet("crossoverHz", v)});
  const r = h("div", "btnrow"); st.appendChild(r);
  const pol = btn(r, "Ø 0°", "var(--sub)", s => s.sub.settings.invert, () => subSet("invert", !(S && S.sub.settings.invert)));
  controls.push({apply: s => pol.textContent = s.sub.settings.invert ? "Ø 180°" : "Ø 0°"});
  btn(st, "MUTE", "#f33", s => s.sub.settings.muted, () => subSet("muted", !(S && S.sub.settings.muted)));
  btn(st, "EDIT", "var(--sub)", null, () => selectPage("sub"));
  fader(st, {min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--sub)", get: subGet("levelDb"), set: v => subSet("levelDb", v),
    marks: [[10,"+10"],[0,"0"],[-10,"10"],[-20,"20"],[-40,"40"],[-90,"∞"]], meters: [() => [M[18] ?? -90, M[19] ?? -90]]});
}
// MAIN
{
  const st = h("div", "strip mn"); st.dataset.layer = "main"; bank.appendChild(st);
  const sc = h("div", "scrib", `<b>MAIN</b><span>LOA</span>`); sc.style.background = "var(--main)"; st.appendChild(sc);
  const mu = btn(st, "MUTE ALL", "#f33", s => s.muted, () => send({muted: !(S && S.muted)}));
  mu.style.padding = "12px 2px";
  controls.push({apply: s => mu.textContent = s.muted ? "MUTED ALL" : "MUTE ALL"});
  const outs = h("div", "btnrow"); st.appendChild(outs);
  btn(outs, "MAIN OUT", "#f33", s => s.mainOutMuted, () => send({mainOutMuted: !(S && S.mainOutMuted)})).style.fontSize = "8px";
  btn(outs, "SUB OUT", "#f33", s => s.sub && s.sub.settings.muted, () => subSet("muted", !(S && S.sub.settings.muted))).style.fontSize = "8px";
  const pn = btn(st, "PANIC", "#f33", null, () => send({action: "panic"})); pn.style.background = "#5a1a1f"; pn.style.color = "#fbb";
  const lb = h("div", "btnrow opt"); st.appendChild(lb);
  btn(lb, "EQ", "var(--main)", s => s.mainEQ && s.mainEQ.enabled && BAND_KEYS.some(k => !usesGain(s.mainEQ[k]) || s.mainEQ[k].gainDb !== 0), () => selectPage("meq")).style.fontSize = "9px";
  btn(lb, "LIM", "var(--main)", null, () => selectPage("main")).style.fontSize = "9px";
  fader(st, {min: -60, max: 0, step: 0.5, taper: MA_T, c: "var(--main)", get: s => s.masterDb, set: v => send({masterDb: v}),
    marks: [[0,"0"],[-10,"10"],[-20,"20"],[-30,"30"],[-40,"40"],[-60,"60"]], meters: [() => [M[2] ?? -90, M[3] ?? -90], () => [M[2] ?? -90, M[3] ?? -90]]});
}

// ---------- layers (phones) ----------
const LAYERS = [["ch", "KÊNH"], ["fx", "FX"], ["out", "SUB"], ["all", "TẤT CẢ"]];
let layer = localStorage.getItem("livemic.layer") || "ch";
const layerBtns = LAYERS.map(([id, label]) => { const b = btn($("layers"), label, "#fff", null, () => { layer = id; localStorage.setItem("livemic.layer", id); applyLayout(); }); return [id, b]; });
function applyLayout() {
  // Portrait phones: one layer of strips at a time + MAIN pinned (like a console's fader bank keys).
  const narrow = window.innerWidth < 700;
  document.body.classList.toggle("narrow", narrow);
  [...bank.children].forEach(st => {
    const l = st.dataset.layer;
    st.style.display = !narrow || layer === "all" || l === "main" || l === layer ? "" : "none";
  });
  layerBtns.forEach(([id, b]) => b.classList.toggle("lit", id === layer));
  drawChEQ && drawChEQ(); drawMainEQ && drawMainEQ();
}
window.addEventListener("resize", applyLayout);
window.addEventListener("orientationchange", () => setTimeout(applyLayout, 200));

// ---------- pages ----------
let drawChEQ = null, drawMainEQ = null;
addPage("eq", "EQ", "var(--eq)", "eq.enabled", "CH 1 · PEQ 4 band (kiểu Yamaha) — kéo điểm trên đồ thị; nét đứt gồm cả HPF", (el, c) => {
  drawChEQ = peqEditor(el, c, s => s.settings.eq, v => send({settings: {eq: v}}),
    s => s.settings.highPass.enabled ? [biq("hp", s.settings.highPass.frequency, 0, 0.5411961, 48000), biq("hp", s.settings.highPass.frequency, 0, 1.3065630, 48000)] : []);
}, () => drawChEQ && drawChEQ());
addPage("meq", "MAIN EQ", "var(--main)", null, "PEQ 4 band trên tổng mix (mic + app), trước limiter — cấp cho loa chính và sub", (el, c) => {
  const top = h("div", "btnrow"); el.appendChild(top);
  btn(top, "MAIN EQ ON", c, s => s.mainEQ.enabled, () => send({mainEQ: {enabled: !(S && S.mainEQ.enabled)}}));
  drawMainEQ = peqEditor(el, c, s => s.mainEQ, v => send({mainEQ: v}), null);
}, () => drawMainEQ && drawMainEQ());
addPage("comp", "COMP", "var(--comp)", "compressor.enabled", "Compressor chính (sau EQ)", (el, c) => {
  grBar(el, "GR", 5, c);
  const d = pk(el);
  knob(d, {label: "THRESH", path: "compressor.thresholdDb", min: -40, max: 0, step: 0.5, def: -24, c, fmt: v => v.toFixed(1)});
  knob(d, {label: "RATIO", path: "compressor.ratio", min: 1, max: 20, step: 0.1, def: 3, taper: logT(1, 20), c, fmt: v => v.toFixed(1) + ":1"});
  knob(d, {label: "KNEE", path: "compressor.kneeDb", min: 0, max: 18, step: 0.5, def: 6, c, fmt: v => v.toFixed(1)});
  knob(d, {label: "ATTACK", path: "compressor.attackMs", min: 1, max: 100, step: 0.5, def: 10, taper: logT(1, 100), c, fmt: v => v.toFixed(1)});
  knob(d, {label: "RELEASE", path: "compressor.releaseMs", min: 20, max: 1000, step: 5, def: 150, taper: logT(20, 1000), c, fmt: fMs});
  knob(d, {label: "MAKEUP", path: "compressor.makeupGainDb", min: 0, max: 20, step: 0.5, def: 3, c, fmt: fDb});
});
addPage("pre", "PRE COMP", "var(--pre)", "preampComp.enabled", "Nén một núm ngay sau preamp", (el, c) => {
  grBar(el, "GR", 4, c);
  const d = pk(el);
  knob(d, {label: "COMP", path: "preampComp.amountPercent", min: 0, max: 100, step: 1, def: 40, c, fmt: fPct, w: 70});
  knob(d, {label: "OUTPUT", path: "preampComp.outputDb", min: -12, max: 12, step: 0.5, def: 0, c, fmt: fDb, bipolar: true, w: 52});
  const r = h("div", "btnrow"); el.appendChild(r);
  btn(r, "OPTO (êm)", c, s => !s.settings.preampComp.fast, () => setting("preampComp.fast", false));
  btn(r, "FAST (bắt đỉnh)", c, s => s.settings.preampComp.fast, () => setting("preampComp.fast", true));
});
addPage("gate", "GATE", "var(--gate)", "gate.enabled", "Đóng tiếng ồn nền khi không nói/hát", (el, c) => {
  const ml = h("div", "ml", "<span>MỨC MIC vs NGƯỠNG</span><span></span>"), bar = h("div", "bar l"); bar.style.setProperty("--c", c);
  const i = h("i"), b = h("b"); bar.append(i, b); el.append(ml, bar);
  ticks.push(() => { if (!S) return; i.style.width = clamp(((M[0] ?? -90) + 80) / 80 * 100, 0, 100) + "%"; b.style.left = clamp((S.settings.gate.thresholdDb + 80) / 80 * 100, 0, 100) + "%"; ml.lastChild.textContent = M[6] ? "MỞ" : "ĐÓNG"; });
  const d = pk(el);
  knob(d, {label: "THRESH", path: "gate.thresholdDb", min: -80, max: -20, step: 0.5, def: -55, c, fmt: v => v.toFixed(1)});
  knob(d, {label: "RANGE", path: "gate.rangeDb", min: -60, max: -6, step: 1, def: -30, c, fmt: v => v.toFixed(0)});
  knob(d, {label: "RELEASE", path: "gate.releaseMs", min: 50, max: 1000, step: 5, def: 200, taper: logT(50, 1000), c, fmt: fMs});
});
addPage("hpf", "HPF", "var(--hpf)", "highPass.enabled", "24 dB/oct — cắt ù, rung bàn, gió", (el, c) => {
  const d = pk(el);
  knob(d, {label: "FREQ", path: "highPass.frequency", min: 60, max: 200, step: 1, def: 100, taper: logT(60, 200), c, fmt: v => Math.round(v) + "Hz", w: 64});
});
addPage("fb", "CHỐNG HÚ", "var(--fb)", "feedback.enabled", "Tự phát hiện và cắt tần số hú", (el, c) => {
  const big = h("div", "big", "0+0"); el.appendChild(big);
  const sm = h("div", "small", "notch cố định + notch động"); sm.style.textAlign = "center"; el.appendChild(sm);
  ticks.push(() => big.textContent = (M[13] || 0) + "+" + (M[14] || 0));
  const r = h("div", "btnrow"); r.style.marginTop = "12px"; el.appendChild(r);
  const learn = btn(r, "RING OUT", c, s => s.learning, () => send({action: S && S.learning ? "stopLearn" : "learn"}));
  learn.style.padding = "14px 2px";
  controls.push({apply: s => learn.textContent = s.learning ? "DỪNG HỌC" : "RING OUT (học hú)"});
  btn(r, "XOÁ NOTCH ĐỘNG", c, null, () => send({action: "resetNotches"}));
  const n = h("div", "small", "Ring out: tăng MASTER từ từ tới khi bắt đầu hú — máy tự đặt notch. Xong bấm DỪNG HỌC."); n.style.marginTop = "10px"; el.appendChild(n);
});
addPage("tune", "TUNE", "var(--tune)", "autotune.enabled", "", (el, c) => {
  const big = h("div", "big", "—"); el.appendChild(big);
  const ml = h("div", "ml", "<span>−50¢</span><span id='cents'>0¢</span><span>+50¢</span>"), bar = h("div", "bar l"); bar.style.setProperty("--c", c);
  const b = h("b"); bar.appendChild(b); el.append(ml, bar);
  ticks.push(() => { const on = S && S.settings.autotune.enabled && M[7] > 0; big.textContent = on ? noteName(M[8]) : "—"; const ct = on ? M[9] : 0; b.style.left = clamp(50 + ct, 0, 100) + "%"; $("cents").textContent = (ct > 0 ? "+" : "") + Math.round(ct) + "¢"; });
  const g = h("div", "grid"); g.style.gridTemplateColumns = "repeat(auto-fill,minmax(44px,1fr))"; el.appendChild(g);
  NOTE.forEach((n, i) => btn(g, n, c, s => s.settings.autotune.key === i, () => setting("autotune.key", i)));
  const sg = h("div", "grid"); sg.style.gridTemplateColumns = "repeat(auto-fill,minmax(110px,1fr))"; el.appendChild(sg);
  const scaleBtns = {};
  controls.push({apply: s => {
    if (!Object.keys(scaleBtns).length) (s.scales || []).forEach(([id, label]) => scaleBtns[id] = btn(sg, label, c, s2 => s2.settings.autotune.scale === id, () => setting("autotune.scale", id)));
    Object.entries(scaleBtns).forEach(([id, b2]) => b2.classList.toggle("lit", s.settings.autotune.scale === id));
  }});
  const d = pk(el);
  knob(d, {label: "RETUNE", path: "autotune.retuneMs", min: 0, max: 400, step: 1, def: 40, c, fmt: fMs});
  knob(d, {label: "AMOUNT", path: "autotune.amountPercent", min: 0, max: 100, step: 1, def: 100, c, fmt: fPct});
  knob(d, {label: "MIX", path: "autotune.mixPercent", min: 0, max: 100, step: 1, def: 100, c, fmt: fPct});
  const r = h("div", "btnrow"); el.appendChild(r);
  btn(r, "THƯỜNG", c, s => !s.settings.autotune.hardTune, () => setting("autotune.hardTune", false));
  btn(r, "HARD TUNE (rap)", c, s => s.settings.autotune.hardTune, () => setting("autotune.hardTune", true));
});
addPage("dly", "DELAY", "var(--dly)", "delay.enabled", "FX 1", (el, c) => {
  const d = pk(el);
  knob(d, {label: "TIME", path: "delay.timeMs", min: 20, max: 1000, step: 5, def: 180, taper: logT(20, 1000), c, fmt: fMs, w: 56});
  knob(d, {label: "FEEDBACK", path: "delay.feedbackPercent", min: 0, max: 90, step: 1, def: 20, c, fmt: fPct, w: 56});
  knob(d, {label: "LOW-PASS", path: "delay.lowPassCutoff", min: 1000, max: 15000, step: 100, def: 6000, taper: logT(1000, 15000), c, fmt: fHz, w: 56});
  knob(d, {label: "MIX", path: "delay.mixPercent", min: 0, max: 60, step: 1, def: 12, c, fmt: fPct, w: 56});
  const g = h("div", "grid"); el.appendChild(g);
  [[80, "Slap 80"], [180, "180"], [250, "250"], [375, "375"], [500, "500"]].forEach(([ms, l]) => btn(g, l, c, s => Math.round(s.settings.delay.timeMs) === ms, () => setting("delay.timeMs", ms)));
});
addPage("rev", "REVERB", "var(--rev)", "reverb.enabled", "FX 2", (el, c) => {
  const g = h("div", "grid"); g.style.gridTemplateColumns = "repeat(auto-fill,minmax(96px,1fr))"; el.appendChild(g);
  const btns = {};
  controls.push({apply: s => {
    if (!Object.keys(btns).length) (s.reverbPresets || []).forEach(([id, label]) => btns[id] = btn(g, label, c, null, () => setting("reverb.preset", id)));
    Object.entries(btns).forEach(([id, b]) => b.classList.toggle("lit", s.settings.reverb.preset === id));
  }});
  const d = pk(el);
  knob(d, {label: "MIX", path: "reverb.mixPercent", min: 0, max: 80, step: 1, def: 10, c, fmt: fPct, w: 60});
});
addPage("sub", "SUB", "var(--sub)", null, "Sub out — lấy từ mix sau MASTER (mono)", (el, c) => {
  const top = h("div", "btnrow"); el.appendChild(top);
  btn(top, "SUB ON", c, s => s.sub.settings.enabled, () => subSet("enabled", !(S && S.sub.settings.enabled)));
  btn(top, "HPF LOA CHÍNH", "var(--main)", s => s.sub.settings.mainHighPass, () => subSet("mainHighPass", !(S && S.sub.settings.mainHighPass)));
  btn(top, "SUBSONIC", c, s => s.sub.settings.subsonicOn, () => subSet("subsonicOn", !(S && S.sub.settings.subsonicOn)));
  const pb = btn(top, "Ø 0°", c, s => s.sub.settings.invert, () => subSet("invert", !(S && S.sub.settings.invert)));
  controls.push({apply: s => pb.textContent = s.sub.settings.invert ? "Ø 180°" : "Ø 0°"});
  const d = pk(el);
  const K = (label, key, min, max, step, def, extra) => knob(d, Object.assign({label, min, max, step, def, c, get: subGet(key), set: v => subSet(key, v)}, extra || {}));
  K("X-OVER", "crossoverHz", 40, 200, 1, 90, {taper: logT(40, 200), fmt: v => Math.round(v) + "Hz", w: 56});
  K("SUBSONIC", "subsonicHz", 15, 60, 1, 30, {fmt: v => Math.round(v) + "Hz"});
  K("DELAY", "delayMs", 0, 20, 0.1, 0, {fmt: v => v.toFixed(1) + "ms"});
  K("LEVEL", "levelDb", -30, 10, 0.5, 0, {fmt: fDb, bipolar: true});
  const d2 = pk(el);
  const E = (label, key, min, max, step, def, extra) => knob(d2, Object.assign({label, min, max, step, def, c: "var(--eq)", get: subGet(key), set: v => subSet(key, v)}, extra || {}));
  E("EQ1 F", "eq1.frequency", 20, 200, 1, 50, {taper: logT(20, 200), fmt: v => Math.round(v) + "Hz"});
  E("EQ1 G", "eq1.gainDb", -12, 12, 0.5, 0, {fmt: fDb, bipolar: true});
  E("EQ1 Q", "eq1.q", 0.5, 8, 0.1, 1.4, {taper: logT(0.5, 8), fmt: v => v.toFixed(1)});
  E("EQ2 F", "eq2.frequency", 20, 200, 1, 80, {taper: logT(20, 200), fmt: v => Math.round(v) + "Hz"});
  E("EQ2 G", "eq2.gainDb", -12, 12, 0.5, 0, {fmt: fDb, bipolar: true});
  E("EQ2 Q", "eq2.q", 0.5, 8, 0.1, 1.4, {taper: logT(0.5, 8), fmt: v => v.toFixed(1)});
  const n = h("div", "small", "Căn pha: đứng ở vị trí khán giả, đổi Ø và chỉnh DELAY tới khi vùng tần số cắt nghe dày nhất."); el.appendChild(n);
});
addPage("main", "MAIN", "var(--main)", null, "Limiter luôn bật — bảo vệ loa", (el, c) => {
  const d = pk(el);
  knob(d, {label: "ATTACK", path: "limiter.attackMs", min: 1, max: 30, step: 0.5, def: 1, taper: logT(1, 30), c, fmt: v => v.toFixed(1) + "ms", w: 56});
  knob(d, {label: "RELEASE", path: "limiter.releaseMs", min: 1, max: 60, step: 1, def: 25, c, fmt: fMs, w: 56});
  const info = h("div", "small"); info.style.textAlign = "center"; el.appendChild(info);
  controls.push({apply: s => info.textContent = s.input + " → " + s.output + (s.latencyMs ? " · trễ " + s.latencyMs.toFixed(1) + " ms" : "")});
});
addPage("scene", "SCENE", "#ffffff", null, "Chạm để nạp. Fader, MUTE, MASTER không đổi khi nạp.", (el) => {
  const g = h("div", "grid"); g.style.gridTemplateColumns = "repeat(auto-fill,minmax(120px,1fr))"; el.appendChild(g);
  const mod = h("div", "small", ""); el.appendChild(mod);
  let sig = "", btns = {};
  controls.push({apply: s => {
    const k = JSON.stringify(s.presets);
    if (k !== sig) { sig = k; g.innerHTML = ""; btns = {}; s.presets.forEach(n => btns[n] = btn(g, n, "#fff", null, () => send({preset: n}))); }
    Object.entries(btns).forEach(([n, b]) => b.classList.toggle("lit", s.preset === n));
    mod.textContent = s.modified ? "Đang khác preset “" + s.preset + "” (đã chỉnh)" : "";
  }});
});

// ---------- EQ graph (RBJ biquads, same formulas as the Mac app) ----------
function biq(type, f0, g, q, sr) {
  const A = Math.pow(10, g / 40), w0 = 2 * Math.PI * f0 / sr, c = Math.cos(w0), s = Math.sin(w0);
  if (type === "peak") { const al = s / (2 * q); return [1 + al * A, -2 * c, 1 - al * A, 1 + al / A, -2 * c, 1 - al / A]; }
  if (type === "hp") { const al = s / (2 * q); return [(1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + al, -2 * c, 1 - al]; }
  if (type === "lp") { const al = s / (2 * q); return [(1 - c) / 2, 1 - c, (1 - c) / 2, 1 + al, -2 * c, 1 - al]; }
  const al = s / 2 * Math.SQRT2, sa = 2 * Math.sqrt(A) * al;
  if (type === "hs") return [A * ((A + 1) + (A - 1) * c + sa), -2 * A * ((A - 1) + (A + 1) * c), A * ((A + 1) + (A - 1) * c - sa), (A + 1) - (A - 1) * c + sa, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - sa];
  return [A * ((A + 1) - (A - 1) * c + sa), 2 * A * ((A - 1) - (A + 1) * c), A * ((A + 1) - (A - 1) * c - sa), (A + 1) + (A - 1) * c + sa, -2 * ((A - 1) + (A + 1) * c), (A + 1) + (A - 1) * c - sa];
}
function magDb([b0, b1, b2, a0, a1, a2], f, sr) {
  const w = 2 * Math.PI * f / sr, c1 = Math.cos(w), s1 = Math.sin(w), c2 = Math.cos(2 * w), s2 = Math.sin(2 * w);
  const nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2), dr = a0 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2);
  return 10 * Math.log10(Math.max(1e-30, (nr * nr + ni * ni) / Math.max(1e-30, dr * dr + di * di)));
}
function drawPEQ(cv, e, color, extraList) {
  if (!cv || !cv.clientWidth) return;
  const W = cv.clientWidth, H = cv.clientHeight, dpr = window.devicePixelRatio || 1;
  cv.width = W * dpr; cv.height = H * dpr;
  const g = cv.getContext("2d"); g.setTransform(dpr, 0, 0, dpr, 0, 0);
  const sr = 48000, R = 18, fx = f => Math.log(f / 20) / Math.log(1000) * W, fy = db => H / 2 - db / R * (H / 2 - 6);
  g.strokeStyle = "#ffffff12"; g.fillStyle = "#ffffff55"; g.font = "9px ui-monospace,Menlo,monospace";
  [50, 100, 200, 500, 1000, 2000, 5000, 10000].forEach(f => { g.beginPath(); g.moveTo(fx(f), 0); g.lineTo(fx(f), H); g.stroke(); g.fillText(fHz(f), fx(f) + 2, H - 3); });
  [-18, -12, -6, 0, 6, 12, 18].forEach(d => { g.beginPath(); g.moveTo(0, fy(d)); g.lineTo(W, fy(d)); g.stroke(); });
  const col = color.startsWith("var(") ? getComputedStyle(document.documentElement).getPropertyValue(color.slice(4, -1)).trim() : color;
  const bands = e.enabled ? BAND_KEYS.map(k => bandBiquad(e[k], sr)) : [];
  const curve = (list, style, dash) => {
    g.beginPath(); g.setLineDash(dash || []); g.strokeStyle = style; g.lineWidth = 2;
    for (let x = 0; x <= W; x += 2) { const f = 20 * Math.pow(1000, x / W); const db = list.reduce((a, k) => a + magDb(k, f, sr), 0); const y = fy(clamp(db, -R - 2, R + 2)); x ? g.lineTo(x, y) : g.moveTo(x, y); }
    g.stroke(); g.setLineDash([]);
  };
  if (extraList && extraList.length) curve(bands.concat(extraList), "#ffffff70", [4, 4]);
  curve(bands, col);
  ["L", "LM", "HM", "H"].forEach((l, i) => {
    const b = e[BAND_KEYS[i]], x = fx(b.frequency), y = fy(usesGain(b) ? b.gainDb : 0);
    g.globalAlpha = e.enabled ? 1 : .5; g.fillStyle = col; g.beginPath(); g.arc(x, y, 10, 0, 7); g.fill();
    g.globalAlpha = 1; g.fillStyle = "#000"; g.font = "bold 9px sans-serif"; g.textAlign = "center"; g.fillText(l, x, y + 3); g.textAlign = "start";
  });
}

// ---------- state & meters ----------
let REV = -1, BOOT = "";
let runPending = null;   // {from: run state when tapped, until: ms}
$("topMute").onclick = () => send({muted: !(S && S.muted)});
controls.push({apply: s => { $("topMute").classList.toggle("lit", s.muted); $("topMute").textContent = s.muted ? "MUTED" : "MUTE"; }});
$("run").onclick = () => {
  if (!S || (runPending && Date.now() < runPending.until)) return;
  const stopping = S.run === "running" || S.run === "starting";
  runPending = {from: S.run, until: Date.now() + 10000};
  $("run").textContent = "…";
  send({action: stopping ? "stop" : "start"});
};
function applyState(s) {
  if (s.boot !== BOOT) { BOOT = s.boot; REV = -1; }   // app restarted: counter starts over
  if (s.rev < REV) return;                           // older than what we already show
  REV = s.rev;
  if (runPending && s.run !== runPending.from) runPending = null;
  S = s;
  controls.forEach(c => c.apply(s));
  const running = s.run === "running", busy = s.run === "starting";
  if (runPending && Date.now() > runPending.until) runPending = null;
  $("run").textContent = runPending ? "…" : busy ? "ĐANG BẬT…" : running ? "STOP" : "START";
  $("run").classList.toggle("stop", running || busy);
  $("stLab").textContent = {running: "ĐANG CHẠY", starting: "ĐANG KHỞI ĐỘNG", stopped: "ĐÃ DỪNG", failed: "LỖI"}[s.run] + (s.muted ? " · MUTED" : "");
  $("status").textContent = s.run === "failed" ? (s.runError || "") : (s.preset + (s.modified ? " *" : ""));
  $("dot").className = "sdot " + (running ? "on" : s.run === "failed" ? "err" : "warn");
  $("lat").textContent = s.latencyMs ? s.latencyMs.toFixed(1) + " ms" : "—";
  $("chDev").textContent = s.input;
  rowReadouts.forEach(f => f());
}
function meters(m) {
  M = m;
  const cpu = m[10] || 0, cpk = m[21] ?? cpu;
  $("cpu").textContent = cpu.toFixed(cpu < 10 ? 1 : 0) + "%";
  $("cpu").style.color = cpu > 70 ? "#f55" : cpu > 50 ? "#fc3" : "";
  $("cpuFill").style.width = clamp(cpu, 0, 100) + "%";
  $("cpuPk").style.left = "calc(" + clamp(cpk, 0, 100) + "% - 1px)";
  $("inPk").textContent = m[0] <= -89 ? "−∞" : m[0].toFixed(1);
  $("clipLed").classList.toggle("on", !!m[11]);
  rowReadouts.forEach(f => f());
}
// Meters animate at display rate from the last frame received (~15 Hz).
(function frame() { ticks.forEach(f => f()); requestAnimationFrame(frame); })();
window.addEventListener("resize", () => { drawChEQ && drawChEQ(); drawMainEQ && drawMainEQ(); });

// ---------- connection ----------
let lastMsg = 0;
function connect() {
  if (es) es.close();
  es = new EventSource("/api/events?pin=" + encodeURIComponent(PIN));
  es.addEventListener("s", e => { lastMsg = Date.now(); $("off").classList.remove("show"); applyState(JSON.parse(e.data)); });
  es.addEventListener("m", e => { lastMsg = Date.now(); $("off").classList.remove("show"); meters(JSON.parse(e.data)); });
  es.addEventListener("auth", () => { es.close(); showLogin("PIN đã đổi trên máy Mac"); });
  es.onerror = () => { $("dot").className = "sdot err"; $("off").classList.add("show"); };
}
// A stream that went quiet (phone slept, Wi-Fi roamed) is reopened.
setInterval(() => { if (es && PIN && Date.now() - lastMsg > 4000) { $("off").classList.add("show"); checkPin(true); } }, 2000);
document.addEventListener("visibilitychange", () => { if (!document.hidden && PIN) checkPin(true); });

function showLogin(msg) { if (es) { es.close(); es = null; } $("loginMsg").textContent = msg || ""; $("login").classList.add("show"); $("pin").value = ""; setTimeout(() => $("pin").focus(), 50); }
async function checkPin(silent) {
  try {
    const r = await fetch("/api/auth?pin=" + encodeURIComponent(PIN));
    if (r.status === 204) { $("login").classList.remove("show"); lastMsg = Date.now(); connect(); return; }
    showLogin(r.status === 429 ? await r.text() : (silent && !PIN ? "" : "Sai PIN"));
  } catch (e) { $("off").classList.add("show"); }
}
$("pinOk").onclick = () => { PIN = $("pin").value.trim(); localStorage.setItem("livemic.pin", PIN); checkPin(false); };
$("pin").addEventListener("keydown", e => { if (e.key === "Enter") $("pinOk").click(); });

// Knob face gradient (shared).
document.body.insertAdjacentHTML("beforeend", `<svg width="0" height="0" style="position:absolute"><defs><radialGradient id="kg" cx="40%" cy="30%" r="80%"><stop offset="0" stop-color="#5a6068"/><stop offset=".6" stop-color="#2a2e33"/><stop offset="1" stop-color="#15171a"/></radialGradient></defs></svg>`);

selectPage(PAGES.some(p => p.id === page) ? page : "eq");
applyLayout();
if (PIN) checkPin(true); else showLogin("");
</script>
</body>
</html>
"""#
}
