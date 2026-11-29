#!/bin/bash
# vast/launch.sh <video> <run_name> [max_usd]
# Rents one Vast.ai GPU, installs the pipeline (remote/setup.sh), runs it (remote/run.sh), copies the results back to
# runs/<run_name>/ and destroys the instance. A budget guard destroys the box once max_usd (default 15) would be passed.
# Needs: vastai CLI with an API key (~/.config/vastai/vast_api_key), an ssh key registered with Vast, SMPLX_DIR set to
# your SMPL-X folder (or SMPLX_USER + SMPLX_PASS: the box downloads it with your own login). PILOT=1 and STRICT=1 pass through
# to run.sh. LABEL, CLIP, CLIP_URL (optional) go into the run's page facts. HF_TOKEN (optional, with access to the gated
# facebook/sam3) makes the crop step use SAM 3; CLIP_START=seconds skips the start of the video. RIFE=2|4 (+ BOUNCE=1, RIFE_FPS) adds a smoothed orbit, orbit/orbit_smooth.mp4. MAX_HOURS caps wall time (default max_usd / price). Optional NOTIFY="cmd" gets each status line as $1.
set -euo pipefail
VID=$(realpath "$1"); NAME=$2; MAX_USD=${3:-15}
HERE=$(cd "$(dirname "$0")/.." && pwd); RUN=$HERE/runs/$NAME; mkdir -p "$RUN"
VAST=${VAST:-vastai}; KEY=${VAST_SSH_KEY:-$HOME/.ssh/id_ed25519}; SMPLX_DIR=${SMPLX_DIR:-}
[ -n "$SMPLX_DIR" ] || { [ -n "${SMPLX_USER:-}" ] && [ -n "${SMPLX_PASS:-}" ]; } || { echo "set SMPLX_DIR to your smplx folder, or SMPLX_USER and SMPLX_PASS"; exit 1; }
IMAGE=${IMAGE:-pytorch/pytorch:2.8.0-cuda12.8-cudnn9-devel}
GPUS=${GPUS:-"RTX_4090 L40S RTX_A6000 A40 RTX_3090"}; DISK=${DISK:-120}
say() { echo "$(date '+%F %T') $*" | tee -a "$RUN/launch.log"; [ -n "${NOTIFY:-}" ] && $NOTIFY "vast $NAME: $*" >/dev/null 2>&1 || true; }

