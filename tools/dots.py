"""dots.py <seq_dir> <out.mp4> [W H]: each frame's splat drawn as small same-size dots (one per gaussian, base colour,
full opacity), camera easing 70 degrees round the subject over the clip. Shows what the trainer actually built."""
import glob
import subprocess
import sys
from pathlib import Path

import numpy as np
import torch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from splat_io import load_ply, render  # noqa: E402

seq, out = Path(sys.argv[1]), sys.argv[2]
W, H = (int(sys.argv[3]), int(sys.argv[4])) if len(sys.argv) > 4 else (540, 960)
plys = sorted(glob.glob(str(seq / "ply" / "frame_*.ply"))); N = len(plys)
if N == 0:
    raise SystemExit(f"no frame_*.ply under {seq / 'ply'}")
mid = load_ply(Path(plys[N // 2]), "cpu")["means"].numpy()          # 3DGS convention: y points down
lo, hi = np.percentile(mid[:, 1], 0.5), np.percentile(mid[:, 1], 99.5)
c = np.median(mid, 0); c[1] = (lo + hi) / 2
D = 3.6
f = 0.80 * H * D / (hi - lo + 0.35)                                   # headroom for raised arms in other frames
K = torch.tensor([[f, 0, W / 2], [0, f, H / 2], [0, 0, 1]], dtype=torch.float32, device="cuda")[None]


def view(a):
    pos = c + D * np.array([np.sin(a), 0, np.cos(a)]); z = (c - pos) / np.linalg.norm(c - pos)
    x = np.cross([0, 1.0, 0], z); x /= np.linalg.norm(x); y = np.cross(z, x); R = np.stack([x, y, z])
    M = np.eye(4); M[:3, :3] = R; M[:3, 3] = -R @ pos
    return torch.tensor(M, dtype=torch.float32, device="cuda")[None]


pr = subprocess.Popen(["ffmpeg", "-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{W}x{H}", "-r", "30", "-i", "-",
                       "-c:v", "libx264", "-crf", "20", "-pix_fmt", "yuv420p", "-movflags", "+faststart", out], stdin=subprocess.PIPE)
for i, p in enumerate(plys):
    g = load_ply(Path(p), "cuda")
    g["log_scales"] = torch.full_like(g["log_scales"], float(np.log(0.0035)))
    g["op_logit"] = torch.full_like(g["op_logit"], 6.0)
    e = 0.5 - 0.5 * np.cos(np.pi * i / max(N - 1, 1))
    col = render(g, view(np.pi + np.radians(70) * e), K, W, H, sh_degree=0)[0]
    pr.stdin.write(np.ascontiguousarray((col[0].clamp(0, 1).cpu().numpy()[..., ::-1] * 255).astype(np.uint8)).tobytes())
pr.stdin.close(); pr.wait()
print("dots:", out, N, "frames")
