"""sam_crop.py <video> <out_dir> [margin]

Tightest 9:16 window that holds the performer in every frame.
Per frame: Faster R-CNN finds the most confident person box, SAM 2.1 turns that box into a mask, the largest
connected part is kept. The union of all masks (plus a small margin) is grown to 9:16 and clamped to the frame.
Writes out_dir/sam_masks/NNNN.png, out_dir/crop.txt (w:h:x:y, ffmpeg crop order) and out_dir/crop_sheet.jpg.
"""
import sys
from pathlib import Path

import cv2
import numpy as np
import torch
import torchvision
from sam2.sam2_image_predictor import SAM2ImagePredictor

VID, OUT = Path(sys.argv[1]), Path(sys.argv[2])
MARGIN = float(sys.argv[3]) if len(sys.argv) > 3 else 0.03
dev = "cuda"
(OUT / "sam_masks").mkdir(parents=True, exist_ok=True)

det = torchvision.models.detection.fasterrcnn_resnet50_fpn_v2(weights="DEFAULT").eval().to(dev)
sam = SAM2ImagePredictor.from_pretrained("facebook/sam2.1-hiera-large", device=dev)

cap = cv2.VideoCapture(str(VID))
frames = []
while True:
    ok, f = cap.read()
    if not ok:
        break
    frames.append(f)
H, W = frames[0].shape[:2]
union = np.zeros((H, W), bool)
found = 0
with torch.inference_mode():
    for i, bgr in enumerate(frames):
        rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
        x = torch.from_numpy(rgb).permute(2, 0, 1).float().div(255).to(dev)
        d = det([x])[0]
        keep = (d["labels"] == 1) & (d["scores"] > 0.5)
        m = np.zeros((H, W), bool)
        if keep.any():
            box = d["boxes"][keep][d["scores"][keep].argmax()].cpu().numpy()
            with torch.autocast("cuda", dtype=torch.bfloat16):
                sam.set_image(rgb)
                masks, scores, _ = sam.predict(box=box[None], multimask_output=False)
            raw = (masks[0] > 0).astype(np.uint8)
            n, lab, st, _ = cv2.connectedComponentsWithStats(raw)
            if n > 1:
                m = lab == 1 + np.argmax(st[1:, cv2.CC_STAT_AREA])
                found += 1
        cv2.imwrite(str(OUT / "sam_masks" / f"{i:04d}.png"), m.astype(np.uint8) * 255)
        union |= m

N = len(frames)
print(f"{N} frames, person found in {found}")
if found < 0.9 * N:
    raise SystemExit(f"person found in only {found}/{N} frames")
ys, xs = np.where(union)
x0, x1, y0, y1 = xs.min(), xs.max(), ys.min(), ys.max()
mx, my = (x1 - x0) * MARGIN, (y1 - y0) * MARGIN
x0, x1, y0, y1 = x0 - mx, x1 + mx, y0 - my, y1 + my
h = min(max(y1 - y0, (x1 - x0) * 16 / 9), H)
w = min(h * 9 / 16, W)
h = w * 16 / 9
X = int(np.clip((x0 + x1) / 2 - w / 2, 0, W - w))
Y = int(np.clip((y0 + y1) / 2 - h / 2, 0, H - h))
w, h = int(w) // 2 * 2, int(h) // 2 * 2
(OUT / "crop.txt").write_text(f"{w}:{h}:{X}:{Y}\n")
print(f"crop {w}:{h}:{X}:{Y} of {W}x{H}")

# sheet: 6 frames, union box in lime, crop window in white
sheet = []
for i in np.linspace(0, N - 1, 6).astype(int):
    f = frames[i].copy()
    m = cv2.imread(str(OUT / "sam_masks" / f"{i:04d}.png"), 0) > 127
    f[m] = (0.6 * f[m] + 0.4 * np.array([0, 255, 160])).astype(np.uint8)
    cv2.rectangle(f, (int(x0), int(y0)), (int(x1), int(y1)), (0, 255, 160), max(2, W // 300))
    cv2.rectangle(f, (X, Y), (X + w, Y + h), (255, 255, 255), max(3, W // 200))
    sheet.append(cv2.resize(f, (int(360 * W / H), 360)))
cv2.imwrite(str(OUT / "crop_sheet.jpg"), np.hstack(sheet))
