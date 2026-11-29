// mono-4dgs page. Each run lives in runs/<id>/ (splat/, media/, counts.json) and is listed in runs.json with its facts.
// The source video is the clock; the 4D splat shows the same frame. Drag/zoom only move the splat camera.
import * as THREE from "three";
import { OrbitControls } from "three/addons/controls/OrbitControls.js";
import { SplatMesh } from "@sparkjsdev/spark";

const FPS = 30;
const $ = id => document.getElementById(id);
const coarse = matchMedia("(pointer: coarse)").matches;
const small = matchMedia("(max-width: 820px)").matches;
if (coarse) $("hint").textContent = "drag to orbit · pinch to zoom";
const smallMq = matchMedia("(max-width: 820px)");
let sizeMB = 90;
function syncLabels() {
  $("match").textContent = smallMq.matches ? "Match source" : "Match source camera";
  $("loadfull").textContent = smallMq.matches ? `Load full 4D (${sizeMB} MB)` : `Load the full 4D clip (${sizeMB} MB)`;
}
smallMq.addEventListener("change", syncLabels);

// ---------------------------------------------------------------- viewer (shared across runs)
const canvas = $("splat"), stage = $("splat-pane"), ref = $("ref"), slider = $("t");
// the views and body panes follow the source video (the clock); they re-seek only when they drift past ~1.5 frames
const followers = [$("pv-views"), $("pv-body")];
function follow(force) {
  for (const v of followers) {
    if (!v.src) continue;
    if (force || Math.abs(v.currentTime - ref.currentTime) > 0.05) v.currentTime = ref.currentTime;
    if (ref.paused && !v.paused) v.pause(); else if (!ref.paused && v.paused) v.play().catch(() => {});
  }
}
const renderer = new THREE.WebGLRenderer({ canvas, antialias: false });
renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
const scene = new THREE.Scene();
const camera = new THREE.PerspectiveCamera(40, 1, 0.01, 100);
const controls = new OrbitControls(camera, canvas);
controls.enableDamping = true;
controls.autoRotateSpeed = -1.2;
const root = new THREE.Group();
root.rotation.x = Math.PI;                                   // the plys are y-down
scene.add(root);

// framing: fit the subject (up to ~2.1 m with arms overhead, ~1.4 m wide), opening 40 degrees off the source view
const TARGET = new THREE.Vector3(0, 1.08, 0);
let touched = false;
function fitDistance() {
  const t = Math.tan(THREE.MathUtils.degToRad(camera.fov / 2));
  return Math.max(2.75 / 2 / t, 0.92 / (t * camera.aspect));
}
function openView() {
  const d = fitDistance(), a = THREE.MathUtils.degToRad(40);
  controls.target.copy(TARGET);
  camera.position.set(TARGET.x + d * Math.sin(a), TARGET.y + d * 0.10, TARGET.z + d * Math.cos(a));
  controls.update();
}
// the source camera: horizontal, straight on, at eye height
const SOURCE = { pos: new THREE.Vector3(0, 1.056, 3.65), target: new THREE.Vector3(0, 1.056, 0), fov: 40 };
function sourcePos() {
  const t = Math.tan(THREE.MathUtils.degToRad(SOURCE.fov / 2));
  return new THREE.Vector3(0, SOURCE.pos.y, Math.max(SOURCE.pos.z, 0.92 / (t * camera.aspect)));
}
function resize() {
  const r = stage.getBoundingClientRect();
  renderer.setSize(r.width, r.height, false);
  camera.aspect = r.width / r.height;
  camera.updateProjectionMatrix();
  if (!touched) openView();
}
addEventListener("resize", resize);
new ResizeObserver(resize).observe(stage);
resize();

