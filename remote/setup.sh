#!/bin/bash
# remote/setup.sh: one-time install on a fresh GPU box (tested target: Vast.ai, pytorch/pytorch CUDA 12.8 devel image).
# Installs 4DAnyone (pinned) + ComfyUI-SplatKit's trainer (pinned, with the warm-start patch) into one venv and downloads
# every public model. SMPL-X is licensed per user (free account at https://smpl-x.is.tue.mpg.de/, you accept the licence
# there). Either launch.sh copies your smplx/ folder to $WORK/smplx, or, with SMPLX_USER/SMPLX_PASS set on your machine,
# launch.sh leaves your login in $WORK/.smplx_cred (mode 600) and this script downloads SMPLX_NEUTRAL.npz itself, then
# deletes the login and the zip. The model is never part of this repo.
set -euo pipefail
WORK=${WORK:-/workspace}; REPO=$(cd "$(dirname "$0")/.." && pwd)
FDA_COMMIT=6dcf626            # ant-research/4DAnyone
SK_COMMIT=47c93ee             # mickmumpitz/ComfyUI-SplatKit
export WORK HF_HOME=$WORK/cache/hf TORCH_HOME=$WORK/cache/torch UV_CACHE_DIR=$WORK/cache/uv
mkdir -p "$WORK" && cd "$WORK"
log() { echo "$(date '+%F %T') setup: $*"; }
# hosts' networks blip: network steps get three tries (30 s apart) before the setup fails, and every curl has a timeout so
# a stalled download can't hang the box (the launcher's stall check is the last resort)
retry() { local n; for n in 1 2 3; do "$@" && return 0; log "attempt $n failed: $*"; sleep 30; done; return 1; }
CURL="curl -sfL --connect-timeout 30 --max-time 1800 --retry 3 --retry-delay 10"

log "system packages"
export DEBIAN_FRONTEND=noninteractive
retry bash -c "apt-get update -qq && apt-get install -y -qq ffmpeg git build-essential ninja-build rsync tmux >/dev/null"
command -v uv >/dev/null || retry pip install -q uv

# SMPL-X first: a wrong login or a missing file fails here, a minute in, not after the long installs
log "SMPL-X"
if [ ! -f "$WORK/smplx/SMPLX_NEUTRAL.npz" ] && [ -f "$WORK/.smplx_cred" ]; then
  log "SMPL-X: downloading with your account"; mkdir -p "$WORK/cache"
  ( set +x; IFS= read -r U < "$WORK/.smplx_cred"; IFS= read -r P < <(sed -n 2p "$WORK/.smplx_cred")
    printf '%s' "$P" | $CURL --data-urlencode "username=$U" --data-urlencode "password@-" \
      "https://download.is.tue.mpg.de/download.php?domain=smplx&sfile=models_smplx_v1_1.zip" -o "$WORK/cache/smplx.zip" ) || true
  rm -f "$WORK/.smplx_cred"
  mkdir -p "$WORK/smplx"
  python3 - "$WORK/cache/smplx.zip" "$WORK/smplx" <<'PY' || true
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
n = [x for x in z.namelist() if x.endswith("SMPLX_NEUTRAL.npz")][0]
open(sys.argv[2] + "/SMPLX_NEUTRAL.npz", "wb").write(z.read(n))
PY
  rm -f "$WORK/cache/smplx.zip"
fi
[ -f "$WORK/smplx/SMPLX_NEUTRAL.npz" ] || { echo "SMPL-X missing: with SMPLX_USER/SMPLX_PASS check the login and that you accepted the licence on smpl-x.is.tue.mpg.de; with SMPLX_DIR check it holds SMPLX_NEUTRAL.npz"; exit 1; }

