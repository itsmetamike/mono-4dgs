"""orbit360.py <frameset> <seq> <out_dir> [W H [turns]]

Renders the per-frame 4D splat while the camera circles the performer: splat frame i is drawn at orbit angle
360 * turns * i / N, starting on 4DAnyone camera 0 (the camera facing the source view) and turning about the vertical
axis through the performer. Writes out_dir/orbit.mp4 (24 fps, H.264) and out_dir/orbit_sheet.jpg.
Renders base colour only by default (ORBIT_SH=0): the view-dependent SH terms overfit at the silhouette and show as a
teal fringe from side angles. ORBIT_SH=3 renders the full trained colour.
"""
import glob
import json
import os
import subprocess
import sys
from pathlib import Path

import cv2
import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from splat_io import load_ply, render  # noqa: E402

FS, SEQ, OUT = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
W, H = (int(sys.argv[4]), int(sys.argv[5])) if len(sys.argv) > 5 else (1080, 1920)
TURNS = float(sys.argv[6]) if len(sys.argv) > 6 else 1.0
OUT.mkdir(parents=True, exist_ok=True)

UP = np.array([[1.0, 0, 0], [0, 0, -1], [0, 1, 0]])  # SplatKit WORLD_TO_3DGS: ply frame = UP @ trainer world
plys = sorted(glob.glob(str(SEQ / "ply" / "frame_*.ply")))
N = len(plys)
if N == 0:
    raise SystemExit(f"no frame_*.ply under {SEQ / 'ply'}")
t = json.load(open(FS / "frame_000/transforms.json"))["frames"]
gl = [np.array(x["transform_matrix"], float) for x in t]
flip = np.diag([1, -1, -1, 1])

# up axis = normal of the lowest camera ring (first ring in the frameset), pointing the same way as the cameras' up
ring = max(3, min(16, len(gl) // 3))
pos = np.array([m[:3, 3] for m in gl[:ring]])
n = np.linalg.svd(pos - pos.mean(0))[2][-1]
n *= np.sign(n @ np.mean([m[:3, 1] for m in gl], 0))
c = UP.T @ np.median(load_ply(Path(plys[N // 2]), "cpu")["means"].numpy(), 0)  # performer centre, trainer world

x0 = t[0]
s = H / x0["h"]
K = torch.tensor([[x0["fl_x"] * s, 0, W / 2 + (x0["cx"] - x0["w"] / 2) * s],
                  [0, x0["fl_y"] * s, H / 2 + (x0["cy"] - x0["h"] / 2) * s],
                  [0, 0, 1]], dtype=torch.float32, device="cuda")[None]


def rot(axis, a):
    k = axis / np.linalg.norm(axis)
    Kx = np.array([[0, -k[2], k[1]], [k[2], 0, -k[0]], [-k[1], k[0], 0]])
    return np.eye(3) + np.sin(a) * Kx + (1 - np.cos(a)) * Kx @ Kx


c2w0 = gl[0] @ flip  # OpenCV camera-to-world, trainer world
V = np.eye(4)
V[:3, :3] = UP


def cam(a, g):
    R = rot(n, a)
    M = np.eye(4)
    M[:3, :3] = R
    M[:3, 3] = c - R @ c
    vm = torch.tensor(np.linalg.inv(V @ M @ c2w0), dtype=torch.float32, device="cuda")[None]
    return render(g, vm, K, W, H, sh_degree=int(os.environ.get("ORBIT_SH", "0")))


pr = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{W}x{H}",
                       "-r", "24", "-i", "-", "-c:v", "libx264", "-crf", "14", "-pix_fmt", "yuv420p",
                       str(OUT / "orbit.mp4")], stdin=subprocess.PIPE)
sheet = []
step = max(1, N // 8)
for i, p in enumerate(plys):
    col, _, _ = cam(2 * np.pi * TURNS * i / N, load_ply(Path(p), "cuda"))
    im = np.ascontiguousarray((col[0].clamp(0, 1).cpu().numpy()[..., ::-1] * 255).astype(np.uint8))
    pr.stdin.write(im.tobytes())
    if i % step == 0 and len(sheet) < 8:
        sheet.append(cv2.resize(im, (W // 4, H // 4)))
pr.stdin.close()
pr.wait()
cv2.imwrite(str(OUT / "orbit_sheet.jpg"), np.hstack(sheet))
print("wrote", OUT / "orbit.mp4", N, "frames", f"{W}x{H}")
