"""Inria-layout 3DGS .ply read/write + gsplat render helper."""
import numpy as np
import torch
from plyfile import PlyData, PlyElement


def load_ply(path, dev="cuda"):
    v = PlyData.read(path)["vertex"]
    names = v.data.dtype.names
    xyz = np.stack([v["x"], v["y"], v["z"]], 1)
    dc = np.stack([v[f"f_dc_{i}"] for i in range(3)], 1)[:, None, :]  # N,1,3
    rest_n = sorted([n for n in names if n.startswith("f_rest_")], key=lambda s: int(s.split("_")[-1]))
    K1 = len(rest_n) // 3  # coefficients per channel beyond DC
    deg = int(round(np.sqrt(K1 + 1))) - 1
    assert (deg + 1) ** 2 == K1 + 1, f"f_rest count {len(rest_n)} is not 3*((d+1)^2-1)"
    if K1:
        rest = np.stack([v[n] for n in rest_n], 1).reshape(-1, 3, K1).transpose(0, 2, 1)  # N,K1,3
        sh = np.concatenate([dc, rest], 1)
    else:
        sh = dc
    scl = np.stack([v[f"scale_{i}"] for i in range(3)], 1)
    rot = np.stack([v[f"rot_{i}"] for i in range(4)], 1)
    op = np.asarray(v["opacity"])
    t = lambda a: torch.tensor(np.ascontiguousarray(a), dtype=torch.float32, device=dev)
    return dict(means=t(xyz), sh=t(sh), log_scales=t(scl), quats=t(rot), op_logit=t(op), sh_degree=deg)


def save_ply(path, means, sh, log_scales, quats, op_logit):
    """sh: N,K,3 (K=(d+1)^2); stored inria-style: f_dc_0..2, f_rest channel-major."""
    means, sh, log_scales, quats, op_logit = [x.detach().float().cpu().numpy() for x in
                                              (means, sh, log_scales, quats, op_logit)]
    N, K, _ = sh.shape
    dc = sh[:, 0, :]
    rest = sh[:, 1:, :].transpose(0, 2, 1).reshape(N, -1)
    attrs = (["x", "y", "z", "nx", "ny", "nz"] + [f"f_dc_{i}" for i in range(3)] +
             [f"f_rest_{i}" for i in range(rest.shape[1])] + ["opacity"] +
             [f"scale_{i}" for i in range(3)] + [f"rot_{i}" for i in range(4)])
    data = np.concatenate([means, np.zeros_like(means), dc, rest, op_logit.reshape(N, 1), log_scales, quats], 1)
    el = np.empty(N, dtype=[(a, "f4") for a in attrs])
    for i, a in enumerate(attrs):
        el[a] = data[:, i]
    PlyData([PlyElement.describe(el, "vertex")]).write(path)


def render(g, viewmats, Ks, W, H, sh_degree=None, mode="RGB", bg=None):
    """g: dict of activated or raw params. Returns colors [C,H,W,ch], alphas [C,H,W,1]."""
    from gsplat import rasterization
    deg = g["sh_degree"] if sh_degree is None else sh_degree
    colors, alphas, meta = rasterization(
        means=g["means"], quats=g["quats"] / g["quats"].norm(dim=-1, keepdim=True),
        scales=torch.exp(g["log_scales"]), opacities=torch.sigmoid(g["op_logit"]),
        colors=g["sh"][:, : (deg + 1) ** 2], viewmats=viewmats, Ks=Ks, width=W, height=H,
        sh_degree=deg, render_mode=mode, backgrounds=bg, packed=False)
    return colors, alphas, meta
