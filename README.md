# one video -> 4D splat, on a rented GPU

Give it one video of a person. It builds a 4D gaussian splat of them (one splat per frame, 121 frames) and renders a
360 orbit while they move. Built to run on [Vast.ai](https://cloud.vast.ai/?ref_id=879419): one rented GPU does the
whole job, and the box is destroyed afterwards.

**Try it:** [interactive 4D viewer](https://itsmetamike.github.io/mono-4dgs/) (drag to orbit while it plays).
Source clip: [Pexels 5510095](https://www.pexels.com/video/a-woman-stretching-5510095/).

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
5. **Train**: SplatKit's per-frame trainer, warm-started frame to frame (below).
6. **Render**: orbit video, 1080x1920, 24 fps, base colour only (see below).

## Frame-to-frame training

Frame 0 trains from scratch (30,000 steps). Every frame after starts from the one before and trains for 2,000 steps,
so each frame costs about half a minute. At the start of each frame every opacity is scaled by 0.7: gaussians that are
still needed earn their opacity back within a few hundred steps, and the ones the new pose no longer uses fade below
the prune threshold. Small L1 penalties on opacity and scale, and a hinge on needle and sheet shapes, keep the splat
lean. The count holds near 23,000 for the whole clip. This lives in `patches/splatkit-warm-start.patch`; tune it with
`SK_WARM_DECAY`, `SK_OPA_REG`, `SK_SCALE_REG`, `SK_ANISO_REG`.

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
RIFE=4 BOUNCE=1 SMPLX_DIR=/path/to/smplx vast/launch.sh my_clip.mp4 full 15   # same, plus a smoothed orbit
```

`RIFE=2|4` is optional: after the orbit it inserts RIFE 4.9 in-between frames on the rented GPU (about a minute,
a few cents) and writes `orbit/orbit_smooth.mp4`; `BOUNCE=1` adds the reverse pass for a seamless loop, `RIFE_FPS` sets
the output rate (default 30).

Results land in `runs/<name>/out/` (orbit video, per-frame .ply splats, crop sheet, logs). SMPL-X is licensed: get it
from https://smpl-x.is.tue.mpg.de/ and point `SMPLX_DIR` at the unpacked `smplx` folder.

To run on any Linux box with a 24 GB+ NVIDIA GPU instead: `bash remote/setup.sh && bash remote/run.sh video.mp4 out`.

## Finishing (runs locally, no GPU rental)

```bash
# smooth demo video: RIFE 4.9 in-betweens (x4) plus a bounce loop; weights: rife49.pth (see remote/setup.sh)
python tools/rife.py runs/full/out/orbit/orbit.mp4 demo.mp4 --mul 4 --fps 30 --bounce --weights rife49.pth

# web viewer: convert the per-frame splats (685 MB of .ply -> about 90 MB) and serve viewer/
python tools/ply2splat.py runs/full/out/seq/ply viewer/splat
cd viewer && python -m http.server 8000
```

## Project page

`site/` is the project page (https://itsmetamike.github.io/mono-4dgs/): the source video and the live 4D splat on one
clock, plus the five steps. Serve it with the splats from `tools/ply2splat.py` in `site/splat/`. `tools/make_site_media.py`
rebuilds the step clips from a run.

## Licences

This repo: MIT. `tools/rife_arch.py` is RIFE (Practical-RIFE, hzwer, MIT) as packaged in ComfyUI-Frame-Interpolation (Fannovel16, MIT). 4DAnyone, SplatKit (MIT), SAM 2.1 (Apache 2.0), GVHMR and SMPL-X keep their own licences; check them
before commercial use.
