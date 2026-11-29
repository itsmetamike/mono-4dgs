# AGENTS.md

Instructions for a coding agent (Claude Code, Codex, Cursor, ...) helping someone run mono-4dgs: one video of a person
in, a 4D gaussian splat out, on one rented [Vast.ai](https://cloud.vast.ai/?ref_id=879419) GPU. Work through the steps
in order, one at a time, and confirm each one before moving on. Everything heavy runs on the rented GPU; the local
machine only needs bash, python3, rsync and ssh.

## Rules

- **Money.** Every run rents a GPU. Always pass a budget (the third argument to `vast/launch.sh`) and tell the person
  the budget before you start a run. Run a pilot before the first full run. A typical full run costs $1 to $2;
  use a budget of `4` unless they choose otherwise.
- **Secrets stay with the person.** Never ask them to paste the Vast API key, the SMPL-X password or the Hugging Face
  token into the chat, never echo them, never write them into a file in this repo or onto a command line you run.
  The person types them into their own terminal (the commands below). Environment variables they export themselves
  are fine.
- **SMPL-X is licensed to them personally.** Never commit it, upload it anywhere other than through the launcher, or
  download it for them with someone else's login.
- **Never leave a GPU running.** The launcher destroys the instance when it finishes, fails, hits the budget or is
  killed. After every run, check with `vastai show instances` that nothing is left, and tell the person.
- **Don't kill the launcher to "pause" a run.** Stopping it (`Ctrl-C` / `SIGTERM`) triggers its exit trap, which
  destroys the box and loses the run. To reattach after a disconnect while `runs/<name>/instance_id` still exists,
  check `ps` and `runs/<name>/launch.log` first so you don't start two watchers on the same box, then run the exact
  same command again (same run name).

## Step 1: Vast.ai account and credit

The person signs up at https://cloud.vast.ai/?ref_id=879419 and adds credit (Billing). $10 covers a pilot and a few
full runs. You can't do this step for them.

## Step 2: Vast CLI and API key

```bash
pip install vastai   # or: pipx install vastai (if system Python rejects bare pip)
```

Then ask the person to create an API key (Account > API keys on the Vast site) and run this themselves, pasting the
key into their own terminal:

```bash
vastai set api-key <their key>
```

Check it works without printing anything sensitive:

```bash
vastai show user --raw | python3 -c "import json,sys; print('credit: $', round(json.load(sys.stdin).get('credit', 0), 2))"
```

## Step 3: SSH key

The launcher connects to the box over ssh with `~/.ssh/id_ed25519` (or the private key in `VAST_SSH_KEY`).

```bash
test -f ~/.ssh/id_ed25519 || ssh-keygen -t ed25519 -N "" -f ~/.ssh/id_ed25519
vastai create ssh-key "$(cat ~/.ssh/id_ed25519.pub)"
```

If this key is already registered with Vast, the second command can be skipped.

## Step 4: SMPL-X (the body model)

The person registers at https://smpl-x.is.tue.mpg.de/ and accepts the licence. Then one of:

- **File:** they download "SMPL-X v1.1 (NPZ+PKL)", unzip it, and you set `SMPLX_DIR` to the folder that holds
  `SMPLX_NEUTRAL.npz` (the launcher uploads only that file, 104 MB). Check: `ls "$SMPLX_DIR/SMPLX_NEUTRAL.npz"`.
- **Login:** they export `SMPLX_USER` and `SMPLX_PASS` in their own terminal (e.g. `read -s SMPLX_PASS; export SMPLX_PASS`)
  and the box downloads the file itself, then deletes their login and the zip. Use this if their upload is slow. Note:
  exports in a separate terminal are not inherited by a coding agent's subshell—either export them before starting the
  agent in that shell, or have the person run the Step 7/8 launch command in that terminal themselves.

## Step 5 (optional): SAM 3 for better masks

The person requests access to https://huggingface.co/facebook/sam3, makes a read token at
https://huggingface.co/settings/tokens and exports it in their own terminal (same shell-inheritance note as Step 4):

```bash
read -s HF_TOKEN; export HF_TOKEN
```

The launcher sends it to the box over ssh stdin; the box downloads SAM 3 and deletes the token. Without it the crop
step uses SAM 2.1, which works fine for most clips.

## Step 6: the input video

What works: one person, whole body in frame for the whole clip, at least ~4 s (121 frames are used; sources above
30 fps are resampled to 30). A gently moving camera is fine. Check it (if `ffprobe` / `ffmpeg` is installed locally;
skip if not):

```bash
ffprobe -v error -select_streams v -show_entries stream=width,height,r_frame_rate,nb_frames -of csv=p=0 their_clip.mp4
```

If the person walks in at the start, set `CLIP_START` to the seconds to skip (e.g. `CLIP_START=0.5`). If you're unsure
the subject stays in frame, add `STRICT=1`: the run stops right after the crop check (a few cents) if they don't.

## Step 7: pilot (about an hour, well under a dollar)

24 views and 11 frames, to prove the box, the keys and SMPL-X before a full run. The launcher runs for a long time and
must keep running, so start it detached and watch its log:

```bash
mkdir -p runs/pilot
setsid nohup env PILOT=1 SMPLX_DIR="$SMPLX_DIR" vast/launch.sh their_clip.mp4 pilot 3 > runs/pilot/launcher.out 2>&1 &
```

Poll progress periodically instead of running a blocking `tail -f`:

```bash
tail -n 20 runs/pilot/launch.log
```

(Use the `SMPLX_USER`/`SMPLX_PASS` variables instead of `SMPLX_DIR` if they chose the login route; exported variables
are inherited.) The log shows the credit, the GPU it rented and the real hourly rate, then one line per stage with the
money spent so far. Success ends with `DONE: ...` and `instance ... destroyed, confirmed gone`. Show the person
`runs/pilot/out/orbit/orbit.mp4`.

## Step 8: full run (about 3.5 h, about $1.50)

```bash
mkdir -p runs/my_clip
setsid nohup env SMPLX_DIR="$SMPLX_DIR" vast/launch.sh their_clip.mp4 my_clip 4 > runs/my_clip/launcher.out 2>&1 &
```

Add any options in front of `vast/launch.sh` inside the `env`: `CLIP_START=0.5`, `STRICT=1`, `RIFE=2` (smoother orbit),
`LABEL="My clip"` (name on the page). The README's options table lists them all. Check `runs/my_clip/launch.log` every
20 to 30 minutes; the stages are setup, clip, crop, check, views (~1 h), export, train (~1.5 to 2 h), orbit, smooth (if `RIFE` is set), web.

## Step 9: results

In `runs/<name>/out/`:

- `orbit/orbit.mp4`: the 4D splat seen from a camera circling the subject.
- `web/`: the interactive page (drag to orbit while it plays). It needs a server that supports HTTP Range requests
  (do **not** use `python3 -m http.server`, which lacks Range support and breaks the viewer):
  `npx http-server runs/<name>/out/web -p 8080` (needs Node.js), then open http://localhost:8080. Any static host
  works too (GitHub Pages does).
- `crop/check.txt`: the clip check result.

Finish with `vastai show instances` and confirm to the person that nothing is still running.

## When something goes wrong

| Log line | What to do |
| --- | --- |
| `IndexError: list index out of range` (offer search) | No Vast offers matched the current `GPUS` / CUDA 12.8 filter. Retry shortly or widen `GPUS` (e.g. include `RTX_3090`, `A40`). |
| `check: FAIL: subject out of frame ...` | With `STRICT=1` the run stopped on purpose. Trim or pick a clip where the whole body stays in frame, or rerun without `STRICT` (the edges may smear). |
| `budget guard hit` | The run cost more than the budget and was stopped. Rerun with a higher budget, or with `GPUS=RTX_4090` for a faster card. |
| `time cap ... hit` | A slow host. Rerun; the launcher picks a new offer. |
| `instance never came up` | The host failed to start. Rerun; it picks another offer. |
| `WARNING: instance ... still listed` | Destroy it now: `vastai destroy instance <id> -y`, then check `vastai show instances`. |
| `job ended without ALL_DONE` | Read the last lines of the logs in `runs/<name>/out/*.log` and tell the person what failed. |

A finished or failed run leaves `runs/<name>/instance_id.destroyed`. To start the same name from scratch, use a new
run name instead.
