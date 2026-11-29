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

Four clips so far cost $0.97 to $1.78 each, all in (RTX 3090 or 4090; a 3090 is cheaper per run but slower). Budget $3 per
clip to leave room for slower hosts and transfer fees.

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
4. Run a pilot (24 views, 11 frames, about an hour and well under a dollar) to prove the box, then the full clip:
   ```bash
   SMPLX_DIR=/path/to/smplx PILOT=1 vast/launch.sh my_clip.mp4 pilot 3
   SMPLX_DIR=/path/to/smplx          vast/launch.sh my_clip.mp4 full 4
   ```
   The last number is your budget in dollars: the launcher destroys the box before spending passes it.

Options (environment variables, all optional):

| Variable | What it does |
|---|---|
| `STRICT=1` | Stop right after the crop if the clip fails the check (subject out of frame). Costs a few cents instead of a full run. Camera motion is reported as a warning only. |
| `RIFE=2` or `RIFE=4` | Smooth the orbit with RIFE 4.9 in-between frames on the box (about a minute). Writes `orbit/orbit_smooth.mp4`. |
| `BOUNCE=1` | With RIFE: add the reverse pass for a seamless loop. `RIFE_FPS` sets the output rate (default 30). |
| `GPUS` | Cards to rent, cheapest estimated run first. Default `RTX_4090 L40S RTX_A6000 A40 RTX_3090`. |
| `MAX_HOURS` | Wall-time cap. Default: budget / hourly price. |
| `KEEP=1` | Leave the box running after the job (you destroy it). |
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

`site/` is the page template the `web` stage fills in; https://itsmetamike.github.io/mono-4dgs/ is the demo run.

## Licences

This repo: MIT. `tools/rife_arch.py` is RIFE (Practical-RIFE, hzwer, MIT) as packaged in ComfyUI-Frame-Interpolation (Fannovel16, MIT). 4DAnyone, SplatKit (MIT), SAM 2.1 (Apache 2.0), GVHMR and SMPL-X keep their own licences; check them
before commercial use.
