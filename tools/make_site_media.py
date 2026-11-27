"""make_site_media.py: web clips for the mono-4dgs page -> /data/vast_showcase/site/media"""
import subprocess
from pathlib import Path
import cv2
import numpy as np

V = Path("/data/vast_showcase")
RUN = V / "repo/runs/full/out"
C = V / "explainer_clips"
OUT = V / "site/media"
OUT.mkdir(parents=True, exist_ok=True)


def ff(*a):
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", *a], check=True)


def enc(src, dst, extra=(), crf=24, gop=None):
    g = ["-g", str(gop), "-keyint_min", str(gop)] if gop else []
    ff("-i", str(src), *extra, "-an", "-c:v", "libx264", "-crf", str(crf), "-preset", "slow", *g, "-pix_fmt", "yuv420p",
       "-movflags", "+faststart", str(OUT / dst))


# hero reference: the training crop, 121 frames at 30 fps, short GOP so scrubbing lands on exact frames
w, h, x, y = [int(v) for v in open(C / "sam/crop.txt").read().split(":")]
enc(V / "in/stretch_121.mp4", "ref.mp4", ["-vf", f"crop={w}:{h}:{x}:{y},scale=540:960"], crf=22, gop=4)
enc(C / "src.mp4", "step1_src.mp4")
enc(C / "mask.mp4", "step1_mask.mp4")
enc(C / "views_grid.mp4", "step2_views.mp4")
enc(C / "points.mp4", "step4_dots.mp4")
enc(C / "orbit.mp4", "step5_orbit.mp4", crf=22)


# step 3: four angles (front, 45, side, back), skeleton strokes thickened over the camera view dimmed to 25 %
def frames(p, size):
    cap, out = cv2.VideoCapture(str(p)), []
    while True:
        ok, f = cap.read()
        if not ok: break
        out.append(cv2.resize(f, size, interpolation=cv2.INTER_AREA))
    return out


TW, TH, GAP = 360, 640, 12
angles = ["00", "02", "04", "08"]
views = [frames(RUN / f"views/videos/{a}.mp4", (TW, TH)) for a in angles]
skels = [frames(RUN / f"views/skeletons/{a}.mp4", (TW, TH)) for a in angles]
n = min(len(v) for v in views + skels)
W = 4 * TW + 3 * GAP
p = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{W}x{TH}", "-r", "30", "-i", "-",
                      "-c:v", "libx264", "-crf", "24", "-preset", "slow", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
                      str(OUT / "step3_body.mp4")], stdin=subprocess.PIPE)
k = np.ones((3, 3), np.uint8)
for t in range(n):
    canvas = np.zeros((TH, W, 3), np.uint8)
    for i in range(4):
        base = (views[i][t] * 0.25).astype(np.uint8)
        sk = cv2.dilate(skels[i][t], k, iterations=1)
        tile = np.maximum(base, sk)
        canvas[:, i * (TW + GAP):i * (TW + GAP) + TW] = tile
    p.stdin.write(canvas.tobytes())
p.stdin.close(); p.wait()
for f in sorted(OUT.glob("*.mp4")):
    print(f.name, round(f.stat().st_size / 1e6, 2), "MB")
