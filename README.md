![mono-4dgs. One video in. A 4D splat out.](docs/media/readme_title.png)

- **One video of a person becomes a 4D gaussian splat.** A splat per frame, 121 frames, that you can orbit while it plays.
- **Built on open source.** The pipeline stands on community work: [4DAnyone](https://github.com/ant-research/4DAnyone)
  for the camera views, [SAM 3](https://github.com/facebookresearch/sam3) for the masks and
  [Splatfacto](https://docs.nerf.studio/nerfology/methods/splat.html) on [gsplat](https://github.com/nerfstudio-project/gsplat)
  for training. Full list in [Credits](#credits).
- **Runs end to end on one rented GPU.** Built to run on [Vast.ai](https://cloud.vast.ai/?ref_id=879419): the launcher
  rents the box, every step runs there, the results come home and the box is destroyed.
- **About $1.50 a clip.** Roughly 3.5 hours on a 24 GB card, with a hard budget cap.

![mono-4dgs: the source video, the 48 generated views, the body fit and the 4D splat, on one clock](docs/media/readme_hero.gif)

Try the [interactive 4D viewer](https://itsmetamike.github.io/mono-4dgs/) (drag to orbit while it plays) and watch the
[explainer](site/media/explainer.mp4) (48 s).

## Pipeline

| Step | What it does |
| --- | --- |
| **1. Clip** | The first 121 frames of your video (about 4 s), resampled to 30 fps if the source is faster. `CLIP_START` skips a walk-in. |
| **2. Crop + mask** | [SAM 3](https://github.com/facebookresearch/sam3) masks the person in every frame from the text prompt "person" (without SAM 3 access it falls back to Faster R-CNN + SAM 2.1). The crop is the tightest 9:16 window that holds them in all frames, and a clip check flags a subject that leaves the frame. |
| **3. 48 views** | [4DAnyone](https://github.com/ant-research/4DAnyone) generates 48 synced camera views of the performance (16 per ring at -10, 15 and 35 degrees). |
| **4. Body fit** | 4DAnyone also fits a 3D body to the performance ([GVHMR](https://github.com/zju3dv/GVHMR) + [SMPL-X](https://smpl-x.is.tue.mpg.de/)), shown as the skeleton. |
| **5. Splat per frame** | The views become per-frame training sets ([BiRefNet](https://github.com/ZhengPeng7/BiRefNet) mattes + cameras), and [Splatfacto](https://docs.nerf.studio/nerfology/methods/splat.html) on [gsplat](https://github.com/nerfstudio-project/gsplat) trains one splat per frame, each warm-started from the last ([how](#frame-to-frame-training)). |
| **6. Orbit + page** | A 360 orbit video while the subject moves, and a ready-to-serve page with the live 4D viewer. Optional RIFE in-betweens for a smoother orbit. |

![The six steps on the karate clip](docs/media/pipeline.jpg)

## Results

Each example: the source video and the 4D splat seen from a camera circling the subject, frame for frame.

![Karate: source and 4D splat orbit](docs/media/readme_karate.gif)

![Dancer: source and 4D splat orbit](docs/media/readme_dancer.gif)

![Stretch: source and 4D splat orbit](docs/media/readme_stretch.gif)

All three play live in the [viewer](https://itsmetamike.github.io/mono-4dgs/). Footage from Pexels:
[karate](https://www.pexels.com/video/video-of-a-man-kicking-and-punching-7045243/),
[dancer](https://www.pexels.com/video/woman-doing-exercises-indoor-6525514/),
[stretch](https://www.pexels.com/video/a-woman-stretching-5510095/).

## What it costs

A typical run on one 24 GB GPU (RTX 3090 or 4090), all in: GPU, storage and transfer fees:

| Step | Time |
|---|---|
| Setup (installs, model downloads) | ~15 min |
| 48 views | ~1 h |
| Frameset export | ~15 min |
| Training, 121 frames | ~2 h |
| **Total** | **~3.5 h** |
| **Cost** | **~$1.50** |

A 4090 is faster, a 3090 cheaper per run. Most clips land between $1 and $2; set a $4 budget to leave room for slow hosts.

`vast/launch.sh` picks the cheapest offer for the job (GPU price times expected hours plus download fees) and guards
your money:

- **Before renting:** it refuses a budget below the estimate for that offer (a run stopped short only wastes money),
  credit that doesn't cover the run, an ssh key Vast doesn't know, missing SMPL-X and an unreadable video. Nothing is
  spent when a check fails.
- **While it runs:** it stops at your budget, counting the instance's real hourly rate plus transfer fees. It also stops
  a step that has hung (nothing written and the GPU idle for 40 min) and a host that has died.
- **When it ends:** it destroys the instance after it finishes, fails or is interrupted, and checks that it's really gone.
- **If your computer sleeps or the launcher dies:** the box destroys itself when the budget's time is up, or 45 min
  after the job ends with no launcher checking in.

## Run it

Using a coding agent (Claude Code, Codex, Cursor)? Point it at [AGENTS.md](AGENTS.md): it walks the agent through every step below, keeps your keys out of the chat and never leaves a GPU running.

Everything runs on one rented Vast.ai GPU, on your own account: the launcher rents the box, every step runs there, the
results come home and the box is destroyed. Your machine only needs bash, python3, rsync and ssh.

1. Make a Vast.ai account and add credit ([sign up](https://cloud.vast.ai/?ref_id=879419), referral link).
2. Install the Vast CLI, add your API key (Account > API keys) and register an ssh key:
   ```bash
   pip install vastai
   vastai set api-key <your key>
   vastai create ssh-key "$(cat ~/.ssh/id_ed25519.pub)"     # or point VAST_SSH_KEY at another private key
   ```
3. SMPL-X (the body model) is licensed to you personally, so it is never part of this repo. Register at
   https://smpl-x.is.tue.mpg.de/ and accept the licence. Then either:
   - download "SMPL-X v1.1 (NPZ+PKL)", unzip it and point `SMPLX_DIR` at the folder holding `SMPLX_NEUTRAL.npz`
     (the only file used, 104 MB; the launcher uploads it to the box), or
   - set `SMPLX_USER` and `SMPLX_PASS` to your SMPL-X login and leave `SMPLX_DIR` unset: the box downloads the file
     itself (no upload from your machine), then deletes your login and the zip.
4. Optional but better masks: request access to [SAM 3](https://huggingface.co/facebook/sam3) on Hugging Face, make a
   read token and set it as `HF_TOKEN`. The launcher sends it to the box (never on a command line), the box downloads
   SAM 3 and deletes the token. Without it the crop step uses SAM 2.1.
5. Run a pilot (24 views, 11 frames, about an hour and well under a dollar) to prove the box, then the full clip:
   ```bash
   SMPLX_DIR=/path/to/smplx PILOT=1 vast/launch.sh my_clip.mp4 pilot 3
   SMPLX_DIR=/path/to/smplx          vast/launch.sh my_clip.mp4 full 4
   ```
   The last number is your budget in dollars (required): the launcher destroys the box before spending passes it.
   `vast/start.sh` takes the same arguments and runs the launcher in the background, so closing the terminal doesn't
   stop it (follow `runs/<name>/launch.log`). Rerun the same command to reattach.

Options (environment variables, all optional):

| Variable | What it does |
|---|---|
| `HF_TOKEN` | Your Hugging Face token with SAM 3 access: masks from SAM 3 instead of SAM 2.1. |
| `CLIP_START` | Seconds to skip at the start of the video (e.g. `0.4` if the subject walks in). |
| `STRICT=1` | Stop right after the crop if the clip fails the check (subject out of frame). Costs a few cents instead of a full run. Camera motion is reported as a warning only. |
| `RIFE=2` or `RIFE=4` | Smooth the orbit with RIFE 4.9 in-between frames on the box (about a minute). Writes `orbit/orbit_smooth.mp4`. |
| `BOUNCE=1` | With RIFE: add the reverse pass for a seamless loop. `RIFE_FPS` sets the output rate (default 30). |
| `GPUS` | Cards to rent, cheapest estimated run first. Default `RTX_4090 L40S RTX_A6000 A40 RTX_3090`. |
| `MAX_HOURS` | Wall-time cap. Default: budget / hourly price. |
| `STALL_MIN` | Minutes with nothing written and the GPU idle before a run counts as hung and is stopped. Default 40. |
| `KEEP=1` | Leave the box running after the job, with no budget guard or backstop once the launcher exits: you destroy it. |
| `PULL_PLY=1` | Also bring home the raw per-frame .ply splats (about 700 MB). |
| `LABEL`, `CLIP`, `CLIP_URL` | Name and footage credit shown on the run's page (`out/web`), next to its real cost and time. |

Input: any video of one person, whole body in frame the whole time (a gently moving camera is fine). The first 121 frames are used (about 4 s; sources
above 30 fps are resampled to 30 first). The pipeline crops to the tightest 9:16 window that holds the subject.

## What comes home

`runs/<name>/out/`:

- `orbit/orbit.mp4`: the 360 orbit while the subject moves, 1080x1920 (plus `orbit_smooth.mp4` with `RIFE`)
- `web/`: a ready-to-serve page for this run: the live 4D viewer (source video and splat on one clock) and the five
  steps, with this clip's own media. Serve it with any static host that supports range requests (GitHub Pages does).
- `crop/`: the crop sheet, the clip check (`check.txt`, `check_sheet.jpg`) and the per-frame masks
- logs for every stage and `progress.log` with timings

`site/` is the page template the `web` stage fills in; https://itsmetamike.github.io/mono-4dgs/ shows the demo runs.

## Under the hood

- **Stable long sequences.** Warm-starting each frame from the last is fast, but stale gaussians pile up (68k to 300k
  by frame 50 in our tests) and show as ghosting. A per-frame opacity decay plus small opacity, scale and shape
  penalties keep the count near 23k for all 121 frames.
- **Clean colour.** A teal fringe at the silhouette turned out to be view-dependent colour (spherical harmonics)
  overfitting where the generated views disagree. Rendering base colour removes it.
- **Input handling.** SAM 3 masks from a text prompt, the tightest 9:16 crop across the whole clip, a clip check that
  stops a bad clip for a few cents (`STRICT=1`), fps resampling and `CLIP_START`.

### Frame-to-frame training

Frame 0 trains from scratch (30,000 steps). Every frame after starts from the one before and trains for 2,000 steps,
so each frame costs about half a minute. At the start of each frame every opacity is scaled by 0.7: gaussians that are
still needed earn their opacity back within a few hundred steps, and the ones the new pose no longer uses fade below
the prune threshold. Small L1 penalties on opacity and scale, and a hinge on needle and sheet shapes, keep the splat
lean. The count holds near 23,000 for the whole clip. This lives in `patches/splatkit-warm-start.patch`; tune it with
`SK_WARM_DECAY`, `SK_OPA_REG`, `SK_SCALE_REG`, `SK_ANISO_REG`.

### Colour fringe

The trainer learns view-dependent colour (spherical harmonics, degree 3). At the silhouette, seen from angles none of
the generated views cover well, those terms overfit and show as a teal fringe on the side of the body and hair.
Rendering base colour only removes it and costs a little sheen on shiny clothes. `tools/orbit360.py` does this by
default; `ORBIT_SH=3` brings the full colour back.

## Credits

| What | Used for | Licence |
|---|---|---|
| [4DAnyone](https://github.com/ant-research/4DAnyone) (ant-research) | the 48 synced views and the body fit | see repo |
| [GVHMR](https://github.com/zju3dv/GVHMR) + [SMPL-X](https://smpl-x.is.tue.mpg.de/) | the body model behind the fit | SMPL-X: non-commercial, per user |
| [SAM 3](https://github.com/facebookresearch/sam3) (Meta) | the subject masks, from the text prompt "person" | SAM License (gated weights, your own HF access) |
| [SAM 2.1](https://github.com/facebookresearch/sam2) (Meta) + [Faster R-CNN](https://pytorch.org/vision/stable/models/faster_rcnn.html) | the fallback masks without SAM 3 access | Apache 2.0, BSD-3 |
| [BiRefNet](https://github.com/ZhengPeng7/BiRefNet) | the training mattes | MIT |
| [Splatfacto](https://docs.nerf.studio/nerfology/methods/splat.html) ([nerfstudio](https://github.com/nerfstudio-project/nerfstudio)) | the splat trainer, as reimplemented in ComfyUI-SplatKit | Apache 2.0 |
| [gsplat](https://github.com/nerfstudio-project/gsplat) | rasterization and densification | Apache 2.0 |
| [ComfyUI-SplatKit](https://github.com/mickmumpitz/ComfyUI-SplatKit) (mickmumpitz) | the frameset exporter and per-frame training loop we patch | MIT |
| [RIFE](https://github.com/hzwer/Practical-RIFE) via [ComfyUI-Frame-Interpolation](https://github.com/Fannovel16/ComfyUI-Frame-Interpolation) | the smooth orbit in-betweens (`tools/rife_arch.py`) | MIT |
| [Spark](https://github.com/sparkjsdev/spark) + [three.js](https://threejs.org/) | the web viewer | MIT |
| [Pexels](https://www.pexels.com/license/) | the demo footage | Pexels licence |

This repo: MIT. Every model keeps its own licence; check them before commercial use.

A brutus labs project by [itsmetamike](https://github.com/itsmetamike), built to run on [Vast.ai](https://cloud.vast.ai/?ref_id=879419).
