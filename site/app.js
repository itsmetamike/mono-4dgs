// mono-4dgs page: the source video is the clock; the 4D splat shows the same frame. Drag/zoom only move the splat camera.
import * as THREE from "three";
import { OrbitControls } from "three/addons/controls/OrbitControls.js";
import { SplatMesh } from "@sparkjsdev/spark";

const FPS = 30;
const $ = id => document.getElementById(id);
const coarse = matchMedia("(pointer: coarse)").matches;
const small = matchMedia("(max-width: 820px)").matches;
if (coarse) $("hint").textContent = "drag to orbit · pinch to zoom";
const smallMq = matchMedia("(max-width: 820px)");
function syncLabels() {
  $("match").textContent = smallMq.matches ? "Match source" : "Match source camera";
  $("loadfull").textContent = smallMq.matches ? "Load full 4D (90 MB)" : "Load the full 4D clip (90 MB)";
}
syncLabels();
smallMq.addEventListener("change", syncLabels);
const refBox = $("ref-box"), refToggle = $("ref-toggle");
refToggle.onclick = () => {
  const closed = refBox.classList.toggle("collapsed");
  refToggle.textContent = closed ? "Source" : "×";
  refToggle.setAttribute("aria-label", closed ? "Show source video" : "Hide source video");
  refToggle.setAttribute("aria-expanded", String(!closed));
};

// ---------------------------------------------------------------- viewer
const meta = await (await fetch("splat/meta.json")).json();
const N = meta.frames;
const canvas = $("splat"), stage = $("stage"), ref = $("ref"), slider = $("t");
slider.max = N - 1;
const renderer = new THREE.WebGLRenderer({ canvas, antialias: false });
renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
const scene = new THREE.Scene();
const camera = new THREE.PerspectiveCamera(40, 1, 0.01, 100);
const controls = new OrbitControls(camera, canvas);
controls.enableDamping = true;
controls.autoRotateSpeed = -1.2;
const root = new THREE.Group();
root.rotation.x = Math.PI;                                   // the plys are y-down
root.position.set(-meta.center[0], 0, meta.center[2]);       // performer on the up axis, feet near y = 0
scene.add(root);

// framing: fit the subject (y in [0, 2.11] with arms overhead, ~1.4 m wide) to the canvas, opening 40 degrees off the source view
const TARGET = new THREE.Vector3(0, 1.08, 0);
let touched = false;
function fitDistance() {
  const t = Math.tan(THREE.MathUtils.degToRad(camera.fov / 2));
  return Math.max(2.75 / 2 / t, 0.92 / (t * camera.aspect));   // 2.75 m height (overhead reach + headroom), 1.84 m width
}
function openView() {
  const d = fitDistance(), a = THREE.MathUtils.degToRad(40);
  controls.target.copy(TARGET);
  camera.position.set(TARGET.x + d * Math.sin(a), TARGET.y + d * 0.10, TARGET.z + d * Math.cos(a));
  controls.update();
}
// the source camera: measured from the masks (feet at 88 %, head at 25 % of the crop height), horizontal, straight on
const SOURCE = { pos: new THREE.Vector3(0, 1.056, 3.65), target: new THREE.Vector3(0, 1.056, 0), fov: 40 };
function sourcePos() {
  const t = Math.tan(THREE.MathUtils.degToRad(SOURCE.fov / 2));
  const z = Math.max(SOURCE.pos.z, 0.92 / (t * camera.aspect));
  return new THREE.Vector3(0, SOURCE.pos.y, z);
}
function resize() {
  const r = stage.getBoundingClientRect();
  renderer.setSize(r.width, r.height, false);
  camera.aspect = r.width / r.height;
  camera.updateProjectionMatrix();
  if (!touched) openView();
}
addEventListener("resize", resize);
resize();

// spin until the first drag; "match source camera" flies to the source view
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