const spinBtn = $("spin"), matchBtn = $("match");
function setSpin(on) { controls.autoRotate = on; spinBtn.setAttribute("aria-pressed", on); }
setSpin(!matchMedia("(prefers-reduced-motion: reduce)").matches);
spinBtn.onclick = () => setSpin(!controls.autoRotate);
controls.addEventListener("start", () => { touched = true; setSpin(false); matchBtn.setAttribute("aria-pressed", "false"); });
let fly = null;
matchBtn.onclick = () => {
  touched = true; setSpin(false); matchBtn.setAttribute("aria-pressed", "true");
  fly = { t0: performance.now(), p0: camera.position.clone(), q0: controls.target.clone() };
};

// ---------------------------------------------------------------- per-run state
let RUN = null, BASE = "", N = 121, frames = [], loaded = 0, shown = -1, gen = 0;
let COUNTS = [], LAST = 120, YMAX = 70000;

function show(i) {
  let j = i; while (j > 0 && !frames[j]) j--;
  if (j === shown || !frames[j]) return;
  if (shown >= 0 && frames[shown]) frames[shown].visible = false;
  frames[j].visible = true; shown = j;
}
function progress() {
  $("loaded").style.width = `${(loaded / N) * 100}%`;
  $("status").textContent = loaded < N ? `loading ${loaded} / ${N}` : `all ${N} frames`;
  $("ld-n").textContent = loaded; $("ld-of").textContent = ` / ${N}`; $("ld-bar").style.width = `${(loaded / N) * 100}%`;
  if (loaded === N) { $("ld-label").textContent = "All frames loaded"; setTimeout(() => { if (loaded === N) $("loader").classList.add("done"); }, 900); }
}
async function load(i, g) {
  const m = new SplatMesh({ url: `${BASE}splat/f${String(i).padStart(3, "0")}.splat` });
  m.visible = false; root.add(m); await m.initialized;
  if (g !== gen) { root.remove(m); m.dispose?.(); return; }   // the run changed while this frame was loading
  frames[i] = m; loaded++; progress();
}
async function loadRest(g) {
  $("loadfull").hidden = true; $("ld-label").textContent = "Frames loaded";
  for (let i = 1; i < N && g === gen; i += 4) await Promise.all([0, 1, 2, 3].filter(k => i + k < N).map(k => load(i + k, g)));
}

async function loadRun(run) {
  const g = ++gen;
  RUN = run; BASE = `runs/${run.id}/`;
  document.querySelectorAll(".run-chip").forEach(b => b.setAttribute("aria-pressed", String(b.dataset.id === run.id)));
  if (location.hash.slice(1) !== run.id) history.replaceState(null, "", `#${run.id}`);
  // facts
  $("footage").innerHTML = `Footage: <a href="${run.clip_url}">${run.clip}</a>.`;
  // drop the old splats
  for (const m of frames) if (m) { root.remove(m); m.dispose?.(); }
  frames = []; loaded = 0; shown = -1;
  $("loader").classList.remove("done"); $("ld-label").textContent = "Frames loaded";
  const meta = await (await fetch(`${BASE}splat/meta.json`)).json();
  if (g !== gen) return;
  N = meta.frames; slider.max = N - 1; sizeMB = run.mb || 90; syncLabels();
  root.position.set(-meta.center[0], 0, meta.center[2]);
  COUNTS = run.counts || [];
  try { const r = await fetch(`${BASE}counts.json`); if (r.ok) { const c = await r.json(); if (Array.isArray(c) && c.length) COUNTS = c; } } catch {}
  LAST = Math.max(COUNTS.length - 1, 1); YMAX = Math.ceil(Math.max(...COUNTS, 10000) * 1.1 / 10000) * 10000;
  ref.src = `${BASE}media/ref.mp4`; ref.currentTime = 0;
  $("pv-views").src = `${BASE}media/step2_views.mp4`; $("pv-body").src = `${BASE}media/step3_body.mp4`;
  setPlaying(true);
  progress();
  await load(0, g); if (g !== gen) return; show(0);
  if (coarse && small) { $("loadfull").hidden = false; $("loadfull").onclick = () => loadRest(g); $("status").textContent = "frame 0 only"; $("ld-label").textContent = "Frame 0 ready"; }
  else loadRest(g);
  selectStep(currentStep);
}

