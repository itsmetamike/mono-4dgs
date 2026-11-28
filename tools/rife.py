"""rife.py <in.mp4> <out.mp4> [--mul 4] [--fps 30] [--bounce] [--weights PATH]

Smooths a video with RIFE 4.9 (rife49.pth, arch 4.7): inserts mul-1 in-between frames for every pair, streaming two
frames at a time so memory stays flat. --bounce appends the clip reversed (without repeating the end frames) for a
seamless loop. Output is H.264 at --fps. Used by remote/run.sh when RIFE=2|4 is set, and locally for demo videos.
Weights: --weights, else $RIFE_WEIGHTS, else ~/.cache/rife/rife49.pth (remote/setup.sh downloads them when RIFE is set).
"""
import argparse
import os
import subprocess
import sys
from pathlib import Path

import cv2
import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from rife_arch import IFNet  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument("src"); ap.add_argument("dst")
ap.add_argument("--mul", type=int, default=4)
ap.add_argument("--fps", type=float, default=30)
ap.add_argument("--bounce", action="store_true")
ap.add_argument("--weights", default=os.environ.get("RIFE_WEIGHTS", str(Path.home() / ".cache/rife/rife49.pth")))
a = ap.parse_args()

dev = torch.device("cuda" if torch.cuda.is_available() else "cpu")
net = IFNet(arch_ver="4.7")
net.load_state_dict(torch.load(a.weights, map_location="cpu", weights_only=False))
net.eval().to(dev)
SCALES = [8, 4, 2, 1]


def tens(f):  # BGR uint8 HxWx3 -> 1x3xHxW float RGB on the GPU
    return torch.from_numpy(f[..., ::-1].copy()).to(dev).permute(2, 0, 1)[None].float() / 255


def img(t):
    return np.ascontiguousarray((t[0].clamp(0, 1).permute(1, 2, 0).cpu().numpy()[..., ::-1] * 255).round().astype(np.uint8))


cap = cv2.VideoCapture(a.src)
ok, prev = cap.read()
if not ok:
    raise SystemExit(f"cannot read {a.src}")
H, W = prev.shape[:2]
out = [prev]                     # kept only when bouncing (the reverse pass needs them); otherwise streamed
ff = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{W}x{H}", "-r", str(a.fps),
                       "-i", "-", "-c:v", "libx264", "-crf", "16", "-pix_fmt", "yuv420p", "-movflags", "+faststart", a.dst],
                      stdin=subprocess.PIPE)


def emit(f):
    ff.stdin.write(f.tobytes())
    if a.bounce:
        out.append(f)


ff.stdin.write(prev.tobytes())
n = 1
with torch.inference_mode():
    while True:
        ok, cur = cap.read()
        if not ok:
            break
        t0, t1 = tens(prev), tens(cur)
        for k in range(1, a.mul):
            t = torch.full((1, 1, 1, 1), k / a.mul, device=dev)
            # same call as the ComfyUI node (its positional args land on training=True, fastmode=True)
            emit(img(net(t0, t1, t, SCALES, True, True)[..., :H, :W]))
        emit(cur)
        prev = cur; n += 1
if a.bounce:
    for f in out[-2:0:-1]:
        ff.stdin.write(f.tobytes())
ff.stdin.close(); ff.wait()
total = (n - 1) * a.mul + 1
print(f"rife: {n} -> {total} frames (x{a.mul}){', bounce ' + str(2 * total - 2) if a.bounce else ''} at {a.fps:g} fps -> {a.dst}")
