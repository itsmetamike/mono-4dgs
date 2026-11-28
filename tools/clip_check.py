"""clip_check.py <clip_121.mp4> <crop_dir> [--strict]

Is this clip safe for the pipeline? Uses the per-frame SAM masks that tools/sam_crop.py wrote to crop_dir/sam_masks.
- edge: in how many frames the subject touches each side of the frame (body parts out of shot)
- camera: background motion against frame 0 (ORB features outside the subject, similarity fit). Reported as a warning
  only: the pipeline crops to the subject and generates its own cameras, and a panning, slightly zooming source (Pexels
  7045243) still trained cleanly. Body parts leaving the frame are what break a run, so only that fails the check.
Writes crop_dir/check.txt and crop_dir/check_sheet.jpg. With --strict it exits 3 when the clip fails, so remote/run.sh
stops before the expensive steps.
"""
import sys
from pathlib import Path

import cv2
import numpy as np

clip, crop = sys.argv[1], Path(sys.argv[2]); strict = "--strict" in sys.argv
EDGE_MAX = 0.10      # fail if the subject touches one side in more than 10 % of frames
SHIFT_MAX = 0.02     # fail if the background moves more than 2 % of the frame width
SCALE_MAX = 0.02     # or zooms by more than 2 %

cap = cv2.VideoCapture(clip); frames = []
while True:
    ok, f = cap.read()
    if not ok: break
    frames.append(f)
N = len(frames); H, W = frames[0].shape[:2]
masks = [cv2.resize(cv2.imread(str(crop / f"sam_masks/{i:04d}.png"), 0), (W, H)) > 127 for i in range(N)]
lines, fail = [], []

band = 3
sides = {"top": (slice(0, band), slice(None)), "bottom": (slice(H - band, H), slice(None)),
         "left": (slice(None), slice(0, band)), "right": (slice(None), slice(W - band, W))}
for name, sl in sides.items():
    n = sum(1 for m in masks if m[sl].sum() > 20)
    lines.append(f"edge {name}: subject touches it in {n}/{N} frames")
    if n > EDGE_MAX * N: fail.append(f"subject out of frame at the {name} in {n}/{N} frames")

orb = cv2.ORB_create(3000)
bg = lambda m: np.where(cv2.dilate(m.astype(np.uint8), np.ones((41, 41), np.uint8)) > 0, 0, 255).astype(np.uint8)
k0, d0 = orb.detectAndCompute(cv2.cvtColor(frames[0], cv2.COLOR_BGR2GRAY), bg(masks[0]))
bf = cv2.BFMatcher(cv2.NORM_HAMMING, crossCheck=True)
worst_shift, worst_scale = 0.0, 0.0
for i in range(10, N, 10):
    k, d = orb.detectAndCompute(cv2.cvtColor(frames[i], cv2.COLOR_BGR2GRAY), bg(masks[i]))
    if d is None or d0 is None or len(k) < 20: continue
    mt = sorted(bf.match(d0, d), key=lambda x: x.distance)[:400]
    if len(mt) < 12: continue
    A, _ = cv2.estimateAffinePartial2D(np.float32([k0[x.queryIdx].pt for x in mt]), np.float32([k[x.trainIdx].pt for x in mt]),
                                       method=cv2.RANSAC, ransacReprojThreshold=2.0)
    if A is None: continue
    worst_shift = max(worst_shift, float(np.hypot(A[0, 2], A[1, 2])) / W)
    worst_scale = max(worst_scale, abs(float(np.hypot(A[0, 0], A[1, 0])) - 1))
lines.append(f"camera: background moves up to {100 * worst_shift:.1f} % of the frame width, zoom up to {100 * worst_scale:.1f} %")
warn = []
if worst_shift > SHIFT_MAX: warn.append(f"camera moves ({100 * worst_shift:.1f} % of the width)")
if worst_scale > SCALE_MAX: warn.append(f"camera zooms ({100 * worst_scale:.1f} %)")

# sheet: 5 frames, subject tinted lime, edge contact red, the 9:16 training crop in white
cw, ch, cx, cy = [int(v) for v in open(crop / "crop.txt").read().split(":")]
tiles = []
for i in (0, N // 4, N // 2, 3 * N // 4, N - 1):
    f = frames[i].copy(); m = masks[i]
    f[m] = (0.5 * f[m] + 0.5 * np.array([0, 255, 200])).astype(np.uint8)
    for sl in sides.values():
        f[sl][m[sl]] = (0, 0, 255)
    cv2.rectangle(f, (cx, cy), (cx + cw, cy + ch), (255, 255, 255), 4)
    tiles.append(cv2.resize(f, (270, int(270 * H / W))))
cv2.imwrite(str(crop / "check_sheet.jpg"), np.hstack(tiles))

verdict = ("FAIL: " + "; ".join(fail) if fail else "OK") + (" (warning: " + "; ".join(warn) + ")" if warn else "")
lines.append(verdict)
open(crop / "check.txt", "w").write("\n".join(lines) + "\n")
print("\n".join(lines))
sys.exit(3 if (fail and strict) else 0)
