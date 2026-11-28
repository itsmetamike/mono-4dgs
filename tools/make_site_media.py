"""make_site_media.py <out_dir> <web_dir>

Builds a ready-to-serve copy of the project page for one run, on the GPU box (remote/run.sh, stage "web"):
  web_dir/            index.html, style.css, app.js and media/brand from site/
  web_dir/splat/      per-frame .splat files + meta.json (tools/ply2splat.py)
  web_dir/media/      ref.mp4 (the training crop, frame-locked to the splat), step1_src/step1_mask (SAM), step2_views
                      (one camera ring), step3_body (skeleton over four views), step4_dots (every gaussian as a dot),
                      step5_orbit (the smoothed orbit if RIFE ran, else the plain one)
  web_dir/counts.json gaussians per frame from the training log, for the step 4 graph
Serve web_dir with any static server that supports HTTP range requests (GitHub Pages does).
"""
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

import cv2
import numpy as np

OUT, WEB = Path(sys.argv[1]), Path(sys.argv[2])
TOOLS = Path(__file__).resolve().parent; SITE = TOOLS.parent / "site"
MEDIA = WEB / "media"; MEDIA.mkdir(parents=True, exist_ok=True)
PY = sys.executable


def ff(*a):
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *a], check=True)


def enc(src, dst, vf, crf=24, gop=None):
    g = ["-g", str(gop), "-keyint_min", str(gop)] if gop else []
    ff("-i", str(src), "-vf", vf, "-an", "-c:v", "libx264", "-crf", str(crf), "-preset", "slow", *g, "-pix_fmt", "yuv420p",
       "-movflags", "+faststart", str(MEDIA / dst))


def frames(p, size=None):
    cap, out = cv2.VideoCapture(str(p)), []
    while True:
        ok, f = cap.read()
        if not ok: break
        out.append(cv2.resize(f, size, interpolation=cv2.INTER_AREA) if size else f)
    return out


def write(name, fs):
    h, w = fs[0].shape[:2]
    p = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{w}x{h}", "-r", "30",
                          "-i", "-", "-c:v", "libx264", "-crf", "24", "-preset", "slow", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
                          str(MEDIA / name)], stdin=subprocess.PIPE)
    for f in fs: p.stdin.write(np.ascontiguousarray(f).tobytes())
    p.stdin.close(); p.wait()


# page shell
for f in ("index.html", "style.css", "app.js"):
    shutil.copy(SITE / f, WEB / f)
shutil.copytree(SITE / "media" / "brand", MEDIA / "brand", dirs_exist_ok=True)

# splats + counts
subprocess.run([PY, str(TOOLS / "ply2splat.py"), str(OUT / "seq" / "ply"), str(WEB / "splat")], check=True)
counts = [int(m.group(1)) for m in re.finditer(r"^\s*frame\s+\d+\s.*?gaussians\s+(\d+)", (OUT / "train.log").read_text(), re.M)]
json.dump(counts, open(WEB / "counts.json", "w"))

# hero reference: the training crop, short GOP so scrubbing lands on exact frames
enc(OUT / "input_121.mp4", "ref.mp4", "scale=540:960", crf=22, gop=4)

# step 1: source + SAM mask with the 9:16 training crop
src = frames(OUT / "clip_121.mp4"); H0, W0 = src[0].shape[:2]
sw, sh = 540, int(round(540 * H0 / W0 / 2) * 2)
cw, ch, cx, cy = [int(v) for v in (OUT / "crop" / "crop.txt").read_text().split(":")]
s = sw / W0; lime = np.array([0, 255, 200], np.uint8); mk = []
for i, f in enumerate(src):
    f = cv2.resize(f, (sw, sh), interpolation=cv2.INTER_AREA)
    m = cv2.resize(cv2.imread(str(OUT / "crop" / "sam_masks" / f"{i:04d}.png"), 0), (sw, sh)) > 127
    o = (f * 0.45).astype(np.uint8); o[m] = (0.45 * f[m] + 0.55 * lime).astype(np.uint8)
    o[cv2.morphologyEx(m.astype(np.uint8), cv2.MORPH_GRADIENT, np.ones((3, 3), np.uint8)) > 0] = lime
    cv2.rectangle(o, (int(cx * s), int(cy * s)), (int((cx + cw) * s) - 1, int((cy + ch) * s) - 1), (240, 240, 240), 2)
    mk.append(o)
write("step1_src.mp4", [cv2.resize(f, (sw, sh), interpolation=cv2.INTER_AREA) for f in src])
write("step1_mask.mp4", mk)

# step 2: the first camera ring (views 0 .. ring-1), two rows
views = sorted((OUT / "views" / "videos").glob("*.mp4"))
ring = max(4, len(views) // 3)
TW, TH, GAP = 176, 320, 4
vids = [frames(p, (TW, TH)) for p in views[:ring]]
cols = (ring + 1) // 2; n = min(len(v) for v in vids)
grid = []
for t in range(n):
    c = np.zeros((2 * TH + GAP, cols * TW + (cols - 1) * GAP, 3), np.uint8)
    for k, v in enumerate(vids):
        r, q = divmod(k, cols); c[r * (TH + GAP):r * (TH + GAP) + TH, q * (TW + GAP):q * (TW + GAP) + TW] = v[t]
    grid.append(c)
write("step2_views.mp4", grid)

# step 3: skeleton strokes thickened over the camera view dimmed to 25 %, front / 45 / side / back
skel = OUT / "views" / "skeletons"
pick = [0, ring // 8, ring // 4, ring // 2]
TW, TH, GAP = 360, 640, 12
vv = [frames(views[k], (TW, TH)) for k in pick]
ss = [frames(skel / views[k].name, (TW, TH)) for k in pick]
n = min(len(v) for v in vv + ss); body = []
for t in range(n):
    c = np.zeros((TH, 4 * TW + 3 * GAP, 3), np.uint8)
    for i in range(4):
        c[:, i * (TW + GAP):i * (TW + GAP) + TW] = np.maximum((vv[i][t] * 0.25).astype(np.uint8), cv2.dilate(ss[i][t], np.ones((3, 3), np.uint8)))
    body.append(c)
write("step3_body.mp4", body)

# step 4: every gaussian as a dot (GPU render)
subprocess.run([PY, str(TOOLS / "dots.py"), str(OUT / "seq"), str(MEDIA / "step4_dots_raw.mp4")], check=True)
enc(MEDIA / "step4_dots_raw.mp4", "step4_dots.mp4", "null"); (MEDIA / "step4_dots_raw.mp4").unlink()

# step 5: the orbit (smoothed when RIFE ran)
orb = OUT / "orbit" / ("orbit_smooth.mp4" if (OUT / "orbit" / "orbit_smooth.mp4").exists() else "orbit.mp4")
enc(orb, "step5_orbit.mp4", "scale=608:1080", crf=22)

print("web:", WEB, "|", len(counts), "frames |", ", ".join(f"{p.name} {p.stat().st_size // 1024} KB" for p in sorted(MEDIA.glob("*.mp4"))))
