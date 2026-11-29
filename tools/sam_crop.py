"""sam_crop.py <video> <out_dir> [margin]

Tightest 9:16 window that holds the performer in every frame.
Per frame, the subject mask comes from SAM 3 (text prompt "person": the top-scoring person instance) when its weights are
available (gated on Hugging Face: remote/setup.sh downloads them with your HF_TOKEN). Without them it falls back to the
open SAM 2.1: Faster R-CNN finds the most confident person box and SAM 2.1 turns it into a mask. Either way the largest
connected part is kept. The union of all masks (plus a small margin) is grown to 9:16 and clamped to the frame.
Writes out_dir/sam_masks/NNNN.png, out_dir/crop.txt (w:h:x:y, ffmpeg crop order), out_dir/crop_sheet.jpg and
out_dir/segmenter.txt (which model made the masks).
"""
import os
import sys
from pathlib import Path

import cv2
import numpy as np
import torch

# setup.sh leaves SAM3_READY in the HF cache once the gated weights are downloaded (the token is deleted after): load them
# offline then, so the hub is never asked about the gated repo again
if os.path.exists(os.path.join(os.environ.get("HF_HOME", ""), "SAM3_READY")):
    os.environ["HF_HUB_OFFLINE"] = "1"

VID, OUT = Path(sys.argv[1]), Path(sys.argv[2])
MARGIN = float(sys.argv[3]) if len(sys.argv) > 3 else 0.03
dev = "cuda"
(OUT / "sam_masks").mkdir(parents=True, exist_ok=True)

cap = cv2.VideoCapture(str(VID))
frames = []
while True:
    ok, f = cap.read()
    if not ok:
        break
    frames.append(f)
H, W = frames[0].shape[:2]
N = len(frames)


def largest(raw):
    n, lab, st, _ = cv2.connectedComponentsWithStats(raw.astype(np.uint8))
    return (lab == 1 + np.argmax(st[1:, cv2.CC_STAT_AREA])) if n > 1 else None


def masks_sam3():
    from PIL import Image
    from transformers import Sam3Model, Sam3Processor
    repo = os.environ.get("SAM3_MODEL", "facebook/sam3")
    proc = Sam3Processor.from_pretrained(repo)
    model = Sam3Model.from_pretrained(repo).to(dev).eval()
    out = []
    with torch.inference_mode():
        for bgr in frames:
            inputs = proc(images=Image.fromarray(cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)), text="person", return_tensors="pt").to(dev)
            r = proc.post_process_instance_segmentation(model(**inputs), threshold=0.4, mask_threshold=0.5,
                                                        target_sizes=inputs.get("original_sizes").tolist())[0]
            if len(r["scores"]) == 0:
                out.append(None); continue
            m = r["masks"][int(torch.as_tensor(r["scores"]).argmax())]
            out.append(largest(torch.as_tensor(m).cpu().numpy() > 0))
    return out


def masks_sam21():
    import torchvision
    from sam2.sam2_image_predictor import SAM2ImagePredictor
    det = torchvision.models.detection.fasterrcnn_resnet50_fpn_v2(weights="DEFAULT").eval().to(dev)
    sam = SAM2ImagePredictor.from_pretrained("facebook/sam2.1-hiera-large", device=dev)
    out = []
    with torch.inference_mode():
        for bgr in frames:
            rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
            d = det([torch.from_numpy(rgb).permute(2, 0, 1).float().div(255).to(dev)])[0]
            keep = (d["labels"] == 1) & (d["scores"] > 0.5)
            if not keep.any():
                out.append(None); continue
            box = d["boxes"][keep][d["scores"][keep].argmax()].cpu().numpy()
            with torch.autocast("cuda", dtype=torch.bfloat16):
                sam.set_image(rgb)
                masks, _, _ = sam.predict(box=box[None], multimask_output=False)
            out.append(largest(masks[0] > 0))
    return out


which = "SAM 2.1 (Faster R-CNN person box)"
masks = None
if os.environ.get("SAM3", "auto") != "0":
    try:
        masks = masks_sam3()
        which = "SAM 3 (text prompt: person)"
    except Exception as e:  # no access to the gated weights, or an API mismatch: keep going with the open model
        print(f"SAM 3 unavailable ({type(e).__name__}: {str(e)[:200]}), using SAM 2.1", flush=True)
        torch.cuda.empty_cache()
if masks is None:
    masks = masks_sam21()
print("segmenter:", which, flush=True)
(OUT / "segmenter.txt").write_text(which + "\n")

union = np.zeros((H, W), bool)
found = 0
for i, m in enumerate(masks):
    if m is None:
        m = np.zeros((H, W), bool)
    else:
        found += 1
    cv2.imwrite(str(OUT / "sam_masks" / f"{i:04d}.png"), m.astype(np.uint8) * 255)
    union |= m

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
