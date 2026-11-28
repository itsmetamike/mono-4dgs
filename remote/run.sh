#!/bin/bash
# remote/run.sh <video> [out_dir]: one video of a person -> 4D gaussian splat (one splat per frame) -> 360 orbit video.
#   1. trim/resample to 121 frames          (4DAnyone's clip length; sources above 30 fps are resampled to 30 first)
#   2. SAM 2.1 per frame -> tightest 9:16 crop around the performer, then a clip check (subject out of frame, camera
#      motion); STRICT=1 stops the run here if the clip fails, before the expensive steps
#   3. 4DAnyone: 48 generated camera views   (16 per ring at -10, 15, 35 degrees)
#   4. SplatKit frameset export (BiRefNet mattes, camera json)
#   5. SplatKit per-frame trainer, "best", warm-started frame to frame (opacity x0.7 per frame, opacity/scale/shape penalties 0.005)
#   6. orbit render, 1080x1920
#   7. optional: RIFE=2|4 smooths the orbit (orbit/orbit_smooth.mp4, RIFE_FPS default 30); BOUNCE=1 adds the reverse for a loop
#   8. web: a ready-to-serve page for this run in out/web (splats for the live viewer + the step clips)
# PILOT=1: 24 views and frames 0-10 only, to prove the box end to end before paying for the full run.
# Every stage writes a done-marker in out_dir, so a rerun resumes where it stopped.
set -euo pipefail
WORK=${WORK:-/workspace}; REPO=$(cd "$(dirname "$0")/.." && pwd)
VID=$(realpath "$1"); OUT=$(realpath -m "${2:-$WORK/out}"); mkdir -p "$OUT"
PY=$WORK/venv/bin/python; FDA=$WORK/4DAnyone; SK=$WORK/ComfyUI-SplatKit
export HF_HOME=$WORK/cache/hf TORCH_HOME=$WORK/cache/torch PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True
export TORCH_CUDA_ARCH_LIST=$($PY -c "import torch;m,n=torch.cuda.get_device_capability();print(f'{m}.{n}')")
export SK_WARM_DECAY=${SK_WARM_DECAY:-0.7} SK_OPA_REG=${SK_OPA_REG:-0.005} SK_SCALE_REG=${SK_SCALE_REG:-0.005} SK_ANISO_REG=${SK_ANISO_REG:-0.005}
if [ "${PILOT:-0}" = 1 ]; then VPL=8; FRAMES=0:10; else VPL=16; FRAMES=0:120; fi
PITCH=${PITCH:-[-10,15,35]}
log() { echo "$(date '+%F %T') run: $*" | tee -a "$OUT/progress.log"; }
stage() { [ -f "$OUT/$1.done" ]; }
mark() { touch "$OUT/$1.done"; }
T00=$(date +%s); log "start $VID -> $OUT (views $((VPL*3)), frames $FRAMES, $(nvidia-smi --query-gpu=name --format=csv,noheader))"

if ! stage clip; then
  D=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$VID")
  N=$(ffprobe -v error -count_frames -select_streams v -show_entries stream=nb_read_frames -of csv=p=0 "$VID")
  R=$(ffprobe -v error -select_streams v -show_entries stream=r_frame_rate -of csv=p=0 "$VID" | python3 -c "import sys;a,b=sys.stdin.read().split(chr(47));print(float(a)/float(b))")
  PRE=""; if python3 -c "import sys;sys.exit(0 if $R > 30.5 else 1)"; then PRE="fps=30,"; N=$(python3 -c "print(int($D*30))"); fi
  if [ "$N" -ge 121 ]; then VF="${PRE}select=lt(n\,121),setpts=N/30/TB"; else VF="${PRE}fps=121/$D,setpts=N/30/TB"; fi
  ffmpeg -v error -y -i "$VID" -vf "$VF,scale=-2:1920" -r 30 -frames:v 121 -an -c:v libx264 -crf 12 -pix_fmt yuv420p "$OUT/clip_121.mp4"
  mark clip; log "clip: 121 frames"
fi

if ! stage crop; then
  $PY "$REPO/tools/sam_crop.py" "$OUT/clip_121.mp4" "$OUT/crop" > "$OUT/crop.log" 2>&1 || { tail "$OUT/crop.log"; exit 1; }
  ffmpeg -v error -y -i "$OUT/clip_121.mp4" -vf "crop=$(cat "$OUT/crop/crop.txt")" -c:v libx264 -crf 12 -pix_fmt yuv420p "$OUT/input_121.mp4"
  mark crop; log "crop $(cat "$OUT/crop/crop.txt")"
fi

if ! stage check; then
  $PY "$REPO/tools/clip_check.py" "$OUT/clip_121.mp4" "$OUT/crop" $([ "${STRICT:-0}" = 1 ] && echo --strict) > "$OUT/check.log" 2>&1 \
    || { log "check: $(tail -1 "$OUT/crop/check.txt") (STRICT=1, stopping)"; exit 3; }
  mark check; log "check: $(tail -1 "$OUT/crop/check.txt")"
fi