// frames: load frame 0 first, then in order; show the nearest loaded frame at or before the clock
const frames = new Array(N);
let loaded = 0, shown = -1;
function show(i) {
  let j = i; while (j > 0 && !frames[j]) j--;
  if (j === shown || !frames[j]) return;
  if (shown >= 0 && frames[shown]) frames[shown].visible = false;
  frames[j].visible = true; shown = j;
}
async function load(i) {
  const m = new SplatMesh({ url: `splat/f${String(i).padStart(3, "0")}.splat` });
  m.visible = false; root.add(m); await m.initialized;
  frames[i] = m; loaded++;
  $("loaded").style.width = `${(loaded / N) * 100}%`;
  $("status").textContent = loaded < N ? `loading ${loaded} / ${N}` : "all 121 frames";
  $("ld-n").textContent = loaded; $("ld-bar").style.width = `${(loaded / N) * 100}%`;
  if (loaded === N) { $("ld-label").textContent = "All frames loaded"; setTimeout(() => $("loader").classList.add("done"), 900); }
}
async function loadRest() {
  $("loadfull").hidden = true; $("ld-label").textContent = "Frames loaded";
  for (let i = 1; i < N; i += 4) await Promise.all([0, 1, 2, 3].filter(k => i + k < N).map(k => load(i + k)));
}
await load(0); show(0);
if (coarse && small) { $("loadfull").hidden = false; $("loadfull").onclick = loadRest; $("status").textContent = "frame 0 only"; $("ld-label").textContent = "Frame 0 ready · drag it"; }
else loadRest();

// the clock: the source video. requestVideoFrameCallback gives the exact frame on screen.
const counter = $("counter"), playBtn = $("play");
let cur = 0;
function setFrame(f) {
  cur = Math.max(0, Math.min(N - 1, f));
  slider.value = cur; slider.style.setProperty("--p", `${(cur / (N - 1)) * 100}%`);
  counter.textContent = `${String(cur).padStart(3, "0")} / ${N - 1}`;
  show(cur);
}
if ("requestVideoFrameCallback" in HTMLVideoElement.prototype) {
  const tick = (_, md) => { setFrame(Math.floor(md.mediaTime * FPS + 0.01)); ref.requestVideoFrameCallback(tick); };
  ref.requestVideoFrameCallback(tick);
}
ref.addEventListener("seeked", () => setFrame(Math.floor(ref.currentTime * FPS + 0.01)));
function setPlaying(on) {
  if (on) ref.play().catch(() => {}); else ref.pause();
  playBtn.textContent = on ? "Pause" : "Play"; playBtn.setAttribute("aria-pressed", on);
}
playBtn.onclick = () => setPlaying(ref.paused);
slider.oninput = () => { setPlaying(false); ref.currentTime = (+slider.value + 0.5) / FPS; setFrame(+slider.value); };
setPlaying(true);

renderer.setAnimationLoop(now => {
  if (!("requestVideoFrameCallback" in HTMLVideoElement.prototype) && !ref.paused) setFrame(Math.floor(ref.currentTime * FPS));
  if (fly) {
    const u = Math.min(1, (now - fly.t0) / 900), e = u < 0.5 ? 4 * u * u * u : 1 - Math.pow(-2 * u + 2, 3) / 2;
    camera.position.lerpVectors(fly.p0, sourcePos(), e);
    controls.target.lerpVectors(fly.q0, SOURCE.target, e);
    if (u >= 1) fly = null;
  }
  controls.update();
  renderer.render(scene, camera);
});

