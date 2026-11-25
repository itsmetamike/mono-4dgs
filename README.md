# one video -> 4D splat, on a rented GPU

Give it one video of a person. It builds a 4D gaussian splat of them (one splat per frame, 121 frames) and renders a
360 orbit while they move. The whole thing runs on a single rented Vast.ai GPU and tears the box down afterwards.

**Try it:** [interactive 4D viewer](https://itsmetamike.github.io/vast-4dsplat/) (drag to orbit while she moves).
Source clip: [Pexels 5510095](https://www.pexels.com/video/a-woman-stretching-5510095/).

New to Vast? [Sign up with this link](https://cloud.vast.ai/?ref_id=879419) (referral).

## What it costs

The demo run, on one RTX 4090 at $0.47/h:

| Step | Time |
|---|---|
| Setup (installs, model downloads) | 10 min |
| 48 views | 50 min |
| Frameset export | 9 min |
| Training, 121 frames | 79 min (18 min for the first frame, then about 0.5 min each) |
| **Total** | **2 h 28 min of work, about 3 h of box time with the download home, $1.78 all in** (GPU plus storage and transfer fees) |

`vast/launch.sh` picks the cheapest offer for the job (GPU price times expected hours plus download fees), stops at your
budget, and destroys the instance when it finishes or fails, checking that it is really gone.

## Pipeline

1. **Clip**: first 121 frames, 1080x1920.
2. **Crop**: Faster R-CNN finds the person, SAM 2.1 masks them in every frame, and the crop is the tightest 9:16 window
   that holds them in all frames.
3. **Views**: [4DAnyone](https://github.com/ant-research/4DAnyone) generates 48 synced camera views (16 per ring at
   -10, 15 and 35 degrees).
4. **Frameset**: [ComfyUI-SplatKit](https://github.com/mickmumpitz/ComfyUI-SplatKit) exports the views as per-frame
   training sets (BiRefNet mattes + cameras).
5. **Train**: SplatKit's per-frame trainer, warm-started frame to frame, with our ghost fix (below).
6. **Render**: orbit video, 1080x1920, 24 fps, base colour only (see below).

## Ghost fix

Warm-starting each frame from the previous one leaves stale gaussians behind. They pile up (68k -> 300k by frame 50)
and show as translucent sheets from in-between angles. `patches/splatkit-ghost-fix.patch` multiplies every opacity by
0.7 at the start of each warm frame, so gaussians that are still needed earn their opacity back within a few hundred
steps and stale ones fade below the prune threshold. It also adds small L1 penalties on opacity and scale, and a hinge
on needle/sheet shapes. With it the count stays near 30k and the ghost is gone. Tune with `SK_WARM_DECAY`,
`SK_OPA_REG`, `SK_SCALE_REG`, `SK_ANISO_REG`.

## Colour fringe

The trainer learns view-dependent colour (spherical harmonics, degree 3). At the silhouette, seen from angles none of
the generated views cover well, those terms overfit and show as a teal fringe on the side of the body and hair.
Rendering base colour only removes it and costs a little sheen on shiny clothes. `tools/orbit360.py` does this by
default; `ORBIT_SH=3` brings the full colour back.

## Run it

```bash
pip install vastai && vastai set api-key <key> && vastai create ssh-key "$(cat ~/.ssh/id_ed25519.pub)"
SMPLX_DIR=/path/to/smplx PILOT=1 vast/launch.sh my_clip.mp4 pilot 3     # 24 views, 11 frames: proves the box
SMPLX_DIR=/path/to/smplx          vast/launch.sh my_clip.mp4 full 15    # full run, $15 budget guard
```

Results land in `runs/<name>/out/` (orbit video, per-frame .ply splats, crop sheet, logs). SMPL-X is licensed: get it
from https://smpl-x.is.tue.mpg.de/ and point `SMPLX_DIR` at the unpacked `smplx` folder.

To run on any Linux box with a 24 GB+ NVIDIA GPU instead: `bash remote/setup.sh && bash remote/run.sh video.mp4 out`.

## Finishing (runs locally, no GPU rental)

```bash
# smooth demo video: RIFE x4 in-betweens plus a bounce loop (needs ComfyUI-Frame-Interpolation)
COMFYUI=~/ComfyUI python tools/demo_finish.py runs/full/out/orbit/orbit.mp4 demo.mp4 4 30

# web viewer: convert the per-frame splats (685 MB of .ply -> about 90 MB) and serve viewer/
python tools/ply2splat.py runs/full/out/seq/ply viewer/splat
cd viewer && python -m http.server 8000
```

## Licences

This repo: MIT. 4DAnyone, SplatKit (MIT), SAM 2.1 (Apache 2.0), GVHMR and SMPL-X keep their own licences; check them
before commercial use.
