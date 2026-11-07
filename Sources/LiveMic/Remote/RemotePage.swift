// The browser remote: one self-contained page (no external files, works offline on the LAN).
// Phone-first layout; on a tablet the cards flow into two columns.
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
<meta name="theme-color" content="#16181b">
<title>LiveMic Remote</title>
<style>
:root{--bg:#16181b;--card:#22252a;--edge:#ffffff14;--lab:#ffffff8c;--val:#ffffffeb;
--input:#f2bf40;--hpf:#4dcccc;--gate:#59bff2;--pre:#ff9940;--fb:#fa7359;--tune:#bf8cff;--eq:#73d966;
--comp:#6699ff;--dly:#facc4d;--rev:#59d9bf;--main:#f2596b}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
html,body{margin:0;background:var(--bg);color:var(--val);font:15px/1.3 -apple-system,system-ui,Roboto,sans-serif}
body{padding:calc(8px + env(safe-area-inset-top)) 10px calc(24px + env(safe-area-inset-bottom))}
header{display:flex;align-items:center;gap:8px;position:sticky;top:0;z-index:5;background:var(--bg);padding:6px 0 8px}
header h1{font-size:17px;font-weight:900;color:var(--main);margin:0;letter-spacing:.5px}
.dot{width:10px;height:10px;border-radius:50%;background:#666;flex:none}
.dot.on{background:#3c3}.dot.warn{background:#f93}.dot.err{background:#e33}
#status{font-size:12px;color:var(--lab);flex:1;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
button{font:inherit;color:inherit;border:0;border-radius:10px;background:#ffffff14;padding:10px 12px;font-weight:700;cursor:pointer;touch-action:manipulation}
button:active{filter:brightness(1.3)}
button.lit{color:#000}
#run{min-width:84px;background:#2a2;color:#000}#run.stop{background:#555;color:#fff}
.grid{display:grid;gap:10px;grid-template-columns:1fr;max-width:1100px;margin:0 auto}
@media(min-width:760px){.grid{grid-template-columns:1fr 1fr}}
.card{background:var(--card);border:1px solid var(--edge);border-radius:14px;padding:12px}
.card h2{margin:0 0 10px;font-size:13px;letter-spacing:1px;color:var(--lab);display:flex;justify-content:space-between;align-items:center}
.row{display:flex;gap:8px;align-items:center}
.big{flex:1;font-size:17px;padding:16px 8px}
#mute.lit{background:var(--main)}#panic{background:#5a1a1f;color:#fbb}
.meter{height:14px;background:#000a;border-radius:4px;position:relative;overflow:hidden;margin:4px 0}
.meter i{position:absolute;left:0;top:0;bottom:0;background:linear-gradient(90deg,#2b2 0,#2b2 70%,#ec3 85%,#e33 97%)}
.meter b{position:absolute;top:0;bottom:0;width:2px;background:#fff}
.meter.gr i{left:auto;right:0;background:var(--c,#69f)}
.ml{display:flex;justify-content:space-between;font-size:11px;color:var(--lab)}
.clip{color:#e33;font-weight:800}
.ctl{margin:10px 0 2px}
.ctl .ml span:last-child{color:var(--val);font-variant-numeric:tabular-nums}
input[type=range]{-webkit-appearance:none;appearance:none;width:100%;height:36px;background:transparent;margin:0;touch-action:none}
input[type=range]::-webkit-slider-runnable-track{height:8px;border-radius:4px;background:linear-gradient(90deg,var(--c,#888) var(--p,0%),#ffffff1f var(--p,0%))}
input[type=range]::-webkit-slider-thumb{-webkit-appearance:none;width:30px;height:30px;margin-top:-11px;border-radius:50%;background:#eee;border:2px solid var(--c,#888);box-shadow:0 1px 4px #0008}
input[type=range]::-moz-range-track{height:8px;border-radius:4px;background:#ffffff1f}
input[type=range]::-moz-range-progress{height:8px;border-radius:4px;background:var(--c,#888)}
input[type=range]::-moz-range-thumb{width:28px;height:28px;border-radius:50%;background:#eee;border:2px solid var(--c,#888)}
.blk{border-top:1px solid var(--edge);padding:8px 0}
.blk:first-of-type{border-top:0}
.bh{display:flex;align-items:center;gap:10px}
.led{width:46px;height:30px;border-radius:8px;background:#ffffff12;flex:none;padding:0;font-size:11px}
.led.lit{background:var(--c)}
.bn{flex:1;font-weight:800;font-size:15px;padding:6px 0;cursor:pointer}
.ro{font-size:12px;color:var(--lab);font-variant-numeric:tabular-nums;text-align:right}
.chev{color:var(--lab);width:20px;text-align:center;transition:transform .15s}
.blk.open .chev{transform:rotate(90deg)}
.bb{display:none;padding:2px 2px 6px}
.blk.open .bb{display:block}
.seg{display:flex;gap:6px;flex-wrap:wrap;margin:8px 0}
.seg button{flex:1;padding:9px 4px;font-size:13px;min-width:40px}
.seg button.lit{background:var(--c)}
select{font:inherit;color:var(--val);background:#ffffff14;border:0;border-radius:10px;padding:11px;flex:1;min-width:0}
.note{font-size:12px;color:var(--lab);margin-top:6px}
#login{position:fixed;inset:0;background:#000d;display:none;align-items:center;justify-content:center;z-index:20}
#login.show{display:flex}
#login .card{width:min(320px,90vw);text-align:center}
#pin{font-size:34px;letter-spacing:12px;text-align:center;width:100%;background:#000;color:#fff;border:1px solid #444;border-radius:10px;padding:10px}
#loginMsg{color:#f88;min-height:20px;font-size:13px;margin:8px 0}
#off{position:fixed;left:0;right:0;bottom:0;background:#a22;color:#fff;text-align:center;padding:10px;font-weight:700;display:none;z-index:10}
#off.show{display:block}
</style>
</head>
<body>
<header>
  <span class="dot" id="dot"></span><h1>LIVEMIC</h1><span id="status">Đang kết nối…</span>
  <button id="run">START</button>
</header>

<div class="grid">
  <section class="card" style="--c:var(--main)">
    <h2>MAIN <span id="lat"></span></h2>
    <div class="row"><button class="big" id="mute">MUTE</button><button class="big" id="panic">PANIC</button></div>
    <div class="ml" style="margin-top:10px"><span>VÀO (mic)</span><span id="inv">—</span></div>
    <div class="meter"><i id="inm"></i><b id="inp"></b></div>
    <div class="ml"><span>RA (loa)</span><span id="outv">—</span></div>
    <div class="meter"><i id="outm"></i><b id="outp"></b></div>
    <div id="masterCtl"></div>
  </section>

  <section class="card" style="--c:var(--input)">
    <h2>CH 1 · MIC <button id="chmute" style="padding:6px 14px;--c:#e33">MUTE KÊNH</button></h2>
    <div id="chCtl"></div>
  </section>

  <section class="card" id="blocks">
    <h2>XỬ LÝ <span style="font-weight:400">chạm tên khối để mở</span></h2>
  </section>

  <section class="card" style="--c:#fff">
    <h2>PRESET / SCENE <span id="mod" style="color:#f93"></span></h2>
    <div class="row" id="presetRow"></div>
    <div class="note">Fader, MUTE và MASTER không nằm trong preset — nạp preset không làm loa to lên.</div>
  </section>
</div>

<div id="login"><div class="card">
  <h2 style="justify-content:center">NHẬP PIN</h2>
  <div class="note" style="margin-bottom:10px">PIN hiện trên máy Mac: trang SETUP → Điều khiển từ xa</div>
  <input id="pin" inputmode="numeric" maxlength="4" autocomplete="off">
  <div id="loginMsg"></div>
  <button class="big" id="pinOk" style="width:100%;background:var(--main);color:#000">VÀO</button>
</div></div>
<div id="off">Mất kết nối với máy Mac — âm thanh vẫn chạy bình thường. Đang kết nối lại…</div>

<script>
"use strict";
const $ = id => document.getElementById(id);
let PIN = localStorage.getItem("livemic.pin") || "";
let S = null;            // last RemoteState
let es = null;
const controls = [];     // {apply(state)}

// ---------- tapers (slider position 0..1000 ↔ value) ----------
const lin = (lo, hi) => ({to: v => (v - lo) / (hi - lo), from: p => lo + p * (hi - lo)});
const logT = (lo, hi) => ({to: v => Math.log(v / lo) / Math.log(hi / lo), from: p => lo * Math.pow(hi / lo, p)});
const pts = P => ({
  to: v => { if (v <= P[0][0]) return P[0][1]; for (let i = 1; i < P.length; i++) if (v <= P[i][0]) { const a = P[i-1], b = P[i]; return a[1] + (b[1]-a[1]) * (v-a[0]) / (b[0]-a[0]); } return 1; },
  from: p => { if (p <= P[0][1]) return P[0][0]; for (let i = 1; i < P.length; i++) if (p <= P[i][1]) { const a = P[i-1], b = P[i]; return a[0] + (b[0]-a[0]) * (p-a[1]) / (b[1]-a[1]); } return P[P.length-1][0]; }
});
const CH_T = pts([[-90,0],[-60,.06],[-40,.18],[-30,.30],[-20,.45],[-10,.62],[-5,.71],[0,.80],[5,.90],[10,1]]);
const MA_T = pts([[-60,0],[-50,.08],[-40,.20],[-30,.35],[-20,.55],[-10,.76],[-5,.88],[0,1]]);

const get = (o, path) => path.split(".").reduce((a, k) => a == null ? a : a[k], o);
const nest = (path, v) => path.split(".").reduceRight((acc, k) => ({[k]: acc}), v);
const merge = (a, b) => { for (const k in b) { if (b[k] && typeof b[k] === "object" && !Array.isArray(b[k]) && a[k] && typeof a[k] === "object") merge(a[k], b[k]); else a[k] = b[k]; } return a; };

// ---------- sending (one request in flight; slider moves are merged) ----------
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

// ---------- controls ----------
function fmtDb(v) { return v <= -89.5 ? "−∞" : (v > 0 ? "+" : "") + v.toFixed(1) + " dB"; }
function slider(parent, o) {
  // o: {label, path | get/set, min, max, step, taper, fmt, c}
  const t = o.taper || lin(o.min, o.max);
  const wrap = document.createElement("div"); wrap.className = "ctl";
  if (o.c) wrap.style.setProperty("--c", o.c);
  wrap.innerHTML = `<div class="ml"><span>${o.label}</span><span></span></div><input type="range" min="0" max="1000">`;
  parent.appendChild(wrap);
  const inp = wrap.querySelector("input"), val = wrap.querySelector(".ml span:last-child");
  let busyUntil = 0, cur = null;
  const fmt = o.fmt || (v => v.toFixed(o.step < 1 ? 1 : 0) + (o.unit || ""));
  const show = v => { val.textContent = fmt(v); const p = Math.max(0, Math.min(1, t.to(v))); inp.value = Math.round(p * 1000); inp.style.setProperty("--p", (p * 100) + "%"); };
  inp.addEventListener("input", () => {
    busyUntil = Date.now() + 800;
    let v = t.from(inp.value / 1000);
    if (o.step) v = Math.round(v / o.step) * o.step;
    v = Math.max(o.min, Math.min(o.max, v));
    if (v === cur) return; cur = v;
    val.textContent = fmt(v); inp.style.setProperty("--p", (inp.value / 10) + "%");
    o.path ? setting(o.path, v) : o.set(v);
  });
  // Double-tap the label = default value.
  if (o.def !== undefined) wrap.querySelector(".ml").addEventListener("dblclick", () => { show(o.def); o.path ? setting(o.path, o.def) : o.set(o.def); });
  controls.push({apply: s => { if (Date.now() < busyUntil) return; const v = o.path ? get(s.settings, o.path) : o.get(s); if (v !== undefined) { cur = v; show(v); } }});
  return wrap;
}
function seg(parent, items, isLit, onTap, c) {
  const box = document.createElement("div"); box.className = "seg"; if (c) box.style.setProperty("--c", c);
  const btns = items.map(([id, label]) => { const b = document.createElement("button"); b.textContent = label; b.onclick = () => onTap(id); box.appendChild(b); return [id, b]; });
  parent.appendChild(box);
  controls.push({apply: s => btns.forEach(([id, b]) => b.classList.toggle("lit", isLit(s, id)))});
}
function picker(parent, getItems, getVal, onPick) {
  const sel = document.createElement("select"); parent.appendChild(sel);
  let busy = 0, sig = "";
  sel.onfocus = () => busy = Date.now() + 60000;
  sel.onblur = () => { if (busy > Date.now() + 3000) busy = 0; };
  sel.onchange = () => { busy = Date.now() + 3000; onPick(sel.value); };
  controls.push({apply: s => {
    const items = getItems(s), k = JSON.stringify(items);
    if (k !== sig) { sig = k; sel.innerHTML = ""; items.forEach(([id, label]) => { const op = document.createElement("option"); op.value = id; op.textContent = label; sel.appendChild(op); }); }
    const v = String(getVal(s));
    if (busy && v === sel.value) busy = 0;   // server confirmed the pick
    if (Date.now() > busy) sel.value = v;
  }});
  return sel;
}

// MAIN
slider($("masterCtl"), {label: "MASTER", min: -60, max: 0, step: 0.5, taper: MA_T, c: "var(--main)", fmt: v => v.toFixed(1) + " dB", get: s => s.masterDb, set: v => send({masterDb: v})});
$("mute").onclick = () => send({muted: !(S && S.muted)});
$("panic").onclick = () => send({action: "panic"});
let runPending = null;   // {from: run state when tapped, until: ms}
$("run").onclick = () => {
  if (!S || (runPending && Date.now() < runPending.until)) return;
  const stopping = S.run === "running" || S.run === "starting";
  runPending = {from: S.run, until: Date.now() + 10000};
  $("run").textContent = "…";
  send({action: stopping ? "stop" : "start"});
};

// CHANNEL
const ch = $("chCtl");
slider(ch, {label: "GAIN", path: "inputGainDb", min: -12, max: 24, step: 0.5, def: 0, c: "var(--input)", fmt: v => (v > 0 ? "+" : "") + v.toFixed(1) + " dB"});
slider(ch, {label: "FADER KÊNH", min: -90, max: 10, step: 0.5, def: 0, taper: CH_T, c: "var(--input)", fmt: fmtDb, get: s => s.channelDb, set: v => send({channelDb: v})});
slider(ch, {label: "FX1 DELAY (mix)", path: "delay.mixPercent", min: 0, max: 60, step: 1, def: 12, unit: " %", c: "var(--dly)"});
slider(ch, {label: "FX2 REVERB (mix)", path: "reverb.mixPercent", min: 0, max: 80, step: 1, def: 10, unit: " %", c: "var(--rev)"});
$("chmute").onclick = () => send({channelMuted: !(S && S.channelMuted)});

// BLOCKS
const NOTE = ["C","C♯","D","E♭","E","F","F♯","G","A♭","A","B♭","B"];
const noteName = m => m < 0 ? "—" : NOTE[((Math.round(m) % 12) + 12) % 12] + (Math.floor(Math.round(m) / 12) - 1);
let M = [];
const readouts = [];
function block(name, c, enPath, readout, build) {
  const el = document.createElement("div"); el.className = "blk"; el.style.setProperty("--c", c);
  el.innerHTML = `<div class="bh"><button class="led">ON</button><div class="bn">${name}</div><div class="ro"></div><div class="chev">›</div></div><div class="bb"></div>`;
  $("blocks").appendChild(el);
  const led = el.querySelector(".led"), ro = el.querySelector(".ro");
  led.onclick = () => setting(enPath, !(S && get(S.settings, enPath)));
  const open = () => { el.classList.toggle("open"); localStorage.setItem("livemic.open." + name, el.classList.contains("open") ? "1" : ""); };
  el.querySelector(".bn").onclick = open; el.querySelector(".chev").onclick = open; ro.onclick = open;
  if (localStorage.getItem("livemic.open." + name)) el.classList.add("open");
  build(el.querySelector(".bb"), c);
  controls.push({apply: s => { const on = !!get(s.settings, enPath); led.classList.toggle("lit", on); led.textContent = on ? "ON" : "OFF"; }});
  readouts.push(() => { if (S) ro.textContent = readout(S, M); });
}
const db1 = v => (v > 0 ? "+" : "") + v.toFixed(1) + " dB";
block("HPF", "var(--hpf)", "highPass.enabled", s => Math.round(s.settings.highPass.frequency) + " Hz", (b, c) => {
  slider(b, {label: "Tần số cắt", path: "highPass.frequency", min: 60, max: 200, step: 1, def: 100, taper: logT(60, 200), unit: " Hz", c});
});
block("GATE", "var(--gate)", "gate.enabled", (s, m) => !s.settings.gate.enabled ? "—" : (m[6] ? "MỞ" : "ĐÓNG"), (b, c) => {
  slider(b, {label: "Ngưỡng mở", path: "gate.thresholdDb", min: -80, max: -20, step: 0.5, def: -55, unit: " dB", c});
  slider(b, {label: "Range (giảm khi đóng)", path: "gate.rangeDb", min: -60, max: -6, step: 1, def: -30, unit: " dB", c});
});
block("PRE COMP", "var(--pre)", "preampComp.enabled", (s, m) => s.settings.preampComp.enabled ? "GR " + (m[4] || 0).toFixed(1) : "—", (b, c) => {
  slider(b, {label: "COMP (lượng nén)", path: "preampComp.amountPercent", min: 0, max: 100, step: 1, def: 40, unit: " %", c});
  slider(b, {label: "OUTPUT", path: "preampComp.outputDb", min: -12, max: 12, step: 0.5, def: 0, fmt: db1, c});
  seg(b, [[false, "OPTO (êm)"], [true, "FAST (bắt đỉnh)"]], (s, id) => s.settings.preampComp.fast === id, id => setting("preampComp.fast", id), c);
  const g = document.createElement("div"); g.innerHTML = `<div class="ml"><span>Giảm (GR)</span><span></span></div><div class="meter gr" style="--c:var(--pre)"><i></i></div>`; b.appendChild(g);
  readouts.push(() => { const v = Math.min(20, -(M[4] || 0)); g.querySelector("i").style.width = (v / 20 * 100) + "%"; g.querySelector("span:last-child").textContent = (M[4] || 0).toFixed(1) + " dB"; });
});
block("CHỐNG HÚ", "var(--fb)", "feedback.enabled", (s, m) => s.learning ? "ĐANG HỌC" : (m[13] || 0) + "+" + (m[14] || 0) + " notch", (b) => {
  const r = document.createElement("div"); r.className = "row"; b.appendChild(r);
  const learn = document.createElement("button"); learn.className = "big"; r.appendChild(learn);
  const reset = document.createElement("button"); reset.textContent = "Xoá notch động"; r.appendChild(reset);
  learn.onclick = () => send({action: S && S.learning ? "stopLearn" : "learn"});
  reset.onclick = () => send({action: "resetNotches"});
  controls.push({apply: s => { learn.textContent = s.learning ? "DỪNG HỌC" : "RING OUT (học hú)"; learn.style.background = s.learning ? "#e33" : ""; }});
  const n = document.createElement("div"); n.className = "note";
  n.textContent = "Ring out: mute bớt khán giả, tăng MASTER từ từ tới khi bắt đầu hú — máy tự đặt notch. Xong bấm DỪNG HỌC."; b.appendChild(n);
});
block("TUNE", "var(--tune)", "autotune.enabled", (s, m) => !s.settings.autotune.enabled ? (s.settings.autotune.hardTune ? "HARD" : "—") : (m[7] > 0 ? noteName(m[8]) + " " + (m[9] > 0 ? "+" : "") + Math.round(m[9]) + "¢" : "—"), (b, c) => {
  seg(b, NOTE.map((n, i) => [i, n]), (s, id) => s.settings.autotune.key === id, id => setting("autotune.key", id), c);
  const r = document.createElement("div"); r.className = "row"; b.appendChild(r);
  picker(r, s => s.scales, s => s.settings.autotune.scale, v => setting("autotune.scale", v));
  slider(b, {label: "Retune (0 = robot)", path: "autotune.retuneMs", min: 0, max: 400, step: 1, def: 40, unit: " ms", c});
  slider(b, {label: "Amount", path: "autotune.amountPercent", min: 0, max: 100, step: 1, def: 100, unit: " %", c});
  seg(b, [[false, "Thường"], [true, "HARD TUNE (rap)"]], (s, id) => s.settings.autotune.hardTune === id, id => setting("autotune.hardTune", id), c);
});
block("EQ", "var(--eq)", "eq.enabled", s => [s.settings.eq.lowGainDb, s.settings.eq.midGainDb, s.settings.eq.highGainDb].map(v => (v > 0 ? "+" : "") + v.toFixed(0)).join(" "), (b, c) => {
  slider(b, {label: "LOW (trầm)", path: "eq.lowGainDb", min: -12, max: 12, step: 0.5, def: 0, fmt: db1, c});
  slider(b, {label: "MID (giữa)", path: "eq.midGainDb", min: -12, max: 12, step: 0.5, def: 0, fmt: db1, c});
  slider(b, {label: "Tần số MID", path: "eq.midFrequency", min: 250, max: 8000, step: 10, def: 2500, taper: logT(250, 8000), fmt: v => v >= 1000 ? (v / 1000).toFixed(1) + " kHz" : Math.round(v) + " Hz", c});
  slider(b, {label: "HIGH (trong)", path: "eq.highGainDb", min: -12, max: 12, step: 0.5, def: 0, fmt: db1, c});
  const flat = document.createElement("button"); flat.textContent = "FLAT (về 0)"; flat.style.marginTop = "8px"; b.appendChild(flat);
  flat.onclick = () => send({settings: {eq: {lowGainDb: 0, midGainDb: 0, highGainDb: 0}}});
});
block("COMP", "var(--comp)", "compressor.enabled", (s, m) => s.settings.compressor.enabled ? "GR " + (m[5] || 0).toFixed(1) : "—", (b, c) => {
  slider(b, {label: "Ngưỡng", path: "compressor.thresholdDb", min: -40, max: 0, step: 0.5, def: -24, unit: " dB", c});
  slider(b, {label: "Ratio", path: "compressor.ratio", min: 1, max: 20, step: 0.1, def: 3, taper: logT(1, 20), fmt: v => v.toFixed(1) + ":1", c});
  slider(b, {label: "Makeup", path: "compressor.makeupGainDb", min: 0, max: 20, step: 0.5, def: 3, fmt: db1, c});
  const g = document.createElement("div"); g.innerHTML = `<div class="ml"><span>Giảm (GR)</span><span></span></div><div class="meter gr" style="--c:var(--comp)"><i></i></div>`; b.appendChild(g);
  readouts.push(() => { const v = Math.min(20, -(M[5] || 0)); g.querySelector("i").style.width = (v / 20 * 100) + "%"; g.querySelector("span:last-child").textContent = (M[5] || 0).toFixed(1) + " dB"; });
});
block("DELAY", "var(--dly)", "delay.enabled", s => Math.round(s.settings.delay.timeMs) + " ms", (b, c) => {
  slider(b, {label: "Thời gian", path: "delay.timeMs", min: 20, max: 1000, step: 5, def: 180, taper: logT(20, 1000), unit: " ms", c});
  slider(b, {label: "Feedback (lặp)", path: "delay.feedbackPercent", min: 0, max: 90, step: 1, def: 20, unit: " %", c});
  slider(b, {label: "Mix", path: "delay.mixPercent", min: 0, max: 60, step: 1, def: 12, unit: " %", c});
});
block("REVERB", "var(--rev)", "reverb.enabled", s => { const p = (s.reverbPresets || []).find(x => x[0] === s.settings.reverb.preset); return p ? p[1] : ""; }, (b, c) => {
  const r = document.createElement("div"); r.className = "row"; b.appendChild(r);
  picker(r, s => s.reverbPresets, s => s.settings.reverb.preset, v => setting("reverb.preset", v));
  slider(b, {label: "Mix", path: "reverb.mixPercent", min: 0, max: 80, step: 1, def: 10, unit: " %", c});
});

// PRESET
// Choosing a preset loads it right away, like the SCENE picker on the Mac.
picker($("presetRow"), s => s.presets.map(n => [n, n]), s => s.preset, v => send({preset: v}));

// ---------- state & meters ----------
let REV = -1, BOOT = "";
function applyState(s) {
  if (s.boot !== BOOT) { BOOT = s.boot; REV = -1; }   // app restarted: counter starts over
  if (s.rev < REV) return;                           // older than what we already show
  REV = s.rev;
  if (runPending && s.run !== runPending.from) runPending = null;
  S = s;
  controls.forEach(c => c.apply(s));
  $("mute").classList.toggle("lit", s.muted); $("mute").textContent = s.muted ? "MUTED — chạm để mở" : "MUTE";
  $("chmute").classList.toggle("lit", s.channelMuted); $("chmute").style.background = s.channelMuted ? "#e33" : "";
  const running = s.run === "running", busy = s.run === "starting";
  if (runPending && Date.now() > runPending.until) runPending = null;
  $("run").textContent = runPending ? "…" : busy ? "ĐANG BẬT…" : running ? "STOP" : "START";
  $("run").classList.toggle("stop", running || busy);
  const label = {running: "Đang chạy", starting: "Đang khởi động…", stopped: "Đã dừng", failed: "Lỗi: " + (s.runError || "")}[s.run];
  $("status").textContent = label + " · " + s.input + " → " + s.output;
  $("dot").className = "dot " + (running ? "on" : s.run === "failed" ? "err" : "warn");
  $("lat").textContent = s.latencyMs ? "trễ " + s.latencyMs.toFixed(1) + " ms" : "";
  $("mod").textContent = s.modified ? "đã sửa" : "";
  readouts.forEach(f => f());
}
const pct = db => Math.max(0, Math.min(100, (db + 60) / 60 * 100));
function meters(m) {
  M = m;
  $("inm").style.width = pct(m[1]) + "%"; $("inp").style.left = pct(m[0]) + "%";
  $("outm").style.width = pct(m[3]) + "%"; $("outp").style.left = pct(m[2]) + "%";
  $("inv").innerHTML = (m[0] <= -89 ? "−∞" : m[0].toFixed(1)) + " dB" + (m[11] ? ' <span class="clip">CLIP</span>' : "");
  $("outv").innerHTML = (m[2] <= -89 ? "−∞" : m[2].toFixed(1)) + " dB" + (m[12] ? ' <span class="clip">CLIP</span>' : "");
  readouts.forEach(f => f());
}

// ---------- connection ----------
let lastMsg = 0;
function connect() {
  if (es) es.close();
  es = new EventSource("/api/events?pin=" + encodeURIComponent(PIN));
  es.addEventListener("s", e => { lastMsg = Date.now(); $("off").classList.remove("show"); applyState(JSON.parse(e.data)); });
  es.addEventListener("m", e => { lastMsg = Date.now(); $("off").classList.remove("show"); meters(JSON.parse(e.data)); });
  es.addEventListener("auth", () => { es.close(); showLogin("PIN đã đổi trên máy Mac"); });
  es.onerror = () => { $("dot").className = "dot err"; $("off").classList.add("show"); };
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
if (PIN) checkPin(true); else showLogin("");
</script>
</body>
</html>
"""#
}
