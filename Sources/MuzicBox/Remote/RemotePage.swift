// The browser remote: one self-contained page (no external files, works offline on the LAN),
// styled like a digital mixing console — 8 swipeable channel strips with faders, LED meters, and
// sheets (channel, FX, SUB, MAIN, SCENE) that slide up from the bottom. Phone first.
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
<meta name="theme-color" content="#0F0F10">
<title>MuzicBox Console</title>
<style>
:root{
 /* Console theme tokens (docs/design/ui-redesign.md). */
 --bg:#0F0F10;--s1:#1B1B1C;--s2:#242425;--s3:#2F2F31;--s4:#3F3F42;--well:#050505;--edge:#000;
 --t1:#EAE7E0;--t2:#B0ACA3;--t3:#9C9890;--dis:#5E5B56;--ink:#151515;
 --lcd:#F5A623;--lcdbg:#150E03;
 --in:#E8C547;--app:#D77BBE;--flt:#4FB7C4;--dyn:#E8893A;--fb:#D9D5CC;--tune:#A98BE8;--eq:#5FBF6A;
 --mon:#5B9BE6;--sub:#A9C24F;--fx:#3FC1A8;--main:#E6E3DC;
 --mute:#E8382C;--solo:#F2C230;--warn:#F28C28;--ok:#39C25A;--amb:#F0B429;
 /* Names used by the page script, mapped onto the tokens. */
 --panel:var(--s1);--panel2:var(--s2);--screen:var(--well);--lab:var(--t3);--val:var(--t1);
 --input:var(--in);--hpf:var(--flt);--gate:var(--flt);--pre:var(--dyn);--comp:var(--dyn);--dly:var(--fx);--rev:var(--fx);
 --mono:ui-monospace,"SF Mono",Menlo,Consolas,monospace;
 --cond:"SF Pro Display","SF Compact Display",-apple-system,"Roboto Condensed","Arial Narrow",system-ui,sans-serif;
}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent;-webkit-user-select:none;user-select:none;-webkit-touch-callout:none}
html{touch-action:manipulation;-webkit-text-size-adjust:100%}
html,body{margin:0;background:var(--bg);color:var(--val);font:13px/1.25 -apple-system,system-ui,Roboto,sans-serif}
body{padding:calc(6px + env(safe-area-inset-top)) calc(6px + env(safe-area-inset-right)) calc(16px + env(safe-area-inset-bottom)) calc(6px + env(safe-area-inset-left))}
button{font:inherit;color:inherit;border:0;cursor:pointer;touch-action:manipulation}