// ---------------------------------------------------------------- the clock: the source video
const counter = $("counter"), playBtn = $("play");
let cur = 0;
function setFrame(f) {
  cur = Math.max(0, Math.min(N - 1, f));
  slider.value = cur; slider.style.setProperty("--p", `${(cur / (N - 1)) * 100}%`);
  counter.textContent = `${String(cur).padStart(3, "0")} / ${N - 1}`;
  show(cur);
}
const hasRVFC = "requestVideoFrameCallback" in HTMLVideoElement.prototype;
if (hasRVFC) {
  const tick = (_, md) => { setFrame(Math.floor(md.mediaTime * FPS + 0.01)); follow(false); ref.requestVideoFrameCallback(tick); };
  ref.requestVideoFrameCallback(tick);
}
ref.addEventListener("seeked", () => { setFrame(Math.floor(ref.currentTime * FPS + 0.01)); follow(true); });
function setPlaying(on) {
  if (on) ref.play().catch(() => {}); else ref.pause();
  follow(true);
  playBtn.textContent = on ? "Pause" : "Play"; playBtn.setAttribute("aria-pressed", on);
}
playBtn.onclick = () => setPlaying(ref.paused);
slider.oninput = () => { setPlaying(false); ref.currentTime = (+slider.value + 0.5) / FPS; setFrame(+slider.value); };

renderer.setAnimationLoop(now => {
  if (!hasRVFC && !ref.paused) setFrame(Math.floor(ref.currentTime * FPS));
  if (fly) {
    const u = Math.min(1, (now - fly.t0) / 900), e = u < 0.5 ? 4 * u * u * u : 1 - Math.pow(-2 * u + 2, 3) / 2;
    camera.position.lerpVectors(fly.p0, sourcePos(), e);
    controls.target.lerpVectors(fly.q0, SOURCE.target, e);
    if (u >= 1) fly = null;
  }
  controls.update();
  renderer.render(scene, camera);
});