log "4DAnyone @ $FDA_COMMIT"
[ -d 4DAnyone/.git ] || { rm -rf 4DAnyone; retry git clone -q https://github.com/ant-research/4DAnyone.git; }
(cd 4DAnyone && git checkout -q $FDA_COMMIT && retry git submodule update -q --init third_party/GVHMR)

log "ComfyUI-SplatKit @ $SK_COMMIT + warm start"
[ -d ComfyUI-SplatKit/.git ] || { rm -rf ComfyUI-SplatKit; retry git clone -q https://github.com/mickmumpitz/ComfyUI-SplatKit.git; }
(cd ComfyUI-SplatKit && git checkout -q $SK_COMMIT && { git apply --check "$REPO/patches/splatkit-warm-start.patch" 2>/dev/null \
   && git apply "$REPO/patches/splatkit-warm-start.patch" || grep -q "warm start: opacity" core/splatting/training/trainer.py; })

# SplatKit's vendored exporter runs in the 4DAnyone env (as on our own box). Its own requirements pin
# transformers<5, which clashes with 4DAnyone's 5.17 pin, so they are not installed.
log "python env (torch 2.8 cu128, 4DAnyone, gsplat 1.4, SAM 2.1)"
[ -x venv/bin/python ] || uv venv -q -p 3.11 venv
PY=$WORK/venv/bin/python
TI="--extra-index-url https://download.pytorch.org/whl/cu128 --index-strategy unsafe-best-match"
retry uv pip install -q --python $PY $TI "torch==2.8.0" "torchvision==0.23.0"
retry uv pip install -q --python $PY $TI -r 4DAnyone/requirements.txt
retry uv pip install -q --python $PY $TI "gsplat==1.4.0" "pytorch-msssim==1.0.0" plyfile ninja iopath
SAM2_BUILD_CUDA=0 retry uv pip install -q --python $PY --no-deps "git+https://github.com/facebookresearch/sam2.git"

mkdir -p 4DAnyone/models/body_models
if [ -d "$WORK/smplx" ]; then rsync -a "$WORK/smplx" 4DAnyone/models/body_models/; fi
[ -d 4DAnyone/models/body_models/smplx ] || { echo "missing SMPL-X: copy the smplx folder to $WORK/smplx"; exit 1; }

if [ -f "$WORK/.hf_token" ]; then
  log "SAM 3 (gated): downloading with your HF token"
  $PY - <<'PY' && touch "$HF_HOME/SAM3_READY" || echo "SAM 3 download failed (no access yet?): the crop step will use SAM 2.1"
import os
from huggingface_hub import snapshot_download
tok = open(os.environ["WORK"] + "/.hf_token").read().strip()
snapshot_download("facebook/sam3", allow_patterns=["*.json", "*.txt", "model.safetensors"], token=tok)
PY
  rm -f "$WORK/.hf_token"
fi

log "model weights (4DAnyone, GVHMR, BiRefNet, VGG-19)"
(cd 4DAnyone && retry $PY scripts/download_model.py && $PY -c "from fdanyone.download import ensure_perceptual_vgg19; print(ensure_perceptual_vgg19('models'))")

if [ -n "${RIFE:-}" ]; then
  log "RIFE 4.9 weights (RIFE=$RIFE)"
  mkdir -p cache/rife; W=cache/rife/rife49.pth; SHA=e55fd00f3cc184e3c65961f4bb827a9da022e78eed36b055242c0ac30000d533
  for u in https://huggingface.co/marduk191/rife/resolve/main/rife49.pth \
           https://huggingface.co/hfmaster/models-moved/resolve/main/rife/rife49.pth; do
    echo "$SHA  $W" | sha256sum -c --status 2>/dev/null && break; $CURL "$u" -o "$W" || true
  done
  echo "$SHA  $W" | sha256sum -c --status || { echo "rife49.pth download failed or checksum mismatch"; exit 1; }
fi

log "gsplat CUDA build (first import compiles, ~5 min)"
# parallel nvcc jobs need ~3 GB each: cap them to the container's memory limit or small hosts OOM-kill the build
export MAX_JOBS=${MAX_JOBS:-$(python3 - <<'PY'
import os
lim = None
for f in ("/sys/fs/cgroup/memory.max", "/sys/fs/cgroup/memory/memory.limit_in_bytes"):
    try:
        v = open(f).read().strip()
        if v.isdigit() and int(v) < 1 << 50: lim = int(v)
    except OSError: pass
mem = lim or os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES")
print(max(1, min(os.cpu_count() or 1, int(mem / 2**30 // 3))))
PY
)}
log "gsplat build jobs: $MAX_JOBS"
export TORCH_CUDA_ARCH_LIST=$($PY -c "import torch;m,n=torch.cuda.get_device_capability();print(f'{m}.{n}')")
$PY -c "import torch, gsplat; from gsplat.cuda._backend import _C; print('gsplat ok', gsplat.__version__, torch.cuda.get_device_name())"
touch "$WORK/SETUP_DONE"; log "done"
