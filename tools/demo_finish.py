"""demo_finish.py <orbit.mp4> <out.mp4> [multiplier=4] [fps=30]
RIFE 4.9 in-betweens (ComfyUI-Frame-Interpolation's node code, run standalone, no ComfyUI server) then a bounce loop:
forward, then reversed without repeating the end frames. Processes in chunks so RAM stays small.
Needs a ComfyUI install with ComfyUI-Frame-Interpolation (and its rife49.pth); point COMFYUI at it."""
import os, subprocess, sys
import cv2, numpy as np, torch
CU = os.environ.get("COMFYUI", os.path.expanduser("~/ComfyUI"))
sys.path[:0] = [CU, CU + "/custom_nodes/ComfyUI-Frame-Interpolation"]
from vfi_models.rife import RIFE_VFI  # noqa: E402

SRC, DST = sys.argv[1], sys.argv[2]
MUL = int(sys.argv[3]) if len(sys.argv) > 3 else 4
FPS = int(sys.argv[4]) if len(sys.argv) > 4 else 30
cap = cv2.VideoCapture(SRC); frames = []
while True:
    ok, f = cap.read()
    if not ok: break
    frames.append(cv2.cvtColor(f, cv2.COLOR_BGR2RGB))
H, W = frames[0].shape[:2]; N = len(frames)
node, out, CH = RIFE_VFI(), [], 16
for s in range(0, N - 1, CH):
    chunk = frames[s:min(s + CH + 1, N)]
    t = torch.from_numpy(np.stack(chunk)).float() / 255
    r = node.vfi("rife49.pth", t, multiplier=MUL)[0]
    r = (r.clamp(0, 1).numpy() * 255).round().astype(np.uint8)
    out.extend(r if s == 0 else r[1:])  # chunks share their boundary frame
    print(f"rife {min(s + CH, N - 1)}/{N - 1}", flush=True)
seq = out + out[-2:0:-1]  # bounce: forward then back, no doubled end frames
p = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS),
                      "-i", "-", "-c:v", "libx264", "-crf", "16", "-pix_fmt", "yuv420p", "-movflags", "+faststart", DST], stdin=subprocess.PIPE)
for f in seq: p.stdin.write(np.ascontiguousarray(f).tobytes())
p.stdin.close(); p.wait()
print(f"{N} -> {len(out)} frames (x{MUL}), bounce {len(seq)} frames = {len(seq) / FPS:.1f} s at {FPS} fps -> {DST}")