// ---------------------------------------------------------------- how it works (media from the selected run)
const vid = (src, cls) => `<figure class="frame ${cls}"><video src="${BASE}media/${src}" muted playsinline loop autoplay preload="metadata"></video></figure>`;
const STEPS = [
  { title: "Find the subject", cls: "", html: () => vid("step1_src.mp4", "portrait") + vid("step1_mask.mp4", "portrait"),
    text: "<b>SAM 3</b> masks the subject in all 121 frames from the text prompt “person”. The white box is the training crop: the tightest 9:16 window that holds the subject in every frame." },
  { title: "48 synced views", cls: "", html: () => `<div class="wide-wrap"><div class="wide-scroll">${vid("step2_views.mp4", "")}</div><p class="scroll-hint">Swipe for all 16 views →</p></div>`,
    text: "<b>4DAnyone</b> generates 16 angles × 3 heights = 48 camera views from the one video, all in sync, frame for frame. One ring of 16 is shown." },
  { title: "Fit the body", cls: "", html: () => `<div class="wide-wrap"><div class="wide-scroll">${vid("step3_body.mp4", "")}</div><p class="scroll-hint">Swipe for side &amp; back →</p></div>`,
    text: "A body fit (<b>GVHMR + SMPL-X</b>) gives one skeleton, seen here from the front, 45°, the side and the back. The trainer uses it to carry the splat from frame to frame." },
  { title: "A splat for every frame", cls: "", html: () => vid("step4_dots.mp4", "portrait") +
      `<div class="graphbox"><div class="readout" id="readout"></div><div class="readout-sub" id="readout-sub">GAUSSIANS · FRAME 000</div><svg class="graph" id="graph" viewBox="0 0 600 300" role="img" aria-label="Gaussians per frame"></svg></div>`,
    text: "<b>Splatfacto</b> on <b>gsplat</b> trains one splat per frame. Frame 0 trains from scratch for 30,000 steps; every frame after starts from the last and trains for 2,000. Stale splats fade out every frame, so the count holds flat across the clip. Each dot is one gaussian." },
  { title: "Walk all the way round", cls: "single", html: () => vid("step5_orbit.mp4", "portrait"),
    text: "The finished orbit render, 1080×1920, with in-between frames from <b>RIFE</b>. Or drag it yourself, <a class=\"inline\" href=\"#top\">up top ↑</a>" },
];
const stageEl = $("step-stage");
let graphRaf = 0, currentStep = 0;
function drawGraph(svg, upto) {
  const X = i => 48 + (i / LAST) * 540, Y = v => 270 - (v / YMAX) * 250;
  const pts = n => COUNTS.slice(0, n + 1).map((v, i) => `${X(i).toFixed(1)},${Y(v).toFixed(1)}`).join(" ");
  const ticks = [0, Math.round(YMAX / 2), YMAX].map(v => `<line x1="48" x2="588" y1="${Y(v)}" y2="${Y(v)}" stroke="#1f1f1f"/><text x="40" y="${Y(v) + 4}" text-anchor="end">${v ? Math.round(v / 1000) + "k" : 0}</text>`).join("");
  const xt = [0, 0.25, 0.5, 0.75, 1].map(q => Math.round(q * LAST)).map(i => `<text x="${X(i)}" y="292" text-anchor="middle">${i}</text>`).join("");
  svg.innerHTML = `${ticks}${xt}<polyline points="${pts(LAST)}" fill="none" stroke="#333" stroke-width="2"/>
    <polyline points="${pts(upto)}" fill="none" stroke="#C8FF00" stroke-width="3" stroke-linejoin="round"/>
    <circle cx="${X(upto)}" cy="${Y(COUNTS[upto] || 0)}" r="6" fill="#C8FF00"/>`;
}
function selectStep(k) {
  currentStep = k;
  cancelAnimationFrame(graphRaf);
  document.querySelectorAll(".step-tab").forEach((b, i) => b.setAttribute("aria-selected", i === k));
  const s = STEPS[k];
  stageEl.className = `step-stage ${s.cls}`;
  stageEl.innerHTML = s.html();
  $("step-title").textContent = s.title;
  $("step-text").innerHTML = s.text;
  const vids = [...stageEl.querySelectorAll("video")];
  if (vids.length === 2 && k === 0) {                         // keep the pair on one clock
    const [a, b] = vids;
    a.addEventListener("timeupdate", () => { if (Math.abs(b.currentTime - a.currentTime) > 0.05) b.currentTime = a.currentTime; });
  }
  if (k === 3 && COUNTS.length) {
    const v = vids[0], svg = $("graph");
    const loop = () => {
      const f = Math.min(LAST, Math.floor(v.currentTime * FPS));
      drawGraph(svg, f);
      $("readout").textContent = (COUNTS[f] || 0).toLocaleString("en-US");
      $("readout-sub").textContent = `GAUSSIANS · FRAME ${String(f).padStart(3, "0")} / ${LAST}`;
      graphRaf = requestAnimationFrame(loop);
    };
    loop();
  }
}
document.querySelectorAll(".step-tab").forEach((b, i) => b.onclick = () => selectStep(i));

// ---------------------------------------------------------------- runs
const RUNS = (await (await fetch("runs.json")).json()).runs;
const chips = $("runs");
chips.innerHTML = RUNS.map(r => `<button class="run-chip" type="button" data-id="${r.id}" aria-pressed="false">${r.label}</button>`).join("");
chips.hidden = RUNS.length < 2;
// the cost line under "Built to run on one rented GPU" covers whichever runs this page shows
const costs = RUNS.map(r => parseFloat(r.cost)).filter(x => x > 0);
if (costs.length) $("cost-range").textContent = costs.length > 1
  ? `$${Math.min(...costs).toFixed(2)} to $${Math.max(...costs).toFixed(2)}` : `$${costs[0].toFixed(2)}`;
