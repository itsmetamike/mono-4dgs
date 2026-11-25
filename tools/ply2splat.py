"""ply2splat.py <ply_dir> <out_dir> [min_alpha]
Converts 3DGS frame_*.ply to antimatter15 .splat (32 B/gaussian, base colour only), dropping near-transparent
gaussians, for the web viewer in viewer/. Writes out_dir/fNNN.splat and out_dir/meta.json (frame count, centre)."""
import glob, json, sys
from pathlib import Path
import numpy as np

src, out = Path(sys.argv[1]), Path(sys.argv[2])
amin = float(sys.argv[3]) if len(sys.argv) > 3 else 0.02
out.mkdir(parents=True, exist_ok=True)


def read(p):
    b = open(p, "rb").read()
    end = b.index(b"end_header\n") + len(b"end_header\n")
    head = b[:end].decode().splitlines()
    n = next(int(l.split()[2]) for l in head if l.startswith("element vertex"))
    names = [l.split()[2] for l in head if l.startswith("property float")]
    return np.frombuffer(b, dtype=np.float32, count=n * len(names), offset=end).reshape(n, len(names)), names


tot = 0
for i, p in enumerate(sorted(glob.glob(str(src / "frame_*.ply")))):
    v, names = read(p)
    c = {k: v[:, names.index(k)] for k in names}
    a = 1 / (1 + np.exp(-c["opacity"]))
    k = a >= amin
    pos = np.stack([c["x"], c["y"], c["z"]], 1)[k]
    sc = np.exp(np.stack([c["scale_0"], c["scale_1"], c["scale_2"]], 1)[k])
    rgb = 0.5 + 0.28209479 * np.stack([c["f_dc_0"], c["f_dc_1"], c["f_dc_2"]], 1)[k]
    rgba = np.clip(np.concatenate([rgb, a[k, None]], 1) * 255, 0, 255).astype(np.uint8)
    q = np.stack([c["rot_0"], c["rot_1"], c["rot_2"], c["rot_3"]], 1)[k]
    q /= np.linalg.norm(q, axis=1, keepdims=True)
    qb = np.clip(q * 128 + 128, 0, 255).astype(np.uint8)
    o = np.argsort(-(sc.prod(1) * a[k]))  # big/opaque first so partial loads look right
    rec = np.zeros(len(o), dtype=[("p", "<f4", 3), ("s", "<f4", 3), ("c", "u1", 4), ("r", "u1", 4)])
    rec["p"], rec["s"], rec["c"], rec["r"] = pos[o], sc[o], rgba[o], qb[o]
    rec.tofile(out / f"f{i:03d}.splat")
    tot += rec.nbytes
    if i % 20 == 0:
        print(i, len(v), "->", len(o), flush=True)
json.dump({"frames": i + 1, "center": [float(x) for x in np.median(pos, 0)]}, open(out / "meta.json", "w"))
print("frames", i + 1, "MB", round(tot / 1e6, 1))