/* ---------- top bar ---------- */
.top{display:flex;align-items:center;gap:8px;background:var(--s1);border:1px solid var(--edge);box-shadow:inset 0 1px #ffffff0d;border-radius:3px;padding:5px 8px;margin-bottom:6px;position:sticky;top:0;z-index:5}
.logo{font:700 15px var(--cond);color:var(--t1);letter-spacing:2px}
.ind{display:flex;flex-direction:column;line-height:1.05;min-width:0}
.ind b{font:600 9px var(--cond);color:var(--lab);letter-spacing:1px;text-transform:uppercase}
.ind span{font:500 11px var(--mono);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.grow{flex:1;min-width:0}
.run{font:700 13px var(--cond);letter-spacing:1.2px;padding:8px 10px;min-height:44px;border-radius:3px;min-width:70px;background:var(--ok);color:var(--ink);border:1px solid var(--edge);box-shadow:inset 0 1px #ffffff55}
.run.stop{background:var(--s1);color:var(--t2);box-shadow:inset 0 0 0 1px var(--s4)}
.cpuvu{display:flex;flex-direction:column;gap:1px;flex:none;width:52px}
.cpuvu b{font:600 9px var(--cond);color:var(--lab);letter-spacing:1px}
.cpuvu span{font:500 9px var(--mono);line-height:1}
.cbar{position:relative;height:6px;border-radius:1px;background:var(--well);border:1px solid var(--edge);overflow:hidden}
.cbar i{position:absolute;left:0;top:0;bottom:0;width:0;background:linear-gradient(90deg,var(--ok) 0,var(--ok) 50%,var(--amb) 70%,var(--mute) 90%);background-size:52px 100%;transition:width .12s linear;
 -webkit-mask:repeating-linear-gradient(90deg,#000 0 4px,transparent 4px 5px);mask:repeating-linear-gradient(90deg,#000 0 4px,transparent 4px 5px)}
.cbar em{position:absolute;top:0;bottom:0;width:2px;left:0;background:var(--t1)}
.sdot{width:9px;height:9px;border-radius:50%;background:var(--s4);flex:none;border:1px solid var(--edge)}
.sdot.on{background:var(--ok);box-shadow:0 0 4px var(--ok)}.sdot.warn{background:var(--warn);box-shadow:0 0 4px var(--warn)}.sdot.err{background:var(--mute);box-shadow:0 0 4px var(--mute)}
@media(max-width:560px){.ind.opt{display:none}}
@media(max-width:440px){.logo{display:none}.top{gap:5px;padding:5px 6px}.run{min-width:58px;padding:8px 6px}.cpuvu{width:40px}}

/* ---------- desk: 8 swipeable channel strips + masters; MAIN pinned on the right ---------- */
.desk{display:flex;gap:4px;align-items:stretch;
 height:calc(100vh - 58px - env(safe-area-inset-top) - env(safe-area-inset-bottom));
 height:calc(100dvh - 58px - env(safe-area-inset-top) - env(safe-area-inset-bottom));min-height:440px}
.bank{display:flex;gap:4px;flex:1;min-width:0;overflow-x:auto;overflow-y:hidden;scroll-snap-type:x proximity;scrollbar-width:none;-webkit-overflow-scrolling:touch}
.bank::-webkit-scrollbar{display:none}
.bank>.strip{scroll-snap-align:start}
.pinned{display:flex;gap:4px;flex:none}
.strip.ch{width:clamp(78px,23vw,112px)}
.strip.ch .scrib{cursor:pointer}
.strip.ch select{font-size:10px}
.mini{display:flex;gap:2px;justify-content:center;flex-wrap:wrap}
.mini i{font:700 9px var(--cond);font-style:normal;padding:2px 3px;border-radius:2px;background:var(--s3);color:var(--t3);letter-spacing:.5px;border:1px solid var(--edge)}
.mini i.on{background:var(--c);color:var(--ink)}
/* Phones in landscape (short screen): compact strips that fit the height. */
@media (max-height:500px) and (orientation:landscape){
  .opt{display:none!important}
  .top{position:static;margin-bottom:4px;padding:3px 8px}
  .desk{height:calc(100vh - 46px - env(safe-area-inset-top) - env(safe-area-inset-bottom));
        height:calc(100dvh - 46px - env(safe-area-inset-top) - env(safe-area-inset-bottom));min-height:0}
  .strip{padding:4px 4px 6px;gap:4px}
  .fwrap{min-height:90px}
  .btn{padding:6px 2px}
  .scrib{padding:2px}
  .scrib span{display:none}
}
/* iOS zooms into a focused <select> whose text is under 16 px. */
@supports (-webkit-touch-callout:none){.strip select,.panel select{font-size:16px;padding:3px 2px}}
.strip{background:var(--s1);border:1px solid var(--edge);box-shadow:inset 0 1px #ffffff0d;border-radius:3px;padding:6px 5px 8px;display:flex;flex-direction:column;gap:5px;flex:none}
.strip.ap{width:96px}.strip.mn{width:96px}
.strip select{font:500 10px var(--mono);color:var(--t1);background:var(--well);border:1px solid var(--edge);border-radius:2px;padding:5px 2px;width:100%}
.stat{font:600 9px var(--cond);letter-spacing:.5px;color:var(--warn);text-align:center;min-height:10px}
.scrib{border-radius:2px;padding:4px 3px;text-align:center;color:var(--ink);border:1px solid var(--edge);box-shadow:inset 0 1px #ffffff59}
.scrib b{display:block;font:700 13px var(--cond);letter-spacing:1px;text-transform:uppercase}
.scrib span{display:block;font:600 9px var(--cond);letter-spacing:.3px;opacity:.75;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;text-transform:uppercase}
.cap{font:600 9px var(--cond);color:var(--lab);letter-spacing:1px;text-align:center;border-top:1px solid var(--edge);box-shadow:inset 0 1px #ffffff0a;padding-top:4px;text-transform:uppercase}
/* MON master: the bus colour (the script hands it the filter colour). */
.strip.ap:has(#monLab) .scrib{background:var(--mon)!important}
.strip.ap:has(#monLab) .fader{--c:var(--mon)!important}

/* keys */
.btn{background:linear-gradient(#3C3C3F,#2B2B2D);border:1px solid var(--edge);border-radius:3px;padding:7px 2px;font:700 11px var(--cond);letter-spacing:.8px;box-shadow:inset 0 1px #ffffff1f;color:var(--t2);text-align:center;text-transform:uppercase}
.btn.lit{background:var(--c,var(--mute));color:var(--ink);box-shadow:inset 0 1px #ffffff59}
.btn:active{transform:translateY(1px)}
.btnrow{display:flex;gap:4px}.btnrow .btn{flex:1}
/* Status colours: red = mute, yellow = solo; scenes light in the LCD amber. Only lit MUTE/SOLO glow. */
.btn[style*="#f33"]{--c:var(--mute)!important}
.btn[style*="#fc3"]{--c:var(--solo)!important}
.btn[style*="#fff"]{--c:var(--lcd)!important}
.btn.lit[style*="#f33"],.btn.lit[style*="#fc3"]{box-shadow:inset 0 1px #ffffff59,0 0 6px var(--c)}

/* processing rows */
.rows{display:flex;flex-direction:column;gap:3px}
.prow{display:flex;align-items:center;gap:4px;background:var(--well);border-radius:2px;padding:2px 3px 2px 2px;border:1px solid var(--edge)}
.prow.sel{border-color:var(--c);background:var(--s3)}
.led{width:16px;height:16px;border-radius:50%;background:var(--well);flex:none;padding:0;border:1px solid var(--s4)}
.led.on{background:var(--c);border-color:#ffffff59}
.prow .nm{flex:1;font:700 11px var(--cond);letter-spacing:.8px;padding:4px 0;color:var(--t2);white-space:nowrap}
.prow .ro{font:10px var(--mono);color:var(--t2);white-space:nowrap}
.prow.off .nm{color:var(--dis)}

/* knobs */
.knobs{display:flex;justify-content:space-around;gap:2px;flex-wrap:wrap}
.knob{display:flex;flex-direction:column;align-items:center;width:calc(var(--w,44px) * var(--ks,1));touch-action:none;cursor:ns-resize}
.knob svg{width:calc(var(--w,44px) * var(--ks,1));height:calc(var(--w,44px) * var(--ks,1));overflow:visible}
.knob .arc{filter:none!important}
/* Phones: bigger knobs (fingers, not a mouse). */
.narrow .knob{--ks:1.4}
.narrow .knob .kl{font-size:10px}.narrow .knob .kv{font-size:10px}
.narrow .pknobs .knob{--ks:1.45}
.narrow .strip.ap .knobs[style*="nowrap"] .knob{--ks:1.3}
@media (max-height:500px) and (orientation:landscape){.knob{--ks:1.25}}
.knob .kl{font:600 9px var(--cond);color:var(--lab);letter-spacing:.9px;margin-top:1px;white-space:nowrap;text-transform:uppercase}
.knob .kv{font:500 9px var(--mono);color:var(--val);white-space:nowrap}
.knob.drag .kv{color:var(--lcd)}

/* faders */
.fwrap{display:flex;gap:3px;justify-content:center;flex:1;min-height:200px}
.fader{position:relative;width:46px;touch-action:none;cursor:ns-resize}
.fader .slot{position:absolute;left:50%;top:14px;bottom:14px;width:4px;margin-left:-2px;background:var(--well);border-radius:1px;box-shadow:0 0 0 1px var(--edge),0 1px #ffffff12}
.fader .fill{position:absolute;left:50%;bottom:14px;width:2px;margin-left:-1px;background:var(--c);opacity:.6}
.fader .marks{position:absolute;left:0;top:14px;bottom:14px;width:100%;pointer-events:none}
.fader .marks i{position:absolute;left:0;font:normal 9px var(--mono);color:var(--t3);transform:translateY(-50%)}
.fader .marks i::after{content:"";position:absolute;left:16px;top:50%;width:4px;border-top:1px solid var(--s4)}
.fader .marks i.r::after{left:auto;right:-26px}
.fader .capx{position:absolute;left:50%;width:34px;height:36px;margin-left:-17px;margin-top:-18px;border-radius:2px;border:1px solid var(--edge);
 background:repeating-linear-gradient(#0000 0 3px,#00000040 3px 4px),linear-gradient(#5a5a5e,#3a3a3d 48%,#2a2a2c 52%,#4a4a4e)}
.fader .capx::after{content:"";position:absolute;left:3px;right:3px;top:16px;height:2px;background:var(--c)}
.fval{font:500 11px var(--mono);text-align:center;color:var(--lcd);background:var(--lcdbg);border:1px solid var(--edge);border-radius:2px;padding:2px 0;box-shadow:inset 0 2px 2px #000a}
.meter{width:9px;background:var(--well);border-radius:1px;margin:14px 0;position:relative;box-shadow:0 0 0 1px var(--edge)}
.meter canvas{position:absolute;inset:0;width:100%;height:100%}

/* ---------- screen ---------- */
.screen{background:var(--s1);border:1px solid var(--edge);border-radius:4px;padding:6px;display:flex;flex-direction:column;gap:6px}
.tabs{display:flex;gap:2px;overflow-x:auto;scrollbar-width:none;background:var(--well);border:1px solid var(--edge);border-radius:2px;padding:2px}
.tabs::-webkit-scrollbar{display:none}
.tab{flex:1 0 auto;background:var(--s3);border-radius:2px;padding:7px 8px;font:700 11px var(--cond);letter-spacing:.8px;color:var(--t2);white-space:nowrap}
.tab.on{background:var(--c);color:var(--ink)}
.lcd{background:var(--well);border:1px solid var(--edge);border-radius:2px;padding:10px;min-height:260px}
.ph{display:flex;align-items:center;gap:8px;margin-bottom:8px}
.ph h3{margin:0;font:700 15px var(--cond);letter-spacing:1.5px;color:var(--t1);text-transform:uppercase}
.ph .note{flex:1;font-size:11px;color:var(--lab)}
.onb{padding:6px 10px}
.pg{display:none}.pg.on{display:block}
.pknobs{display:flex;flex-wrap:wrap;gap:10px 14px;justify-content:center;margin:8px 0}
.graph{width:100%;height:150px;display:block;background:var(--well);border-radius:2px;border:1px solid var(--edge)}
.bar{height:10px;background:var(--well);border-radius:1px;overflow:hidden;position:relative;border:1px solid var(--edge)}
.bar i{position:absolute;top:0;bottom:0;right:0;background:var(--c);
 -webkit-mask:repeating-linear-gradient(90deg,#000 0 4px,transparent 4px 5px);mask:repeating-linear-gradient(90deg,#000 0 4px,transparent 4px 5px)}
.bar.l i{right:auto;left:0}
.bar b{position:absolute;top:-2px;bottom:-2px;width:2px;background:var(--t1)}
.ml{display:flex;justify-content:space-between;font-size:10px;color:var(--lab);margin:6px 0 2px;font-family:var(--mono)}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(64px,1fr));gap:4px;margin:8px 0}
.grid .btn{padding:9px 2px;min-height:44px}
.big{font:500 40px var(--mono);text-align:center;color:var(--lcd);background:var(--lcdbg);border:1px solid var(--edge);border-radius:2px;box-shadow:inset 0 3px 6px #000c}
.small{font-size:11px;color:var(--lab)}

/* ---------- overlays ---------- */
#login{position:fixed;inset:0;background:#000d;display:none;align-items:center;justify-content:center;z-index:20}
#login.show{display:flex}
#login .box{width:min(320px,90vw);text-align:center;background:var(--s2);border:1px solid var(--edge);box-shadow:inset 0 1px #ffffff0d;border-radius:3px;padding:16px}
#login .box>div:first-child{font-family:var(--cond)}
#pin{font:500 34px var(--mono);letter-spacing:12px;text-align:center;width:100%;background:var(--lcdbg);color:var(--lcd);border:1px solid var(--edge);border-radius:2px;padding:10px;box-shadow:inset 0 3px 6px #000c;-webkit-user-select:text;user-select:text}
#pinOk{min-height:44px;background:var(--lcd);color:var(--ink)}
#loginMsg{color:var(--mute);min-height:20px;font-size:12px;margin:8px 0}
#off{position:fixed;left:0;right:0;bottom:0;background:var(--mute);color:var(--ink);text-align:center;padding:10px;font-weight:700;display:none;z-index:10;border-top:1px solid var(--edge)}
#off.show{display:block}

/* ---------- sheets (channel, FX, SUB, MAIN, SCENE) ---------- */
#sheet{position:fixed;inset:0;background:#000b;display:none;z-index:15;align-items:flex-end;justify-content:center}
#sheet.show{display:flex}
#panel{width:min(760px,100vw);max-height:90vh;max-height:90dvh;overflow-y:auto;overscroll-behavior:contain;background:var(--s1);
 border:1px solid var(--edge);border-radius:4px 4px 0 0;padding:0 8px calc(14px + env(safe-area-inset-bottom))}
.shead{display:flex;align-items:center;gap:6px;position:sticky;top:0;background:var(--s2);margin:0 -8px;padding:8px 8px 6px;z-index:2;border-bottom:1px solid var(--edge);box-shadow:inset 0 -3px var(--c)}
.shead h3{margin:0;flex:1;min-width:0;font:700 15px var(--cond);letter-spacing:1.5px;color:var(--t1);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;text-transform:uppercase}
.shead .btn{padding:8px 12px;flex:none;min-width:44px;min-height:44px}
.sub2{font-size:11px;color:var(--lab);margin:4px 0 0}
.sec{background:var(--s2);border:1px solid var(--edge);box-shadow:inset 0 1px #ffffff0a;border-radius:3px;padding:8px;margin-top:6px}
.sec h4{margin:0 0 4px;font:700 13px var(--cond);letter-spacing:1.2px;color:var(--t1);display:flex;align-items:center;gap:8px;text-transform:uppercase}
.sec h4>span:first-child{border-left:3px solid var(--c);padding-left:6px}
.sec h4 .btn{padding:5px 10px;font-size:11px;min-height:32px}
.sec h4 .ro{margin-left:auto;font:500 10px var(--mono);color:var(--t2)}
.sends{display:flex;justify-content:space-around;gap:6px;flex-wrap:wrap}
.sends>div{display:flex;flex-direction:column;align-items:center;gap:4px}
.sends .btn{padding:5px 10px;font-size:10px}
.pg{display:none}.pg.on{display:block}
#toast{position:fixed;left:50%;bottom:calc(24px + env(safe-area-inset-bottom));transform:translateX(-50%);background:var(--s2);color:var(--t1);padding:10px 14px;border-radius:3px;border:1px solid var(--edge);border-left:4px solid var(--mute);
 font-size:12px;max-width:92vw;z-index:30;display:none;white-space:pre-line}
#toast.show{display:block}
.ind.tap{cursor:pointer}
</style>
</head>
<body>
<div class="top">
  <span class="sdot" id="dot"></span><span class="logo">MUZICBOX</span>
  <button class="run" id="run">START</button>
  <button class="btn" id="topMute" style="--c:#f33;padding:8px 8px">MUTE</button>
  <button class="btn" id="topRec" style="--c:#f33;padding:8px 8px">● REC</button>
  <button class="btn" id="topMic" style="--c:var(--input);padding:8px 8px" title="MIC OFF: MuzicBox không mở thiết bị micro (app, sub, loa vẫn chạy)">MIC ON</button>
  <div class="ind grow tap" id="sceneBtn" title="Chạm để chọn scene (preset)"><b id="stLab">TRẠNG THÁI</b><span id="status">Đang kết nối…</span></div>
  <div class="ind opt"><b>TRỄ</b><span id="lat">—</span></div>
  <div class="cpuvu" title="CPU: thời gian xử lý / thời gian buffer (100% = rớt tiếng)"><b>CPU</b>
    <div class="cbar"><i id="cpuFill"></i><em id="cpuPk"></em></div><span id="cpu">—</span></div>
</div>

<div class="desk">
  <div class="bank" id="bank"></div>
  <div class="pinned" id="pinned"></div>
</div>
<div id="sheet"><div id="panel"></div></div>
<div id="toast"></div>

<div id="login"><div class="box">
  <div style="font-weight:800;letter-spacing:1px;margin-bottom:6px">NHẬP PIN</div>
  <div class="small" style="margin-bottom:10px">PIN hiện trên máy Mac: THIẾT LẬP → Điều khiển từ xa</div>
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
    else if (r.status === 400) toast(await r.text());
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
// Theme colours are read once from the CSS custom properties so CSS stays the single source.
const ROOT_CSS = getComputedStyle(document.documentElement);
const cssVar = (name, fb) => ROOT_CSS.getPropertyValue(name).trim() || fb;
const MC_OK = cssVar("--ok", "#39C25A"), MC_AMB = cssVar("--amb", "#F0B429"), MC_RED = cssVar("--mute", "#E8382C");
const MC_OFF = "#111";
// dB → 0..1 meter position (−60 dBFS at the bottom, 0 dBFS at the top); colour zones use the same mapping.
const meterPos = db => clamp((db + 60) / 60, 0, 1);
const MP_AMB = meterPos(-12), MP_RED = meterPos(-3);
const meterCol = f => f >= MP_RED ? MC_RED : f >= MP_AMB ? MC_AMB : MC_OK;
// Ballistics between the ~15 Hz frames, timed so they look the same at any display rate.
const METER_FALL_DB_S = 20, METER_HOLD_S = 1.5;
const meterFall = (v, to, dt) => to >= v ? to : Math.max(to, v - METER_FALL_DB_S * dt);
function meter(parent, getDb) {
  const m = h("div", "meter"); const cv = h("canvas"); m.appendChild(cv); parent.appendChild(m);
  let pk = -60, rms = -60, hold = -60, held = 0, lastT = 0;
  const drawn = [];
  ticks.push(t => {
    const W = m.clientWidth, H = m.clientHeight; if (!W || !H) { lastT = 0; return; }
    const dt = lastT ? Math.max(0, (t - lastT) / 1000) : 1; lastT = t;
    const [pkRaw, rmsRaw] = getDb(), pkIn = Math.max(-60, pkRaw), rmsIn = Math.max(-60, rmsRaw);
    pk = meterFall(pk, pkIn, dt); rms = meterFall(rms, rmsIn, dt);
    if (pkIn >= hold) { hold = pkIn; held = 0; }
    else { const before = held; held += dt; const f = held - Math.max(before, METER_HOLD_S); if (f > 0) hold = Math.max(pkIn, hold - METER_FALL_DB_S * f); }
    // LED segments: ~4 px lit + 1 px gap along the height.
    const n = Math.max(12, Math.floor(H / 5)), seg = H / n;
    const toSeg = db => Math.round(meterPos(db) * n);
    const lit = toSeg(rms), pkS = toSeg(pk), hs = toSeg(hold);
    const dpr = window.devicePixelRatio || 1;
    if (drawn[0] === lit && drawn[1] === pkS && drawn[2] === hs && drawn[3] === W && drawn[4] === H && drawn[5] === dpr) return;
    drawn[0] = lit; drawn[1] = pkS; drawn[2] = hs; drawn[3] = W; drawn[4] = H; drawn[5] = dpr;
    if (cv.width !== Math.round(W * dpr) || cv.height !== Math.round(H * dpr)) { cv.width = Math.round(W * dpr); cv.height = Math.round(H * dpr); }
    const g = cv.getContext("2d"); g.setTransform(dpr, 0, 0, dpr, 0, 0); g.clearRect(0, 0, W, H);
    for (let i = 0; i < n; i++) {
      const on = i < lit || (i < pkS);
      g.fillStyle = on ? meterCol(i / n) : MC_OFF;
      g.globalAlpha = i < lit ? 1 : (i < pkS ? .55 : 1);
      g.fillRect(1, H - (i + 1) * seg + 1, W - 2, seg - 1);
    }
    g.globalAlpha = 1;
    if (hs > 0) { g.fillStyle = (hs - 1) / n >= MP_RED ? MC_RED : "#fff"; g.fillRect(1, H - hs * seg + 1, W - 2, Math.max(1.5, seg - 1)); }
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

// ---------- mixer model helpers ----------
// Meter frame: 22 single-channel values, then 6 per channel, then the buses (see RemoteMixer.swift).
const NCH = 8, MCH = i => 22 + i * 6, BUS = 22 + NCH * 6;
const MB = {main: BUS, mon: BUS + 2, sub: BUS + 4, rev: BUS + 6, revRet: BUS + 8, echo: BUS + 10, echoRet: BUS + 12, monitor: BUS + 14};
const mv = i => M[i] ?? -90;
const CH = i => S && S.channels && S.channels[i];
const chSend = (i, o) => send({channels: {[i]: o}});
const chGet = (i, k) => s => s.channels && s.channels[i] ? s.channels[i][k] : undefined;
const KIND_C = {in: "var(--input)", app: "var(--app)", off: "#777"};
const fBal = v => Math.abs(v) < 0.01 ? "C" : (v < 0 ? "L" : "R") + Math.round(Math.abs(v) * 100);
const FADER_MARKS = [[10,"+10"],[5,"+5"],[0,"0"],[-10,"10"],[-20,"20"],[-40,"40"],[-90,"∞"]];
let toastT = 0;
function toast(msg) { const t = $("toast"); t.textContent = msg; t.classList.add("show"); clearTimeout(toastT); toastT = setTimeout(() => t.classList.remove("show"), 4500); }
const revSet = (path, v) => send({reverb: nest(path, v)});
const echoSet = (path, v) => send({echo: nest(path, v)});
const subSet = (k, v) => send({sub: nest(k, v)});
const subGet = k => s => get(s.sub.settings, k);
function pk(parent) { const d = h("div", "pknobs"); parent.appendChild(d); return d; }

/// <select> fed from the state: getChoices(s) → [[value, label, playing?]], getVal(s) → value.
function picker(parent, getChoices, getVal, onSet) {
  const sel = h("select"); parent.appendChild(sel);
  let busy = 0, sig = "";
  sel.onfocus = () => busy = Date.now() + 60000;
  sel.onblur = () => { if (busy > Date.now() + 3000) busy = 0; };
  sel.onchange = () => { busy = Date.now() + 4000; onSet(sel.value); };
  controls.push({apply: s => {
    const ch = getChoices(s) || [], v = getVal(s);
    const k = JSON.stringify(ch);
    if (k !== sig) { sig = k; sel.innerHTML = ""; ch.forEach(([id, label, playing]) => { const o = h("option"); o.value = id; o.textContent = (playing === "1" ? "▶ " : "") + label; sel.appendChild(o); }); }
    if (busy && v === sel.value) busy = 0;
    if (Date.now() > busy) sel.value = v;
  }});
  return sel;
}
/// Gain-reduction bar fed by a meter index function.
function grBarF(parent, label, idxF, c) {
  const ml = h("div", "ml", `<span>${label}</span><span></span>`), bar = h("div", "bar"); bar.style.setProperty("--c", c);
  const i = h("i"); bar.appendChild(i); parent.appendChild(ml); parent.appendChild(bar);
  ticks.push(() => { if (!$("sheet").classList.contains("show")) return; const g = M[idxF()] || 0; i.style.width = (Math.min(20, -g) / 20 * 100) + "%"; ml.lastChild.textContent = g.toFixed(1) + " dB"; });
}
function sec(parent, title, c, onKey, onToggle) {
  const s = h("div", "sec"); s.style.setProperty("--c", c);
  const hd = h("h4", "", `<span>${title}</span>`); s.appendChild(hd);
  if (onKey) {
    const b = btn(hd, "ON", c, st => onKey(st), onToggle);
    controls.push({apply: st => { const on = !!onKey(st); b.textContent = on ? "ON" : "BYPASS"; s.style.opacity = on ? 1 : .75; }});
  }
  parent.appendChild(s);
  return s;
}
const roLine = (hd, f) => { const ro = h("span", "ro", ""); hd.appendChild(ro); ticks.push(() => { if (S && $("sheet").classList.contains("show")) ro.textContent = f(S); }); return ro; };

// ---------- channel strips (swipe sideways) ----------
const bank = $("bank"), pinned = $("pinned");
for (let i = 0; i < NCH; i++) {
  const st = h("div", "strip ch"); bank.appendChild(st);
  st.style.setProperty("--sc", "var(--input)");
  const sc = h("div", "scrib", `<b>CH ${i + 1}</b><span>—</span>`); st.appendChild(sc);
  sc.onclick = () => openChannel(i);
  picker(st, s => s.sources, s => CH(i) ? CH(i).source : "off", v => chSend(i, {source: v}));
  const stat = h("div", "stat", ""); st.appendChild(stat);
  const mini = h("div", "mini opt"); st.appendChild(mini);
  const MINI = [["HPF", "hpfOn", "var(--hpf)"], ["GT", "gateOn", "var(--gate)"], ["EQ", "eqOn", "var(--eq)"], ["CMP", "compOn", "var(--comp)"], ["FB", "fbOn", "var(--fb)"], ["TN", "tuneOn", "var(--tune)"]]
    .map(([l, k, c]) => { const e = h("i", "", l); e.style.setProperty("--c", c); mini.appendChild(e); return [e, k]; });
  mini.onclick = () => openChannel(i);
  const k = h("div", "knobs"); st.appendChild(k);
  knob(k, {label: "BAL", min: -1, max: 1, step: 0.05, def: 0, bipolar: true, c: "var(--sc)", fmt: fBal, w: 30, get: chGet(i, "balance"), set: v => chSend(i, {balance: v})});
  const br = h("div", "btnrow"); st.appendChild(br);
  btn(br, "MUTE", "#f33", s => CH(i) && CH(i).muted, () => CH(i) && chSend(i, {muted: !CH(i).muted})).style.fontSize = "9px";
  btn(br, "SOLO", "#fc3", s => CH(i) && CH(i).solo, () => CH(i) && chSend(i, {solo: !CH(i).solo})).style.fontSize = "9px";
  fader(st, {min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--sc)", get: chGet(i, "faderDb"), set: v => chSend(i, {faderDb: v}),
    marks: FADER_MARKS, meters: [() => [mv(MCH(i)), mv(MCH(i) + 1)], () => [mv(MCH(i) + 2), mv(MCH(i) + 3)]]});
  controls.push({apply: s => {
    const c = CH(i); if (!c) return;
    const col = KIND_C[c.kind] || "#777";
    st.style.setProperty("--sc", col);
    sc.style.background = c.muted ? "#555" : col;
    sc.firstChild.textContent = "CH " + (i + 1) + (c.kind === "in" && s.micEnabled === false ? " · OFF" : "");
    sc.lastChild.textContent = c.name;
    stat.textContent = c.status ? c.status : (c.kind !== "off" && !c.active ? (s.run === "running" ? "đang chờ…" : "") : "");
    st.style.opacity = c.kind === "off" ? .65 : 1;
    MINI.forEach(([e, key]) => e.classList.toggle("on", key === "eqOn" ? c.eq.enabled && BAND_KEYS.some(b => !usesGain(c.eq[b]) || c.eq[b].gainDb !== 0) : !!c[key]));
  }});
}

// ---------- masters ----------
// Reverb and echo returns (each fed by every channel's own send)
[["reverb", "REV", "var(--rev)", revSet, MB.rev, MB.revRet], ["echo", "ECHO", "var(--dly)", echoSet, MB.echo, MB.echoRet]].forEach(([key, title, c, set, sendM, retM]) => {
  const st = h("div", "strip ap"); bank.appendChild(st);
  const sc = h("div", "scrib", `<b>${title}</b><span>RETURN</span>`); sc.style.background = c; sc.style.cursor = "pointer"; st.appendChild(sc);
  sc.onclick = () => openSheet(key);
  btn(st, "ON", c, s => s[key].enabled, () => S && set("enabled", !S[key].enabled));
  const name = h("div", "small opt", "—"); name.style.cssText = "text-align:center;font-size:9px;min-height:12px"; st.appendChild(name);
  controls.push({apply: s => {
    if (key === "reverb") { const p = (s.reverbPresets || []).find(x => x[0] === s.reverbPreset); name.textContent = p ? p[1] : "Tùy chỉnh"; }
    else name.textContent = Math.round(s.echo.timeMs) + " ms";
  }});
  btn(st, "MUTE", "#f33", s => s[key].returnMuted, () => S && set("returnMuted", !S[key].returnMuted));
  btn(st, "EDIT", c, null, () => openSheet(key));
  fader(st, {min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c, get: s => s[key].returnDb, set: v => set("returnDb", v),
    marks: FADER_MARKS, meters: [() => [mv(sendM), mv(sendM + 1)], () => [mv(retM), mv(retM + 1)]]});
});
// MON (monitor master → its own output device)
{
  const st = h("div", "strip ap"); bank.appendChild(st);
  const sc = h("div", "scrib", `<b>MON</b><span id="monLab">—</span>`); sc.style.background = "var(--gate)"; st.appendChild(sc);
  picker(st, s => s.monitor.choices, s => s.monitor.device, v => send({monitorDevice: v}));
  const stat = h("div", "stat", ""); st.appendChild(stat);
  controls.push({apply: s => {
    const m = s.monitor; $("monLab").textContent = m.deviceName || "chưa chọn";
    stat.textContent = m.status || (m.device && !m.active ? (s.run === "running" ? "đang chờ…" : "bấm START") : "");
    st.style.opacity = m.device && m.active ? 1 : .75;
  }});
  btn(st, "MUTE", "#f33", s => s.monitor.muted, () => S && send({monitorMuted: !S.monitor.muted}));
  fader(st, {min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--gate)", get: s => s.monitor.levelDb, set: v => send({monitorDb: v}),
    marks: FADER_MARKS, meters: [() => [mv(MB.mon), mv(MB.mon + 1)], () => [mv(MB.monitor), mv(MB.monitor + 1)]]});
}
// SUB
{
  const st = h("div", "strip ap"); bank.appendChild(st);
  const sc = h("div", "scrib", `<b>SUB</b><span id="subLab">—</span>`); sc.style.background = "var(--sub)"; sc.style.cursor = "pointer"; st.appendChild(sc);
  sc.onclick = () => openSheet("sub");
  picker(st, s => s.sub.choices, s => s.sub.device, v => send({subDevice: v}));
  const stat = h("div", "stat", ""); st.appendChild(stat);
  controls.push({apply: s => {
    const u = s.sub || {};
    $("subLab").textContent = u.deviceName || "chưa chọn";
    stat.textContent = u.status || (u.device && !u.active ? (s.run === "running" ? "đang chờ…" : "bấm START") : "");
    st.style.opacity = u.settings && u.settings.enabled && u.active ? 1 : .75;
  }});
  btn(st, "ON", "var(--sub)", s => s.sub.settings.enabled, () => S && subSet("enabled", !S.sub.settings.enabled));
  const src = btn(st, "X-OVER", "var(--sub)", null, () => S && subSet("source", S.sub.settings.source === "aux" ? "crossover" : "aux"));
  src.style.fontSize = "9px";
  controls.push({apply: s => src.textContent = s.sub.settings.source === "aux" ? "AUX (SEND)" : "X-OVER MAIN"});
  btn(st, "MUTE", "#f33", s => s.sub.settings.muted, () => S && subSet("muted", !S.sub.settings.muted));
  fader(st, {min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--sub)", get: subGet("levelDb"), set: v => subSet("levelDb", v),
    marks: FADER_MARKS, meters: [() => [mv(18), mv(19)]]});
}
// MAIN (pinned)
{
  const st = h("div", "strip mn"); pinned.appendChild(st);
  st.style.width = "clamp(80px,22vw,100px)";
  const sc = h("div", "scrib", `<b>MAIN</b><span>LOA</span>`); sc.style.background = "var(--main)"; sc.style.cursor = "pointer"; st.appendChild(sc);
  sc.onclick = () => openSheet("main");
  const mu = btn(st, "MUTE ALL", "#f33", s => s.muted, () => send({muted: !(S && S.muted)}));
  mu.style.padding = "10px 2px";
  controls.push({apply: s => mu.textContent = s.muted ? "MUTED ALL" : "MUTE ALL"});
  btn(st, "MAIN OUT", "#f33", s => s.mainOutMuted, () => send({mainOutMuted: !(S && S.mainOutMuted)})).style.fontSize = "8px";
  const pn = btn(st, "PANIC", "#f33", null, () => send({action: "panic"})); pn.style.background = "#5a1a1f"; pn.style.color = "#fbb";
  btn(st, "EQ · LIM", "var(--main)", s => s.mainEQ && s.mainEQ.enabled && BAND_KEYS.some(k => !usesGain(s.mainEQ[k]) || s.mainEQ[k].gainDb !== 0), () => openSheet("main")).style.fontSize = "9px";
  fader(st, {min: -60, max: 0, step: 0.5, taper: MA_T, c: "var(--main)", get: s => s.masterDb, set: v => send({masterDb: v}),
    marks: [[0,"0"],[-10,"10"],[-20,"20"],[-30,"30"],[-40,"40"],[-60,"60"]], meters: [() => [mv(MB.main), mv(MB.main + 1)], () => [mv(2), mv(3)]]});
}

// ---------- sheets ----------
const SHEETS = {};
let sheet = null, SEL = 0, drawChEQ = null, drawMainEQ = null;
function addSheet(id, build) {
  const el = h("div", "pg"); $("panel").appendChild(el);
  SHEETS[id] = el; build(el);
}
function sheetHead(el, title, c, nav) {
  const hd = h("div", "shead"); hd.style.setProperty("--c", c); el.appendChild(hd);
  if (nav) btn(hd, "◀", "#fff", null, () => openChannel((SEL + NCH - 1) % NCH));
  const t = h("h3", "", title); hd.appendChild(t);
  if (nav) btn(hd, "▶", "#fff", null, () => openChannel((SEL + 1) % NCH));
  btn(hd, "✕", "#fff", null, closeSheet);
  return t;
}
function openSheet(id) {
  sheet = id;
  Object.entries(SHEETS).forEach(([k, el]) => el.classList.toggle("on", k === id));
  $("sheet").classList.add("show");
  if (S) controls.forEach(c => c.apply(S));
  setTimeout(() => { drawChEQ && drawChEQ(); drawMainEQ && drawMainEQ(); }, 0);
}
function openChannel(i) { SEL = i; openSheet("ch"); $("panel").scrollTop = 0; }
function closeSheet() { sheet = null; $("sheet").classList.remove("show"); }
$("sheet").addEventListener("click", e => { if (e.target === $("sheet")) closeSheet(); });
$("sceneBtn").onclick = () => openSheet("scene");
const selGet = k => s => CH(SEL) ? CH(SEL)[k] : undefined;
const selSet = k => v => chSend(SEL, {[k]: v});
const selToggle = k => () => CH(SEL) && chSend(SEL, {[k]: !CH(SEL)[k]});

// Channel sheet
addSheet("ch", el => {
  const title = sheetHead(el, "CH 1", "var(--input)", true);
  const info = h("div", "sub2", ""); el.appendChild(info);
  controls.push({apply: s => {
    const c = CH(SEL); if (!c) return;
    title.textContent = "CH " + (SEL + 1) + " · " + c.name;
    title.parentNode.style.setProperty("--c", KIND_C[c.kind] || "#777");
    info.textContent = "Nguồn: " + c.sourceLabel + (c.status ? " — " + c.status : "");
  }});
  const ren = h("div", "btnrow"); ren.style.marginTop = "6px"; el.appendChild(ren);
  btn(ren, "ĐỔI TÊN", "#fff", null, () => { const c = CH(SEL); if (!c) return; const n = prompt("Tên kênh (tối đa 16 ký tự)", c.name); if (n && n.trim()) chSend(SEL, {name: n.trim().slice(0, 16)}); });
  btn(ren, "MUTE", "#f33", s => CH(SEL) && CH(SEL).muted, selToggle("muted"));
  btn(ren, "SOLO (PFL)", "#fc3", s => CH(SEL) && CH(SEL).solo, selToggle("solo"));

  // Sends
  const sd = sec(el, "SEND", "var(--main)");
  const sends = h("div", "sends"); sd.appendChild(sends);
  { const col = h("div", ""); col.style.justifyContent = "center"; sends.appendChild(col); btn(col, "MAIN", "var(--main)", s => CH(SEL) && CH(SEL).main, selToggle("main")).style.padding = "14px 12px"; }
  [["MON", "monDb", "monPre", "var(--gate)"], ["SUB", "subDb", "subPre", "var(--sub)"], ["REV", "revDb", "revPre", "var(--rev)"], ["ECHO", "echoDb", "echoPre", "var(--dly)"]].forEach(([l, k, pre, c]) => {
    const col = h("div", ""); sends.appendChild(col);
    knob(col, {label: l, min: -90, max: 10, step: 0.5, def: l === "REV" || l === "ECHO" ? -10 : 0, taper: CH_T, c, fmt: fDb, w: 40, get: selGet(k), set: selSet(k)});
    btn(col, "PRE", c, s => CH(SEL) && CH(SEL)[pre], selToggle(pre));
  });
  sd.appendChild(h("div", "small", "PRE = trước fader (MON mặc định PRE). SOLO nghe trên MON (PFL)."));

  // Input
  const ip = sec(el, "INPUT", "var(--input)");
  roLine(ip.firstChild, s => "IN " + (mv(MCH(SEL)) <= -89 ? "−∞" : mv(MCH(SEL)).toFixed(1)) + ((M[MCH(SEL) + 5] || 0) & 1 ? " CLIP" : ""));
  const ik = pk(ip);
  knob(ik, {label: "GAIN", min: -12, max: 24, step: 0.5, def: 0, c: "var(--input)", fmt: fDb, w: 56, get: selGet("gainDb"), set: selSet("gainDb")});
  knob(ik, {label: "BAL", min: -1, max: 1, step: 0.05, def: 0, bipolar: true, c: "var(--input)", fmt: fBal, w: 56, get: selGet("balance"), set: selSet("balance")});
  const pol = btn(ip, "Ø 0°", "var(--input)", s => CH(SEL) && CH(SEL).invert, selToggle("invert"));
  controls.push({apply: s => pol.textContent = CH(SEL) && CH(SEL).invert ? "Ø 180° (đảo pha)" : "Ø 0°"});

  // HPF
  const hp = sec(el, "HPF", "var(--hpf)", s => CH(SEL) && CH(SEL).hpfOn, selToggle("hpfOn"));
  knob(pk(hp), {label: "FREQ", min: 20, max: 500, step: 1, def: 100, taper: logT(20, 500), c: "var(--hpf)", fmt: v => Math.round(v) + "Hz", w: 60, get: selGet("hpfHz"), set: selSet("hpfHz")});

  // Gate
  const gt = sec(el, "GATE", "var(--gate)", s => CH(SEL) && CH(SEL).gateOn, selToggle("gateOn"));
  roLine(gt.firstChild, s => CH(SEL) && CH(SEL).gateOn ? ((M[MCH(SEL) + 5] || 0) & 4 ? "MỞ" : "ĐÓNG") : "—");
  knob(pk(gt), {label: "THRESH", min: -80, max: -20, step: 0.5, def: -55, c: "var(--gate)", fmt: v => v.toFixed(1), w: 60, get: selGet("gateDb"), set: selSet("gateDb")});

  // EQ
  const eq = sec(el, "EQ", "var(--eq)", s => CH(SEL) && CH(SEL).eq.enabled, () => CH(SEL) && chSend(SEL, {eqOn: !CH(SEL).eq.enabled}));
  drawChEQ = peqEditor(eq, "var(--eq)", s => CH(SEL) ? CH(SEL).eq : (S && S.mainEQ), v => chSend(SEL, {eq: v}),
    s => CH(SEL) && CH(SEL).hpfOn ? [biq("hp", CH(SEL).hpfHz, 0, 0.5411961, 48000), biq("hp", CH(SEL).hpfHz, 0, 1.3065630, 48000)] : []);

  // Comp
  const cp = sec(el, "COMP", "var(--comp)", s => CH(SEL) && CH(SEL).compOn, selToggle("compOn"));
  grBarF(cp, "GR", () => MCH(SEL) + 4, "var(--comp)");
  const ck = pk(cp);
  knob(ck, {label: "THRESH", min: -40, max: 0, step: 0.5, def: -24, c: "var(--comp)", fmt: v => v.toFixed(1), w: 52, get: selGet("compThresholdDb"), set: selSet("compThresholdDb")});
  knob(ck, {label: "RATIO", min: 1, max: 20, step: 0.1, def: 3, taper: logT(1, 20), c: "var(--comp)", fmt: v => v.toFixed(1) + ":1", w: 52, get: selGet("compRatio"), set: selSet("compRatio")});
  knob(ck, {label: "MAKEUP", min: 0, max: 20, step: 0.5, def: 3, c: "var(--comp)", fmt: fDb, w: 52, get: selGet("compMakeupDb"), set: selSet("compMakeupDb")});

  // Feedback suppressor / autotune (max 2 channels each)
  const ft = sec(el, "CHỐNG HÚ · AUTOTUNE", "var(--fb)");
  const fr = h("div", "btnrow"); ft.appendChild(fr);
  const limited = (key, max, label) => () => {
    const c = CH(SEL); if (!c || !S) return;
    if (!c[key]) {
      const using = S.channels.filter(x => x[key]).map(x => "CH " + (x.i + 1));
      if (using.length >= max) { toast(label + " chỉ bật được trên tối đa " + max + " kênh (đang bật: " + using.join(", ") + "). Tắt ở kênh khác trước."); return; }
    }
    chSend(SEL, {[key]: !c[key]});
  };
  btn(fr, "CHỐNG HÚ", "var(--fb)", s => CH(SEL) && CH(SEL).fbOn, limited("fbOn", 2, "Chống hú")).style.padding = "12px 2px";
  btn(fr, "AUTOTUNE", "var(--tune)", s => CH(SEL) && CH(SEL).tuneOn, limited("tuneOn", 2, "Autotune")).style.padding = "12px 2px";
  // Auto key: the autotune key follows the detected key of the music on app channels.
  const autoBtn = btn(fr, "TỰ ĐỘNG", "var(--tune)", s => CH(SEL) && CH(SEL).tuneAuto, selToggle("tuneAuto"));
  autoBtn.style.padding = "12px 2px";
  autoBtn.title = "Giọng autotune tự theo bài nhạc đang phát trên các kênh app (cần khoảng 10–20 giây nhạc)";
  const keyLine = h("div", "small", ""); keyLine.style.marginTop = "6px"; ft.appendChild(keyLine);
  controls.push({apply: s => {
    const c = CH(SEL), k = s.key || {};
    keyLine.style.display = c && c.tuneAuto ? "" : "none";
    const mode = m => m ? "thứ" : "trưởng";
    let t = "—";
    if (k.status === "noSource") t = "Chưa có nguồn nhạc (cần một kênh app)";
    else if (k.status === "listening") t = "Đang nghe…" + (k.name ? " (" + k.name + " " + mode(k.minor) + "?)" : "");
    else if (k.status === "locked") t = "Bài hát: " + k.lockedName + " " + mode(k.lockedMinor) + " • " + Math.round((k.confidence || 0) * 100) + "%";
    keyLine.textContent = t;
  }});
  const lim = h("div", "small", ""); lim.style.marginTop = "6px"; ft.appendChild(lim);
  controls.push({apply: s => {
    const fb = (s.channels || []).filter(x => x.fbOn).map(x => "CH " + (x.i + 1)), tn = (s.channels || []).filter(x => x.tuneOn).map(x => "CH " + (x.i + 1));
    lim.textContent = "Tối đa " + (s.fbMax || 2) + " kênh mỗi loại. Chống hú: " + (fb.join(", ") || "—") + " · Autotune: " + (tn.join(", ") || "—");
  }});
  const lr = h("div", "btnrow"); lr.style.marginTop = "6px"; ft.appendChild(lr);
  const learn = btn(lr, "RING OUT", "var(--fb)", s => CH(SEL) && CH(SEL).learning, () => CH(SEL) && send({action: CH(SEL).learning ? "stopLearn" : "learn", ch: SEL}));
  btn(lr, "XOÁ NOTCH ĐỘNG", "var(--fb)", null, () => send({action: "resetNotches", ch: SEL}));
  controls.push({apply: s => { const c = CH(SEL); lr.style.display = c && c.fbOn ? "" : "none"; learn.textContent = c && c.learning ? "DỪNG HỌC" : "RING OUT (học hú)"; }});
});

/// Return level + mute section of the reverb / echo sheets.
function returnSec(el, key, set, meter) {
  const rt = sec(el, "RETURN → MAIN", "var(--main)");
  roLine(rt.firstChild, s => "OUT " + (mv(meter) <= -89 ? "−∞" : mv(meter).toFixed(1)));
  const rk = pk(rt);
  knob(rk, {label: "LEVEL", min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--main)", fmt: fDb, w: 60, get: s => s[key].returnDb, set: v => set("returnDb", v)});
  btn(rt, "MUTE RETURN", "#f33", s => s[key].returnMuted, () => S && set("returnMuted", !S[key].returnMuted));
}

// Reverb sheet
addSheet("reverb", el => {
  sheetHead(el, "REVERB", "var(--rev)");
  el.appendChild(h("div", "sub2", "Mỗi kênh gửi vào reverb bằng núm REV. Tắt reverb thì return im lặng."));
  const rv = sec(el, "REVERB", "var(--rev)", s => s.reverb.enabled, () => S && revSet("enabled", !S.reverb.enabled));
  const rg = h("div", "grid"); rg.style.gridTemplateColumns = "repeat(auto-fill,minmax(96px,1fr))"; rv.appendChild(rg);
  const rb = {};
  controls.push({apply: s => {
    if (!Object.keys(rb).length) (s.reverbPresets || []).forEach(([id, label]) => rb[id] = btn(rg, label, "var(--rev)", null, () => revSet("preset", id)));
    Object.entries(rb).forEach(([id, b]) => b.classList.toggle("lit", s.reverbPreset === id));
  }});
  const fPc = v => Math.round(v * 100) + "%", c = "var(--rev)";
  const k1 = pk(rv);
  knob(k1, {label: "PRE-DELAY", min: 0, max: 200, step: 1, def: 2, c, fmt: fMs, w: 52, get: s => s.reverb.preDelayMs, set: v => revSet("preDelayMs", v)});
  knob(k1, {label: "DECAY", min: 0.2, max: 10, step: 0.05, def: 0.45, taper: logT(0.2, 10), c, fmt: v => v.toFixed(2) + "s", w: 52, get: s => s.reverb.decaySeconds, set: v => revSet("decaySeconds", v)});
  knob(k1, {label: "SIZE", min: 0, max: 1, step: 0.01, def: 0.15, c, fmt: fPc, w: 52, get: s => s.reverb.size, set: v => revSet("size", v)});
  const k2 = pk(rv);
  knob(k2, {label: "DAMPING", min: 0, max: 1, step: 0.01, def: 0.5, c, fmt: fPc, w: 52, get: s => s.reverb.damping, set: v => revSet("damping", v)});
  knob(k2, {label: "LOW CUT", min: 20, max: 1000, step: 1, def: 80, taper: logT(20, 1000), c, fmt: fHz, w: 52, get: s => s.reverb.lowCutHz, set: v => revSet("lowCutHz", v)});
  knob(k2, {label: "HIGH CUT", min: 1000, max: 20000, step: 50, def: 9000, taper: logT(1000, 20000), c, fmt: fHz, w: 52, get: s => s.reverb.highCutHz, set: v => revSet("highCutHz", v)});
  const k3 = pk(rv);
  knob(k3, {label: "WIDTH", min: 0, max: 1, step: 0.01, def: 0.8, c, fmt: fPc, w: 52, get: s => s.reverb.width, set: v => revSet("width", v)});
  knob(k3, {label: "EARLY", min: 0, max: 1, step: 0.01, def: 0.6, c, fmt: fPc, w: 52, get: s => s.reverb.earlyLevel, set: v => revSet("earlyLevel", v)});
  knob(k3, {label: "MOD", min: 0, max: 1, step: 0.01, def: 0.15, c, fmt: fPc, w: 52, get: s => s.reverb.modDepth, set: v => revSet("modDepth", v)});
  returnSec(el, "reverb", revSet, MB.revRet);
});

// Echo sheet
addSheet("echo", el => {
  sheetHead(el, "ECHO", "var(--dly)");
  el.appendChild(h("div", "sub2", "Mỗi kênh gửi vào echo bằng núm ECHO. Tắt echo thì return im lặng."));
  const dl = sec(el, "ECHO", "var(--dly)", s => s.echo.enabled, () => S && echoSet("enabled", !S.echo.enabled));
  const d = pk(dl);
  knob(d, {label: "TIME", min: 20, max: 1000, step: 5, def: 180, taper: logT(20, 1000), c: "var(--dly)", fmt: fMs, w: 52, get: s => s.echo.timeMs, set: v => echoSet("timeMs", v)});
  knob(d, {label: "FEEDBACK", min: 0, max: 90, step: 1, def: 20, c: "var(--dly)", fmt: fPct, w: 52, get: s => s.echo.feedbackPercent, set: v => echoSet("feedbackPercent", v)});
  knob(d, {label: "LOW-PASS", min: 1000, max: 15000, step: 100, def: 6000, taper: logT(1000, 15000), c: "var(--dly)", fmt: fHz, w: 52, get: s => s.echo.lowPassCutoff, set: v => echoSet("lowPassCutoff", v)});
  const g = h("div", "grid"); dl.appendChild(g);
  [[80, "Slap 80"], [180, "180"], [250, "250"], [375, "375"], [500, "500"]].forEach(([ms, l]) => btn(g, l, "var(--dly)", s => Math.round(s.echo.timeMs) === ms, () => echoSet("timeMs", ms)));
  const tr = sec(el, "ECHO VÀO REVERB", "var(--rev)", s => s.echo.toReverb, () => S && echoSet("toReverb", !S.echo.toReverb));
  knob(pk(tr), {label: "LEVEL", min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--rev)", fmt: fDb, w: 52, get: s => s.echo.toReverbDb, set: v => echoSet("toReverbDb", v)});
  returnSec(el, "echo", echoSet, MB.echoRet);
});

// SUB sheet
addSheet("sub", el => {
  sheetHead(el, "SUB", "var(--sub)");
  const c = "var(--sub)";
  const s0 = sec(el, "NGUỒN", c);
  const sr = h("div", "btnrow"); s0.appendChild(sr);
  btn(sr, "CROSSOVER TỪ MAIN", c, s => s.sub.settings.source !== "aux", () => subSet("source", "crossover"));
  btn(sr, "AUX (SUB SEND)", c, s => s.sub.settings.source === "aux", () => subSet("source", "aux"));
  const top = h("div", "btnrow"); top.style.marginTop = "6px"; s0.appendChild(top);
  btn(top, "SUB ON", c, s => s.sub.settings.enabled, () => S && subSet("enabled", !S.sub.settings.enabled));
  btn(top, "HPF LOA CHÍNH", "var(--main)", s => s.sub.settings.mainHighPass, () => S && subSet("mainHighPass", !S.sub.settings.mainHighPass));
  btn(top, "SUBSONIC", c, s => s.sub.settings.subsonicOn, () => S && subSet("subsonicOn", !S.sub.settings.subsonicOn));
  const pb = btn(top, "Ø 0°", c, s => s.sub.settings.invert, () => S && subSet("invert", !S.sub.settings.invert));
  controls.push({apply: s => pb.textContent = s.sub.settings.invert ? "Ø 180°" : "Ø 0°"});
  const s1 = sec(el, "CHỈNH", c);
  const d = pk(s1);
  const K = (label, key, min, max, step, def, extra) => knob(d, Object.assign({label, min, max, step, def, c, get: subGet(key), set: v => subSet(key, v)}, extra || {}));
  K("X-OVER", "crossoverHz", 40, 200, 1, 90, {taper: logT(40, 200), fmt: v => Math.round(v) + "Hz", w: 52});
  K("SUBSONIC", "subsonicHz", 15, 60, 1, 30, {fmt: v => Math.round(v) + "Hz"});
  K("DELAY", "delayMs", 0, 20, 0.1, 0, {fmt: v => v.toFixed(1) + "ms"});
  K("LEVEL", "levelDb", -30, 10, 0.5, 0, {fmt: fDb, bipolar: true});
  const d2 = pk(s1);
  const E = (label, key, min, max, step, def, extra) => knob(d2, Object.assign({label, min, max, step, def, c: "var(--eq)", get: subGet(key), set: v => subSet(key, v)}, extra || {}));
  E("EQ1 F", "eq1.frequency", 20, 200, 1, 50, {taper: logT(20, 200), fmt: v => Math.round(v) + "Hz"});
  E("EQ1 G", "eq1.gainDb", -12, 12, 0.5, 0, {fmt: fDb, bipolar: true});
  E("EQ1 Q", "eq1.q", 0.5, 8, 0.1, 1.4, {taper: logT(0.5, 8), fmt: v => v.toFixed(1)});
  E("EQ2 F", "eq2.frequency", 20, 200, 1, 80, {taper: logT(20, 200), fmt: v => Math.round(v) + "Hz"});
  E("EQ2 G", "eq2.gainDb", -12, 12, 0.5, 0, {fmt: fDb, bipolar: true});
  E("EQ2 Q", "eq2.q", 0.5, 8, 0.1, 1.4, {taper: logT(0.5, 8), fmt: v => v.toFixed(1)});
  s1.appendChild(h("div", "small", "Căn pha: đứng ở vị trí khán giả, đổi Ø và chỉnh DELAY tới khi vùng tần số cắt nghe dày nhất."));
});

// MAIN sheet (main EQ + limiter)
addSheet("main", el => {
  sheetHead(el, "MAIN", "var(--main)");
  const c = "var(--main)";
  const me = sec(el, "MAIN EQ", c, s => s.mainEQ.enabled, () => S && send({mainEQ: {enabled: !S.mainEQ.enabled}}));
  me.appendChild(h("div", "small", "PEQ 4 band trên tổng mix, trước limiter — cấp cho loa chính và sub"));
  drawMainEQ = peqEditor(me, c, s => s.mainEQ, v => send({mainEQ: v}), null);
  const lm = sec(el, "LIMITER (luôn bật)", c);
  const d = pk(lm);
  knob(d, {label: "ATTACK", min: 1, max: 30, step: 0.5, def: 1, taper: logT(1, 30), c, fmt: v => v.toFixed(1) + "ms", w: 52,
    get: s => s.settings.limiter.attackMs, set: v => send({settings: {limiter: {attackMs: v}}})});
  knob(d, {label: "RELEASE", min: 1, max: 60, step: 1, def: 25, c, fmt: fMs, w: 52,
    get: s => s.settings.limiter.releaseMs, set: v => send({settings: {limiter: {releaseMs: v}}})});
  const info = h("div", "small"); info.style.textAlign = "center"; lm.appendChild(info);
  controls.push({apply: s => info.textContent = s.input + " → " + s.output + (s.latencyMs ? " · trễ " + s.latencyMs.toFixed(1) + " ms" : "")});
});

// SCENE sheet
addSheet("scene", el => {
  sheetHead(el, "SCENE", "#ffffff");
  el.appendChild(h("div", "sub2", "Chạm để nạp. Nguồn, fader, MUTE, MASTER không đổi khi nạp."));
  const g = h("div", "grid"); g.style.gridTemplateColumns = "repeat(auto-fill,minmax(120px,1fr))"; el.appendChild(g);
  const mod = h("div", "small", ""); el.appendChild(mod);
  let sig = "", btns = {};
  controls.push({apply: s => {
    const k = JSON.stringify(s.presets);
    if (k !== sig) { sig = k; g.innerHTML = ""; btns = {}; s.presets.forEach(n => btns[n] = btn(g, n, "#fff", null, () => send({preset: n}))); }
    Object.entries(btns).forEach(([n, b]) => b.classList.toggle("lit", s.preset === n));
    mod.textContent = s.modified ? "Đang khác scene “" + s.preset + "” (đã chỉnh)" : "";
  }});
});

function applyLayout() {
  document.body.classList.toggle("narrow", window.innerWidth < 700);
  drawChEQ && drawChEQ(); drawMainEQ && drawMainEQ();
}
window.addEventListener("resize", applyLayout);
window.addEventListener("orientationchange", () => setTimeout(applyLayout, 200));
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
$("topMic").onclick = () => send({micEnabled: !(S && S.micEnabled !== false)});
controls.push({apply: s => { const on = s.micEnabled !== false; $("topMic").classList.toggle("lit", on); $("topMic").textContent = on ? "MIC ON" : "MIC OFF"; $("topMic").title = s.micStatus || (on ? "MIC ON" : "Mic không được mở — các kênh In im lặng"); }});
$("topRec").onclick = () => {
  if (!S || !S.rec) return;
  send({action: S.rec.recording || S.rec.busy ? "recStop" : "recStart"});
};
controls.push({apply: s => {
  const r = s.rec, b = $("topRec");
  b.style.display = r ? "" : "none";
  if (!r) return;
  const live = r.recording || r.busy;
  b.classList.toggle("lit", live);
  b.disabled = !live && !r.canStart;
  b.textContent = r.recording ? "● " + Math.floor(r.elapsed / 60) + ":" + String(r.elapsed % 60).padStart(2, "0") : "● REC";
  b.title = r.error || (live ? "Bấm để dừng ghi âm" : r.canStart ? "Ghi âm: " + (r.sources.join(", ") || "—") + " · " + r.format : "Bấm START để chạy âm thanh trước khi ghi âm");
}});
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
  if (!s.channels || !s.reverb || !s.echo || !s.monitor) return;    // an older MuzicBox without the mixer
  S = s;
  controls.forEach(c => c.apply(s));
  const running = s.run === "running", busy = s.run === "starting";
  if (runPending && Date.now() > runPending.until) runPending = null;
  $("run").textContent = runPending ? "…" : busy ? "ĐANG BẬT…" : running ? "STOP" : "START";
  $("run").classList.toggle("stop", running || busy);
  $("stLab").textContent = {running: "ĐANG CHẠY", starting: "ĐANG KHỞI ĐỘNG", stopped: "ĐÃ DỪNG", failed: "LỖI"}[s.run] + (s.muted ? " · MUTED" : "");
  $("status").textContent = s.run === "failed" ? (s.runError || "") : s.rec && s.rec.error ? "● " + s.rec.error : ("▾ " + s.preset + (s.modified ? " *" : ""));
  $("dot").className = "sdot " + (running ? "on" : s.run === "failed" ? "err" : "warn");
  $("lat").textContent = s.latencyMs ? s.latencyMs.toFixed(1) + " ms" : "—";
}
function meters(m) {
  M = m;
  const cpu = m[10] || 0, cpk = m[21] ?? cpu;
  $("cpu").textContent = cpu.toFixed(cpu < 10 ? 1 : 0) + "%";
  $("cpu").style.color = cpu > 70 ? "#f55" : cpu > 50 ? "#fc3" : "";
  $("cpuFill").style.width = clamp(cpu, 0, 100) + "%";
  $("cpuPk").style.left = "calc(" + clamp(cpk, 0, 100) + "% - 1px)";
}
// Meters animate at display rate from the last frame received (~15 Hz).
(function frame(t) { t = t || performance.now(); ticks.forEach(f => f(t)); requestAnimationFrame(frame); })();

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

applyLayout();
if (PIN) checkPin(true); else showLogin("");
</script>
</body>
</html>
"""#
}