ID=$(cat "$RUN/instance_id" 2>/dev/null || true)
if [ -z "$ID" ]; then
  CREDIT=$($VAST show user --raw | python3 -c "import json,sys;print(round(json.load(sys.stdin).get('credit',0),2))")
  say "credit \$$CREDIT, budget \$$MAX_USD"
  # rank by estimated total: GPU hours for a full run on that card + ~40 GB of downloads (some hosts charge per GB)
  OFFER=$($VAST search offers "num_gpus=1 gpu_ram>=24 reliability>0.98 inet_down>=500 disk_space>=$DISK cuda_vers>=12.8 direct_port_count>=1 rentable=true verified=true" -o dph --raw \
    | GPUS="$GPUS" python3 -c "
import json,os,sys
hours={'RTX 4090':3.5,'L40S':3.5,'RTX A6000':5,'A40':5,'RTX 3090':5}
ok=[g.replace('_',' ') for g in os.environ['GPUS'].split()]
o=[x for x in json.load(sys.stdin) if x['gpu_name'] in ok]
for x in o: x['est']=x['dph_total']*hours.get(x['gpu_name'],5)+(x.get('inet_down_cost') or 0)*40
o.sort(key=lambda x:x['est'])
x=o[0]; print(x['id'], x['dph_total'], x['gpu_name'].replace(' ','_'), round(x['est'],2))")
  read OID DPH GPU EST <<<"$OFFER"
  say "renting offer $OID: $GPU at \$$DPH/h, est. full run \$$EST (budget = $(python3 -c "print(round($MAX_USD/$DPH,1))") h)"
  ID=$($VAST create instance "$OID" --image "$IMAGE" --disk $DISK --ssh --direct --raw | python3 -c "import json,sys;print(json.load(sys.stdin)['new_contract'])")
  echo "$ID" > "$RUN/instance_id"; echo "$DPH" > "$RUN/dph"; date +%s > "$RUN/t_start"
fi
DPH=$(cat "$RUN/dph"); T_START=$(cat "$RUN/t_start")
spent() { python3 -c "print(round(($(date +%s)-$T_START)/3600*$DPH,2))"; }
# destroy (-y: without it the CLI prompts and aborts) and confirm the instance is really gone before reporting it
down() {
  for t in 1 2 3 4 5; do
    $VAST destroy instance "$ID" -y >/dev/null 2>&1 || true; sleep 15
    if ! $VAST show instances --raw | python3 -c "import json,sys;sys.exit(0 if any(str(x['id'])=='$ID' for x in json.load(sys.stdin)) else 1)"; then
      say "instance $ID destroyed, confirmed gone (GPU time ~\$$(spent))"; mv -f "$RUN/instance_id" "$RUN/instance_id.destroyed"; return 0; fi
  done
  say "WARNING: instance $ID still listed after 5 destroy attempts, destroy it by hand NOW"; return 1
}
# any exit (error, Ctrl-C, kill) destroys the box unless KEEP=1: a crashed launcher must never leave a GPU billing
trap '[ "${KEEP:-0}" = 1 ] || [ ! -f "$RUN/instance_id" ] || down' EXIT INT TERM
MAX_HOURS_SET=${MAX_HOURS:-}; MAX_HOURS=${MAX_HOURS:-$(python3 -c "print(round($MAX_USD/$DPH,2))")}

for i in $(seq 120); do
  S=$($VAST show instance "$ID" --raw 2>/dev/null | python3 -c "import json,sys;d=json.load(sys.stdin);print(d.get('actual_status'), d.get('public_ipaddr'), (d.get('ports') or {}).get('22/tcp',[{}])[0].get('HostPort'))" || true)
  read ST IP PORT <<<"$S"; [ "$ST" = running ] && [ "$PORT" != None ] && break; sleep 10
done
[ "${ST:-}" = running ] || { say "instance never came up ($S)"; down; exit 1; }
# the search price leaves out storage and transfer fees: from here the budget guard uses the instance's real hourly total
# (GPU + storage) plus 10 % for per-GB transfer charges
REAL=$($VAST show instance "$ID" --raw 2>/dev/null | python3 -c "import json,sys;print(round(json.load(sys.stdin).get('dph_total',0)*1.1,4))" || echo 0)
if python3 -c "import sys;sys.exit(0 if $REAL > $DPH else 1)"; then
  say "real rate \$$REAL/h incl. storage + transfer margin (search said \$$DPH/h)"; DPH=$REAL; echo "$DPH" > "$RUN/dph"
  MAX_HOURS=${MAX_HOURS_SET:-$(python3 -c "print(round($MAX_USD/$DPH,2))")}
fi
SSH="ssh -i $KEY -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=15 -o ServerAliveInterval=30 root@$IP"
for i in $(seq 30); do $SSH true 2>/dev/null && break; sleep 10; done
say "up: $IP:$PORT"

if ! $SSH test -f /workspace/STARTED 2>/dev/null; then
  RS="rsync -a -e \"ssh -i $KEY -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null\""
  eval $RS --exclude runs --exclude .git "$HERE/" root@$IP:/workspace/pipeline/
  if [ -n "$SMPLX_DIR" ]; then eval $RS "'--include=SMPLX_NEUTRAL.npz'" "'--exclude=*'" "$SMPLX_DIR/" root@$IP:/workspace/smplx/
  else printf "%s\n%s\n" "$SMPLX_USER" "$SMPLX_PASS" | $SSH "umask 077; cat > /workspace/.smplx_cred"; fi   # via stdin: never on a command line
  if [ -n "${HF_TOKEN:-}" ]; then printf "%s\n" "$HF_TOKEN" | $SSH "umask 077; cat > /workspace/.hf_token"; fi   # same for the HF token
  eval $RS "$VID" root@$IP:/workspace/input.mp4
  $SSH "touch /workspace/STARTED; cd /workspace && tmux new -d -s job 'export RIFE=${RIFE:-} BOUNCE=${BOUNCE:-0} RIFE_FPS=${RIFE_FPS:-30} STRICT=${STRICT:-0} RUN_ID=$NAME CLIP_START=${CLIP_START:-}; bash pipeline/remote/setup.sh > setup.log 2>&1 && PILOT=${PILOT:-0} bash pipeline/remote/run.sh input.mp4 out > run.log 2>&1; touch /workspace/JOB_EXIT'"
  say "setup + run started"
fi

LAST=""
while true; do
  if python3 -c "import sys;sys.exit(0 if $(spent) + $DPH*0.25 < $MAX_USD else 1)"; then :; else say "budget guard hit at \$$(spent)"; break; fi
  if python3 -c "import sys;sys.exit(0 if ($(date +%s)-$T_START)/3600 < $MAX_HOURS else 1)"; then :; else say "time cap ${MAX_HOURS} h hit"; break; fi
  P=$($SSH "tail -1 /workspace/out/progress.log 2>/dev/null || tail -1 /workspace/setup.log; test -f /workspace/JOB_EXIT && echo JOB_EXIT; true" 2>/dev/null || echo "ssh failed")
  NOW=$(echo "$P" | grep -v JOB_EXIT | tail -1)
  [ "$NOW" != "$LAST" ] && say "$NOW (spent ~\$$(spent))" && LAST=$NOW
  echo "$P" | grep -q JOB_EXIT && break
  sleep 60
done

say "pulling results"
RSP="rsync -a -e \"ssh -i $KEY -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null\""
eval $RSP root@$IP:/workspace/'{setup.log,run.log}' "$RUN/" || true
# excludes first: rsync uses the first matching rule, so views/ and frameset/ must be dropped before *.mp4 / *.jpg match
eval $RSP --exclude='/views/***' --exclude='/frameset/***' --exclude='/result/***' --include='*/' --include='*.log' --include='*.done' \
  --include='ALL_DONE' --include='*.txt' --include='*.jpg' --include='*.mp4' --include='web/***' --include='crop/***' \
  $([ "${PULL_PLY:-0}" = 1 ] && echo "'--include=seq/ply/***'") --exclude='*' root@$IP:/workspace/out/ "$RUN/out/" || true
[ -f "$RUN/out/ALL_DONE" ] && say "DONE: $RUN/out/orbit/orbit.mp4, page in $RUN/out/web" || say "job ended without ALL_DONE ($(tail -1 "$RUN/out/crop/check.txt" 2>/dev/null)), see $RUN/run.log"
# page facts: what this run really cost and how long it took, for the badges on the run's page
if [ -f "$RUN/out/web/runs.json" ]; then
  COST=$(spent) MIN=$(grep -o "all done in [0-9]*" "$RUN/out/progress.log" 2>/dev/null | grep -o "[0-9]*$") python3 - "$RUN/out/web/runs.json" <<'PY' || true
import json, os, sys
p = sys.argv[1]; d = json.load(open(p)); r = d["runs"][0]
m = int(os.environ.get("MIN") or 0)
r["cost"] = f'{float(os.environ["COST"]):.2f}'
if m: r["time"] = f"{m // 60} h {m % 60} min" if m >= 60 else f"{m} min"
for k, e in (("label", "LABEL"), ("clip", "CLIP"), ("clip_url", "CLIP_URL")):
    if os.environ.get(e): r[k] = os.environ[e]
json.dump(d, open(p, "w"), indent=1)
PY
fi
[ "${KEEP:-0}" = 1 ] && say "KEEP=1: instance $ID left running" || down
trap - EXIT
