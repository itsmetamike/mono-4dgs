# one video -> 4D splat, on a rented GPU

Give it one video of a person. It builds a 4D gaussian splat of them (one splat per frame, 121 frames) and renders a
360 orbit while they move. The whole thing runs on a single rented Vast.ai GPU and tears the box down afterwards.

## Pipeline

1. **Clip**: first 121 frames, 1080x1920.
2. **Crop**: Faster R-CNN finds the person, SAM 2.1 masks them in every frame, and the crop is the tightest 9:16 window
   that holds them in all frames.
3. **Views**: [4DAnyone](https://github.com/ant-research/4DAnyone) generates 48 synced camera views (16 per ring at
   -10, 15 and 35 degrees).
4. **Frameset**: [ComfyUI-SplatKit](https://github.com/mickmumpitz/ComfyUI-SplatKit) exports the views as per-frame
   training sets (BiRefNet mattes + cameras).
5. **Train**: SplatKit's per-frame trainer, warm-started frame to frame, with our ghost fix (below).
6. **Render**: orbit video, 1080x1920, 24 fps.

## Ghost fix

Warm-starting each frame from the previous one leaves stale gaussians behind. They pile up (68k -> 300k by frame 50)
and show as translucent sheets from in-between angles. `patches/splatkit-ghost-fix.patch` multiplies every opacity by
0.7 at the start of each warm frame, so gaussians that are still needed earn their opacity back within a few hundred
steps and stale ones fade below the prune threshold. It also adds small L1 penalties on opacity and scale, and a hinge
on needle/sheet shapes. With it the count stays near 30k and the ghost is gone. Tune with `SK_WARM_DECAY`,
`SK_OPA_REG`, `SK_SCALE_REG`, `SK_ANISO_REG`.

## Run it

```bash
pip install vastai && vastai set api-key <key> && vastai create ssh-key "$(cat ~/.ssh/id_ed25519.pub)"
SMPLX_DIR=/path/to/smplx PILOT=1 vast/launch.sh my_clip.mp4 pilot 3     # 24 views, 11 frames: proves the box
SMPLX_DIR=/path/to/smplx          vast/launch.sh my_clip.mp4 full 15    # full run, $15 budget guard
```

Results land in `runs/<name>/out/` (orbit video, per-frame .ply splats, crop sheet, logs). SMPL-X is licensed: get it
from https://smpl-x.is.tue.mpg.de/ and point `SMPLX_DIR` at the unpacked `smplx` folder.

To run on any Linux box with a 24 GB+ NVIDIA GPU instead: `bash remote/setup.sh && bash remote/run.sh video.mp4 out`.

## Licences

This repo: MIT. 4DAnyone, SplatKit (MIT), SAM 2.1 (Apache 2.0), GVHMR and SMPL-X keep their own licences; check them
before commercial use.
