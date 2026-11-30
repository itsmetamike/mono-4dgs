# AGENTS.md

Instructions for a coding agent (Claude Code, Codex, Cursor, ...) helping someone run mono-4dgs: one video of a person
in, a 4D gaussian splat out, on one rented [Vast.ai](https://cloud.vast.ai/?ref_id=879419) GPU. Work through the steps
in order, one at a time, and confirm each one before moving on. Everything heavy runs on the rented GPU; the local
machine only needs bash, python3, rsync and ssh.

## Rules

- **Money.** Every run rents a GPU. The budget (the third argument) is required: tell the person the budget before you
  start a run. Run a pilot before the first full run. A typical full run costs $1 to $2; use a budget of `4` unless they
  choose otherwise. Never raise a budget, rerun a failed run or start another run without asking them first.
- **Vast auto top-up.** If the person has auto top-up on, Vast charges their card when credit runs low, so credit is
  not a spending limit. The launcher's budget is. Mention this once.
- **Secrets stay with the person.** Never ask them to paste the Vast API key, the SMPL-X password or the Hugging Face
  token into the chat, never echo them, never write them into a file in this repo or onto a command line you run.
  The person types them into their own terminal (the commands below). Environment variables they export themselves
  are fine.
- **SMPL-X is licensed to them personally.** Never commit it, upload it anywhere other than through the launcher, or
  download it for them with someone else's login.
- **Never leave a GPU running.** The launcher destroys the instance when it finishes, fails, hits the budget or is
  killed. After every run, check with `vastai show instances` that nothing is left, and tell the person.
- **Don't kill the launcher to "pause" a run.** Stopping it destroys the box and the run is lost. To reattach after a
  disconnect, run the exact same command again (same run name): it picks up the instance from `runs/<name>/instance_id`.
  Only one launcher per run name can run at a time. Every box carries the label `m4d-<run name>` in
  `vastai show instances`.
- **Keep the computer on.** The launcher on this computer guards the budget and brings the results home. Ask the person
  to keep it on and connected for the whole run (about 3.5 h; on a laptop, plugged in with the lid open).
  `vast/start.sh` keeps a Mac from idle-sleeping. If the computer sleeps anyway, the box protects itself: it destroys
  itself when the budget's time is up, or 45 min after the job ends if no launcher has checked in (the results are lost
  then, the money is not).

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
  exports in a separate terminal are not inherited by a coding agent's subshell: either export them before starting the
  agent in that shell, or have the person run the Step 7/8 start command in that terminal themselves.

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
30 fps are resampled to 30). A gently moving camera is fine. Check it (if `ffprobe` is installed locally; the launcher
runs the same check before renting when it is):

```bash
ffprobe -v error -select_streams v -show_entries stream=width,height,r_frame_rate,nb_frames -of csv=p=0 their_clip.mp4
```

If the person walks in at the start, set `CLIP_START` to the seconds to skip (e.g. `CLIP_START=0.5`). If you're unsure
the subject stays in frame, add `STRICT=1`: the run stops right after the crop check (a few cents) if they don't.

## Step 7: pilot (about an hour, well under a dollar)

24 views and 11 frames, to prove the box, the keys and SMPL-X before a full run. The launcher runs for a long time and
must keep running, so start it with `vast/start.sh`, which detaches it from your shell (it survives your session ending)
and works on macOS and Linux:

```bash
PILOT=1 SMPLX_DIR="$SMPLX_DIR" vast/start.sh their_clip.mp4 pilot 3
```

(Use the `SMPLX_USER`/`SMPLX_PASS` variables instead of `SMPLX_DIR` if they chose the login route; exported variables
are inherited.) Check progress with `tail -n 20 runs/pilot/launch.log` rather than a blocking `tail -f`. Read it about a
minute after starting. Before renting anything the launcher checks the
budget against an estimate for the cheapest matching GPU, the credit, the ssh key, SMPL-X and the video; any problem
shows as a `STOP (nothing rented): ...` line and nothing is spent. Otherwise the log shows the credit, the GPU it rented,
the real hourly rate, then one line per stage with the money spent so far. Success ends with `DONE: ...` and
`instance ... destroyed, confirmed gone`. Show the person `runs/pilot/out/orbit/orbit.mp4`.

## Step 8: full run (about 3.5 h, about $1.50)

```bash
SMPLX_DIR="$SMPLX_DIR" vast/start.sh their_clip.mp4 my_clip 4
```

Add any options in front of the command: `CLIP_START=0.5`, `STRICT=1`, `RIFE=2` (smoother orbit), `LABEL="My clip"`
(name on the page). The README's options table lists them all. Check `runs/my_clip/launch.log` a minute after starting
(for `STOP` lines), then every 20 to 30 minutes; the stages are setup, clip, crop, check, views (~1 h), export, train
(~1.5 to 2 h), orbit, smooth (if `RIFE` is set), web.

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
| `STOP (nothing rented): ...` | A check before renting failed and nothing was spent. The line says what to fix (budget below the estimate, credit, ssh key not registered, SMPL-X, video). Fix it, then run the same command again. |
| `a launcher for ... is already running` | That run is already going. Follow its `launch.log`; don't start a second one. |
| `no rentable offer matches right now` | No suitable GPU is free. Wait a few minutes and retry, or add cards to `GPUS`. |
| `check: FAIL: subject out of frame ...` | With `STRICT=1` the run stopped on purpose. Trim or pick a clip where the whole body stays in frame, or rerun without `STRICT` (the edges may smear). |
| `budget guard hit` | The run cost more than the budget and was stopped. Rerun with a higher budget, or with `GPUS=RTX_4090` for a faster card. |
| `time cap ... hit` | A slow host. Rerun; the launcher picks a new offer. |
| `instance never came up` | The host failed to start; the box was destroyed. Rerun with a new run name; it picks another offer. |
| `stalled: nothing written ... and the GPU is idle` | A step hung (often a download); the box was destroyed after the logs came home. Read the last lines of `runs/<name>/setup.log` and `runs/<name>/out/*.log`, tell the person, and ask before rerunning. |
| `the box stopped answering and Vast reports it as ...` | The host died; the box was destroyed. Rerun with a new run name, after asking. |
| `can't reach the box or Vast ...` | This computer's network is down. The launcher keeps guarding the budget, and the box's own backstop is armed. Nothing to do until the network is back. |
| `instance ... no longer exists` | You reattached to a run whose box is gone (destroyed by its backstop or by hand). Its results are lost; start again with a new run name, after asking. |
| `WARNING: instance ... may still be running` | Destroy it now: `vastai destroy instance <id> -y`, then check `vastai show instances`. |
| `job ended without ALL_DONE` | Read the last lines of `runs/<name>/setup.log`, `runs/<name>/run.log` and `runs/<name>/out/*.log` and tell the person what failed. The box is already destroyed; ask before rerunning. |

A finished or failed run leaves `runs/<name>/instance_id.destroyed`. To start the same name from scratch, use a new
run name instead.