if ! stage views; then
  T0=$(date +%s)
  (cd "$FDA" && $PY inference.py --video_path="$OUT/input_121.mp4" --output_dir="$OUT/views" \
     --views_per_layer=$VPL --layer_pitches=$PITCH --gpu_ids=[0]) > "$OUT/views.log" 2>&1 || { tail -20 "$OUT/views.log"; exit 1; }
  mark views; log "views: $(ls "$OUT"/views/videos/*.mp4 | wc -l) in $(( ($(date +%s)-T0)/60 )) min"
fi

if ! stage export; then
  T0=$(date +%s); RES=$OUT/result; rm -rf "$RES"; mkdir -p "$RES/videos/dense"
  for x in gvhmr skeletons metadata.json; do ln -s "$OUT/views/$x" "$RES/$x"; done
  for v in "$OUT"/views/videos/*.mp4; do ln -s "$v" "$RES/videos/dense/$(basename "$v")"; done
  $PY -c "import json;c=json.load(open('$OUT/views/cameras.json'));[x.update(video='videos/dense/%02d.mp4'%x['camera_id']) for x in c['cameras']];json.dump(c,open('$RES/cameras.json','w'))"
  (cd "$SK" && $PY tools/export_splat_frameset.py --backend-root "$SK/vendored/4danyone" --foreground-model-dir "$FDA/models/birefnet" \
     --result-dir "$RES" --out-root "$OUT/frameset" --frames $FRAMES --batch 2 --device cuda:0) > "$OUT/export.log" 2>&1 || { tail -20 "$OUT/export.log"; exit 1; }
  $PY "$REPO/tools/make_skeleton.py" "$FDA" "$OUT/views" "$OUT/frameset" >> "$OUT/export.log" 2>&1 || { tail -20 "$OUT/export.log"; exit 1; }
  mark export; log "export: $(ls -d "$OUT"/frameset/frame_* | wc -l) frames in $(( ($(date +%s)-T0)/60 )) min"
fi

if ! stage train; then
  T0=$(date +%s)
  (cd "$SK" && $PY -u tools/run_splat_training.py train "$OUT/frameset" -o "$OUT/seq" --quality best --fps 30 \
     --perceptual-weights "$FDA/models/perceptual/imagenet-vgg-verydeep-19-conv.safetensors") > "$OUT/train.log" 2>&1 || { tail -20 "$OUT/train.log"; exit 1; }
  grep -q "warm start: opacity x$SK_WARM_DECAY" "$OUT/train.log" || { log "warm start patch not active"; exit 1; }
  grep -q "advect on" "$OUT/train.log" || { log "advect not active (no skeleton.npz)"; exit 1; }
  mark train; log "train: $(ls "$OUT"/seq/ply/frame_*.ply | wc -l) splats in $(( ($(date +%s)-T0)/60 )) min"
fi

if ! stage orbit; then
  $PY "$REPO/tools/orbit360.py" "$OUT/frameset" "$OUT/seq" "$OUT/orbit" 1080 1920 > "$OUT/orbit.log" 2>&1 || { tail "$OUT/orbit.log"; exit 1; }
  mark orbit; log "orbit: $OUT/orbit/orbit.mp4"
fi

# web: the splats in the 32-byte web format (about 90 MB instead of 700 MB of .ply) plus the clips the page and README use,
# so the pull home is small and the box can be destroyed sooner
if ! stage web; then
  $PY "$REPO/tools/ply2splat.py" "$OUT/seq/ply" "$OUT/web/splat" 0.02 > "$OUT/web.log" 2>&1 || { tail "$OUT/web.log"; exit 1; }
  mkdir -p "$OUT/web/views" "$OUT/web/skeletons"
  for k in $(seq -w 0 15); do cp "$OUT/views/videos/$k.mp4" "$OUT/web/views/" 2>/dev/null || true; done
  for k in 00 02 04 08; do cp "$OUT/views/skeletons/$k.mp4" "$OUT/web/skeletons/" 2>/dev/null || true; done
  mark web; log "web: $(du -sh "$OUT/web" | cut -f1)"
fi
if [ -n "${RIFE:-}" ] && ! stage smooth; then
  T0=$(date +%s)
  $PY "$REPO/tools/rife.py" "$OUT/orbit/orbit.mp4" "$OUT/orbit/orbit_smooth.mp4" --mul "$RIFE" --fps "${RIFE_FPS:-30}" \
     --weights "$WORK/cache/rife/rife49.pth" $([ "${BOUNCE:-0}" = 1 ] && echo --bounce) > "$OUT/smooth.log" 2>&1 || { tail "$OUT/smooth.log"; exit 1; }
  mark smooth; log "smooth: $(tail -1 "$OUT/smooth.log") in $(( ($(date +%s)-T0)/60 )) min"
fi
if ! stage web; then
  T0=$(date +%s)
  $PY "$REPO/tools/make_site_media.py" "$OUT" "$OUT/web" > "$OUT/web.log" 2>&1 || { tail "$OUT/web.log"; exit 1; }
  mark web; log "web: $(du -sh "$OUT/web" | cut -f1) page in $(( ($(date +%s)-T0)/60 )) min"
fi
log "all done in $(( ($(date +%s)-T00)/60 )) min"; touch "$OUT/ALL_DONE"