// ---------------------------------------------------------------- how it works
// gaussians per frame for the step 4 graph: counts.json from the run (tools/make_site_media.py), else the demo run's numbers
let COUNTS = [63683,42619,30698,26850,25500,24596,24597,24197,24399,23520,23756,23732,23567,23492,23401,23324,23431,23494,23235,23878,23835,23845,23696,23687,23554,23761,23000,22043,23521,23128,23358,23456,23631,23095,21863,22763,23309,23591,24058,23528,23548,23164,23797,22079,22924,22129,22899,23098,23029,22994,22794,22879,22847,23021,23270,23039,23571,23279,23078,23124,22995,22946,23264,23301,22882,22531,22591,22588,22890,22665,23106,23369,23322,23065,23323,23359,23404,23447,23667,24211,24395,24659,23850,22132,23715,21994,23220,23145,23266,23024,23252,23528,22477,21687,22792,23329,23261,22004,23471,23415,23715,23309,22955,23441,23538,23484,23553,23948,23860,23820,23669,23469,23878,23286,23323,23216,23166,23250,23396,23487,23522];
try { const r = await fetch("counts.json"); if (r.ok) { const c = await r.json(); if (Array.isArray(c) && c.length) COUNTS = c; } } catch {}
const LAST = COUNTS.length - 1, YMAX = Math.ceil(Math.max(...COUNTS) * 1.1 / 10000) * 10000;
const vid = (src, cls) => `<figure class="frame ${cls}"><video src="media/${src}" muted playsinline loop autoplay preload="metadata"></video></figure>`;
const STEPS = [
  { title: "Find the subject", cls: "", html: vid("step1_src.mp4", "portrait") + vid("step1_mask.mp4", "portrait"),
    text: "<b>SAM 2.1</b> masks the subject in all 121 frames, prompted by a person box from Faster R-CNN. The white box is the training crop: the tightest 9:16 window that holds the subject in every frame." },
  { title: "48 synced views", cls: "", html: `<div class="wide-wrap"><div class="wide-scroll">${vid("step2_views.mp4", "")}</div><p class="scroll-hint">Swipe for all 16 views →</p></div>`,
    text: "<b>4DAnyone</b> generates 16 angles × 3 heights = 48 camera views from the one video, all in sync, frame for frame. One ring of 16 is shown." },
  { title: "Fit the body", cls: "", html: `<div class="wide-wrap"><div class="wide-scroll">${vid("step3_body.mp4", "")}</div><p class="scroll-hint">Swipe for side &amp; back →</p></div>`,
    text: "A body fit (<b>GVHMR + SMPL-X</b>) gives one skeleton, seen here from the front, 45°, the side and the back. The trainer uses it to carry the splat from frame to frame." },
  { title: "A splat for every frame", cls: "", html: vid("step4_dots.mp4", "portrait") +
      `<div class="graphbox"><div class="readout" id="readout">63,683</div><div class="readout-sub" id="readout-sub">GAUSSIANS · FRAME 000</div><svg class="graph" id="graph" viewBox="0 0 600 300" role="img" aria-label="Gaussians per frame"></svg></div>`,
    text: "<b>ComfyUI-SplatKit</b> trains one splat per frame. Frame 0 trains from scratch for 30,000 steps; every frame after starts from the last and trains for 2,000. Stale splats fade out every frame, so the count holds flat across the clip. Each dot is one gaussian." },
  { title: "Walk all the way round", cls: "single", html: vid("step5_orbit.mp4", "portrait"),
    text: "The finished orbit render, 1080×1920, with in-between frames from <b>RIFE</b>. Or drag it yourself, <a class=\"inline\" href=\"#top\">up top ↑</a>" },
];
const stageEl = $("step-stage");
let graphRaf = 0;
function drawGraph(svg, upto) {
  const X = i => 48 + (i / LAST) * 540, Y = v => 270 - (v / YMAX) * 250;
  const pts = n => COUNTS.slice(0, n + 1).map((v, i) => `${X(i).toFixed(1)},${Y(v).toFixed(1)}`).join(" ");
  const ticks = [0, Math.round(YMAX / 2), YMAX].map(v => `<line x1="48" x2="588" y1="${Y(v)}" y2="${Y(v)}" stroke="#1f1f1f"/><text x="40" y="${Y(v) + 4}" text-anchor="end">${v ? Math.round(v / 1000) + "k" : 0}</text>`).join("");
  const xt = [0, 0.25, 0.5, 0.75, 1].map(q => Math.round(q * LAST)).map(i => `<text x="${X(i)}" y="292" text-anchor="middle">${i}</text>`).join("");
  svg.innerHTML = `${ticks}${xt}<polyline points="${pts(LAST)}" fill="none" stroke="#333" stroke-width="2"/>
    <polyline points="${pts(upto)}" fill="none" stroke="#C8FF00" stroke-width="3" stroke-linejoin="round"/>
    <circle cx="${X(upto)}" cy="${Y(COUNTS[upto])}" r="6" fill="#C8FF00"/>`;
}
function selectStep(k) {
  cancelAnimationFrame(graphRaf);
  document.querySelectorAll(".step-tab").forEach((b, i) => b.setAttribute("aria-selected", i === k));
  const s = STEPS[k];
  stageEl.className = `step-stage ${s.cls}`;
  stageEl.innerHTML = s.html;
  $("step-title").textContent = s.title;
  $("step-text").innerHTML = s.text;
  const vids = [...stageEl.querySelectorAll("video")];
  if (vids.length === 2 && k === 0) {                         // keep the pair on one clock
    const [a, b] = vids;
    const sync = () => { if (Math.abs(b.currentTime - a.currentTime) > 0.05) b.currentTime = a.currentTime; };
    a.addEventListener("timeupdate", sync);
  }
  if (k === 3) {
    const v = vids[0], svg = $("graph");
    const loop = () => {
      const f = Math.min(LAST, Math.floor(v.currentTime * FPS));
      drawGraph(svg, f);
      $("readout").textContent = COUNTS[f].toLocaleString("en-US");
      $("readout-sub").textContent = `GAUSSIANS · FRAME ${String(f).padStart(3, "0")} / ${LAST}`;
      graphRaf = requestAnimationFrame(loop);
    };
    loop();
  }
}
document.querySelectorAll(".step-tab").forEach((b, i) => b.onclick = () => selectStep(i));
selectStep(0);