chips.querySelectorAll(".run-chip").forEach(b => b.onclick = () => { const r = RUNS.find(x => x.id === b.dataset.id); if (r && r !== RUN) loadRun(r); });
addEventListener("hashchange", () => { const r = RUNS.find(x => x.id === location.hash.slice(1)); if (r && r !== RUN) loadRun(r); });
loadRun(RUNS.find(x => x.id === location.hash.slice(1)) || RUNS[0]);

// ---------------------------------------------------------------- "Try another clip": the arrow from the panes to the chips
// Plays once, just after the first clip finishes its first full playthrough, drawn over the source / views / body panes
// (never over the splat). Not at all with reduced motion, a single run, or once someone has already switched clip.
(() => {
  const svg = $("cta-overlay"), path = $("cta-path"), head = $("cta-head"), label = $("cta-label"), pill = $("cta-pill");
  if (RUNS.length < 2 || matchMedia("(prefers-reduced-motion: reduce)").matches) return;
  const panes = document.querySelector(".panes");
  let switched = false, last = 0, poll = 0;
  chips.addEventListener("click", () => { switched = true; clearInterval(poll); svg.classList.remove("run"); chips.classList.remove("cta-pulse"); });
  function play() {
    const sX = scrollX, sY = scrollY, W = innerWidth;
    svg.style.height = document.documentElement.scrollHeight + "px";
    const r = el => { const q = el.getBoundingClientRect(); return { left: q.left + sX, top: q.top + sY, width: q.width, height: q.height }; };
    const f = r(panes), end = r(chips.lastElementChild);
    const sx = f.left + f.width * 0.5, sy = f.top + f.height * (W < 800 ? 0.62 : 0.55);
    const ex = end.left + end.width + 14, ey = end.top + end.height / 2;
    const d = `M${sx},${sy} C${sx},${sy - (sy - ey) * 0.8} ${ex + Math.max(50, (sx - ex) * 0.5)},${ey} ${ex},${ey}`;
    path.setAttribute("d", d);
    const L = path.getTotalLength(), p1 = path.getPointAtLength(L), p0 = path.getPointAtLength(Math.max(0, L - 2));
    const a = Math.atan2(p1.y - p0.y, p1.x - p0.x), k = 20, s = 0.55;
    head.setAttribute("d", `M${p1.x - k * Math.cos(a - s)},${p1.y - k * Math.sin(a - s)} L${p1.x},${p1.y} L${p1.x - k * Math.cos(a + s)},${p1.y - k * Math.sin(a + s)}`);
    label.setAttribute("x", sx); label.setAttribute("y", sy + 34); label.setAttribute("text-anchor", "middle");
    let bb = label.getBBox(); const shift = Math.min(0, sX + W - 16 - (bb.x + bb.width)) + Math.max(0, sX + 16 - bb.x);
    label.setAttribute("x", sx + shift); bb = label.getBBox();
    pill.setAttribute("x", bb.x - 16); pill.setAttribute("y", bb.y - 10); pill.setAttribute("width", bb.width + 32); pill.setAttribute("height", bb.height + 20);
    svg.classList.remove("run"); path.style.strokeDasharray = path.style.strokeDashoffset = L; void svg.getBoundingClientRect();
    svg.classList.add("run"); chips.classList.add("cta-pulse"); setTimeout(() => chips.classList.remove("cta-pulse"), 3400);
  }
  // the first playthrough is done when the clock wraps from the last frames back to the start
  poll = setInterval(() => {
    if (switched) return clearInterval(poll);
    if (last > N - 8 && cur < 8) { clearInterval(poll); play(); }
    last = cur;
  }, 100);
  addEventListener("resize", () => svg.classList.remove("run"));
})();
