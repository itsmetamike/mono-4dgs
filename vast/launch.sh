#!/bin/bash
# vast/launch.sh <video> <run_name> <budget_usd>
# Rents one Vast.ai GPU, installs the pipeline (remote/setup.sh), runs it (remote/run.sh), copies the results back to
# runs/<run_name>/ and destroys the instance. Use vast/start.sh to run it detached from your terminal.
#
# Money safety, in order:
#   1. Before renting: the budget is required; the cheapest matching offer's estimate must fit in it (a run the guard
#      would stop before the end only wastes money); your Vast credit must cover the estimate; the ssh key, SMPL-X and
#      the video are checked locally. Nothing is rented if any check fails.
#   2. While it runs: a budget guard (time x the instance's real hourly rate + transfer fees) and a time cap; a stall
#      check (nothing written and the GPU idle for STALL_MIN minutes); a box that stops answering is checked with Vast and
#      destroyed if it is no longer running. Every exit (finish, failure, guard, Ctrl-C, kill, closed terminal) destroys
#      the instance and confirms it is gone, unless KEEP=1.
#   3. On the box: remote/watchdog.sh destroys the instance by itself when the budget's time is up, or when the job has
#      ended and no launcher has checked in for 45 min (your computer slept or the launcher died).
# Rerun the exact same command (same run name) to reattach to a running instance.
#
# Needs: vastai CLI with your API key, an ssh key registered with Vast (VAST_SSH_KEY, default ~/.ssh/id_ed25519), and
# SMPL-X: SMPLX_DIR (folder with SMPLX_NEUTRAL.npz; only that file is uploaded) or SMPLX_USER + SMPLX_PASS (the box
# downloads it with your login). Optional: PILOT=1, STRICT=1, HF_TOKEN (SAM 3), CLIP_START, RIFE=2|4 (+ BOUNCE=1,
# RIFE_FPS), LABEL / CLIP / CLIP_URL (page facts), GPUS, MAX_HOURS, STALL_MIN (default 40), KEEP=1, PULL_PLY=1,
# NOTIFY="cmd" (gets each status line as $1).
set -euo pipefail
if [ $# -ne 3 ]; then echo "usage: vast/launch.sh <video> <run_name> <budget_usd>   (the budget is required, e.g. 4)"; exit 1; fi
VID=$(realpath "$1"); NAME=$2; MAX_USD=$3
python3 -c "import sys;v=float(sys.argv[1]);sys.exit(0 if 0<v<100 else 1)" "$MAX_USD" 2>/dev/null \
  || { echo "budget must be a number of dollars between 0 and 100, e.g. 4"; exit 1; }
case "$NAME" in ""|*[!A-Za-z0-9_.-]*) echo "run name: letters, digits, . _ - only"; exit 1;; esac
HERE=$(cd "$(dirname "$0")/.." && pwd); RUN=$HERE/runs/$NAME; mkdir -p "$RUN"
VAST=${VAST:-vastai}; KEY=${VAST_SSH_KEY:-$HOME/.ssh/id_ed25519}; SMPLX_DIR=${SMPLX_DIR:-}
IMAGE=${IMAGE:-pytorch/pytorch:2.8.0-cuda12.8-cudnn9-devel}
GPUS=${GPUS:-"RTX_4090 L40S RTX_A6000 A40 RTX_3090"}; DISK=${DISK:-120}; STALL_MIN=${STALL_MIN:-40}
# the log line always reaches the log; the terminal copy may be gone (closed window), which must not stop the launcher
say() { local l; l="$(date '+%F %T') $*"; echo "$l" >> "$RUN/launch.log"; echo "$l" 2>/dev/null || true
        if [ -n "${NOTIFY:-}" ]; then $NOTIFY "vast $NAME: $*" >/dev/null 2>&1 || true; fi; }
stop() { say "STOP (nothing rented): $*"; exit 1; }
num() { python3 -c "import json,sys;d=json.load(sys.stdin);print(d.get('$1') or 0)"; }

# one launcher per run name: two would manage (and destroy) the same box
LOCK=$RUN/launcher.pid
if [ -f "$LOCK" ] && kill -0 "$(cat "$LOCK")" 2>/dev/null; then echo "a launcher for $NAME is already running (pid $(cat "$LOCK")); follow runs/$NAME/launch.log"; exit 1; fi
echo $$ > "$LOCK"; trap 'rm -f "$LOCK"' EXIT

DPH=0; T_START=$(date +%s); XFER=0   # replaced from runs/<name>/ once an instance exists
spent() { python3 -c "print(round(($(date +%s)-$T_START)/3600*$DPH+$XFER,2))"; }
# destroy (-y: without it the CLI prompts and aborts) and confirm the instance is really gone before reporting it
down() {
  for t in 1 2 3 4 5; do
    $VAST destroy instance "$ID" -y >/dev/null 2>&1 || true; sleep 15
    if L=$($VAST show instances --raw 2>/dev/null) && ! echo "$L" | python3 -c "import json,sys;sys.exit(0 if any(str(x['id'])=='$ID' for x in json.load(sys.stdin)) else 1)"; then
      say "instance $ID destroyed, confirmed gone (cost ~\$$(spent))"; mv -f "$RUN/instance_id" "$RUN/instance_id.destroyed"; return 0; fi
  done
  say "WARNING: instance $ID may still be running after 5 destroy attempts: run vastai destroy instance $ID -y and check vastai show instances"; return 1
}
# every exit destroys the box unless KEEP=1; Ctrl-C / kill become a normal exit so this runs once and the launcher stops.
# A closed terminal (HUP) is ignored: the launcher keeps going and keeps guarding the budget.
# LEAVE=1 marks exits where the box is fine and only this launcher has a problem (reattach with no network): keep it
cleanup() { if [ "${KEEP:-0}" != 1 ] && [ "${LEAVE:-0}" != 1 ] && [ -f "$RUN/instance_id" ]; then down || true; fi; rm -f "$LOCK"; }
trap cleanup EXIT; trap 'exit 130' INT; trap 'exit 143' TERM; trap '' HUP
ID=$(cat "$RUN/instance_id" 2>/dev/null || true)
if [ -n "$ID" ]; then
  # reattach: only to an instance that still exists (a failed CLI call is not proof that it is gone)
  REATTACH=1
  LIST=$($VAST show instances --raw) || { LEAVE=1; echo "can't reach Vast (vastai show instances failed); the box keeps running, try again"; exit 1; }
  if ! echo "$LIST" | python3 -c "import json,sys;sys.exit(0 if any(str(x['id'])=='$ID' for x in json.load(sys.stdin)) else 1)"; then
    mv -f "$RUN/instance_id" "$RUN/instance_id.gone"; rm -f "$LOCK"
    say "instance $ID from the earlier launch of $NAME no longer exists, so its results are gone; start again with a new run name"; exit 1
  fi
  say "reattaching to instance $ID"
else
  # ---------------------------------------------------------------- checks before any money is spent
  [ -f "$KEY" ] || stop "no ssh key at $KEY: create one (ssh-keygen -t ed25519) or set VAST_SSH_KEY"
  PUB=$(cat "$KEY.pub" 2>/dev/null || ssh-keygen -y -P "" -f "$KEY" 2>/dev/null || true)
  if [ -n "$PUB" ]; then
    if KEYS=$($VAST show ssh-keys --raw 2>/dev/null); then
      echo "$KEYS" | grep -qF "$(echo "$PUB" | awk '{print $2}')" \
        || stop "your ssh key ($KEY.pub) isn't registered with Vast: vastai create ssh-key \"\$(cat $KEY.pub)\""
    else say "note: couldn't list your Vast ssh keys to check this one is registered"; fi
  fi
  if [ -n "$SMPLX_DIR" ]; then
    [ -f "$SMPLX_DIR/SMPLX_NEUTRAL.npz" ] || stop "SMPLX_DIR=$SMPLX_DIR has no SMPLX_NEUTRAL.npz (point it at the folder that holds it)"
  elif [ -n "${SMPLX_USER:-}" ] && [ -n "${SMPLX_PASS:-}" ]; then
    if [ "${SMPLX_CHECK:-1}" = 1 ]; then
      # the first bytes of the real download prove the login works (password via stdin, never on a command line)
      HEAD=$(printf '%s' "$SMPLX_PASS" | curl -sL --max-time 90 --data-urlencode "username=$SMPLX_USER" --data-urlencode "password@-" \
             "https://download.is.tue.mpg.de/download.php?domain=smplx&sfile=models_smplx_v1_1.zip" 2>/dev/null | head -c 2 || true)
      [ "$HEAD" = "PK" ] || stop "the SMPL-X login didn't return the model: check SMPLX_USER / SMPLX_PASS and that you accepted the licence on smpl-x.is.tue.mpg.de (SMPLX_CHECK=0 skips this check)"
    fi
  else stop "set SMPLX_DIR to your SMPL-X folder, or SMPLX_USER and SMPLX_PASS"; fi
  if [ -n "${HF_TOKEN:-}" ]; then
    C=$(printf 'Authorization: Bearer %s\n' "$HF_TOKEN" | curl -s -o /dev/null -w '%{http_code}' --max-time 30 -H @- \
        https://huggingface.co/facebook/sam3/resolve/main/config.json 2>/dev/null || true)
    case "$C" in 200|30[127]) ;; *) say "note: HF_TOKEN has no SAM 3 access yet (HTTP $C); the crop step will use SAM 2.1";; esac
  fi
  if command -v ffprobe >/dev/null; then
    [ "$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_type -of csv=p=0 "$VID" 2>/dev/null)" = video ] \
      || stop "$VID has no readable video stream"
    LEFT_S=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$VID" | python3 -c "import sys;print(round(float(sys.stdin.read())-float('${CLIP_START:-0}'),2))" 2>/dev/null) \
      || stop "can't read the duration of $VID (or CLIP_START isn't a number)"
    python3 -c "import sys;sys.exit(0 if $LEFT_S >= 1 else 1)" || stop "only ${LEFT_S}s of video after CLIP_START=${CLIP_START:-0}; the pipeline needs about 4 s"
    python3 -c "import sys;sys.exit(0 if $LEFT_S >= 3.9 else 1)" || say "note: ${LEFT_S}s of video; under ~4 s the 121 frames are stretched (slower motion)"
  fi
  CREDIT=$($VAST show user --raw | num credit)
  # rank by estimated total: GPU hours for this run on that card + ~45 GB of downloads (some hosts charge per GB)
  FRAC=$([ "${PILOT:-0}" = 1 ] && echo 0.35 || echo 1)
  OFFERS=$($VAST search offers "num_gpus=1 gpu_ram>=24 reliability>0.98 inet_down>=500 disk_space>=$DISK cuda_vers>=12.8 direct_port_count>=1 rentable=true verified=true" -o dph --raw \
    | GPUS="$GPUS" FRAC="$FRAC" python3 -c "
import json,os,sys
hours={'RTX 4090':3.5,'L40S':3.5,'RTX A6000':5,'A40':5,'RTX 3090':5}
ok=[g.replace('_',' ') for g in os.environ['GPUS'].split()]
o=[x for x in json.load(sys.stdin) if x['gpu_name'] in ok]
for x in o: x['est']=x['dph_total']*hours.get(x['gpu_name'],5)*float(os.environ['FRAC'])+(x.get('inet_down_cost') or 0)*45
o.sort(key=lambda x:x['est'])
for x in o[:3]: print(x['id'], x['dph_total'], x['gpu_name'].replace(' ','_'), round(x['est'],2))") || true
  [ -n "$OFFERS" ] || stop "no rentable offer matches right now (GPUS=$GPUS); try again later or widen GPUS"
  read -r _ _ _ EST <<<"$(echo "$OFFERS" | head -1)"
  python3 -c "import sys;sys.exit(0 if $EST*1.15 <= $MAX_USD else 1)" \
    || stop "the cheapest matching offer is estimated at \$$EST for this run; a \$$MAX_USD budget would stop it before it finishes and waste the money. Raise the budget"
  python3 -c "import sys;sys.exit(0 if $CREDIT >= $EST*1.2 else 1)" \
    || stop "your Vast credit (\$$CREDIT) doesn't cover this run (estimated \$$EST); add credit first"
  python3 -c "import sys;sys.exit(0 if $CREDIT >= $MAX_USD else 1)" \
    || say "note: credit \$$CREDIT is below the \$$MAX_USD budget; the run should fit (estimated \$$EST)"
  say "credit \$$CREDIT, budget \$$MAX_USD"
  # ---------------------------------------------------------------- rent (the next offer if one was taken meanwhile)
  while read -r OID DPH GPU EST; do
    say "renting offer $OID: $GPU at \$$DPH/h, est. \$$EST (budget = $(python3 -c "print(round($MAX_USD/$DPH,1))") h)"
    OUT=$($VAST create instance "$OID" --image "$IMAGE" --disk "$DISK" --ssh --direct --label "m4d-$NAME" --raw 2>&1 < /dev/null || true)
    ID=$(echo "$OUT" | python3 -c "import json,sys;print(json.load(sys.stdin).get('new_contract') or '')" 2>/dev/null || true)
    [ -n "$ID" ] && break
    say "offer $OID not rented: $(echo "$OUT" | tail -1 | cut -c1-160)"
  done <<<"$OFFERS"
  if [ -z "$ID" ]; then
    # a failed answer is not proof nothing was created: look for our label before giving up
    ID=$($VAST show instances --raw 2>/dev/null | python3 -c "import json,sys;print(next((str(x['id']) for x in json.load(sys.stdin) if x.get('label')=='m4d-$NAME'),''))" 2>/dev/null || true)
    [ -n "$ID" ] || { rm -f "$LOCK"; say "no offer could be rented; nothing is running, try again"; exit 1; }
    say "found instance $ID with our label after a failed create answer; using it"
  fi
  T_START=$(date +%s); echo "$DPH" > "$RUN/dph"; echo 0 > "$RUN/xfer"; echo "$T_START" > "$RUN/t_start"; echo "$ID" > "$RUN/instance_id"
fi

if [ -f "$RUN/dph" ]; then DPH=$(cat "$RUN/dph"); T_START=$(cat "$RUN/t_start"); XFER=$(cat "$RUN/xfer" 2>/dev/null || echo 0); fi
MAX_HOURS_SET=${MAX_HOURS:-}
hours_left() { python3 -c "print(round(max(0.0,($MAX_USD-$XFER)/$DPH),2))"; }
MAX_HOURS=${MAX_HOURS_SET:-$(hours_left)}

ST=""; IP=""; PORT=""
for i in $(seq 120); do
  S=$($VAST show instance "$ID" --raw 2>/dev/null | python3 -c "import json,sys;d=json.load(sys.stdin);print(d.get('actual_status'), d.get('public_ipaddr'), (d.get('ports') or {}).get('22/tcp',[{}])[0].get('HostPort'))" 2>/dev/null || true)
  read -r ST IP PORT <<<"$S"; [ "$ST" = running ] && [ -n "$PORT" ] && [ "$PORT" != None ] && break; sleep 10
done
[ "$ST" = running ] && [ -n "$PORT" ] && [ "$PORT" != None ] || { say "instance never came up ($S)"; exit 1; }
# the search price leaves out storage and transfer fees: from here the guard uses the instance's real hourly total (GPU +
# storage) plus 10 %, and a fixed transfer estimate from its per-GB prices (~45 GB down, ~3 GB up)
INFO=$($VAST show instance "$ID" --raw 2>/dev/null || echo '{}')
REAL=$(echo "$INFO" | python3 -c "import json,sys;print(round((json.load(sys.stdin).get('dph_total') or 0)*1.1,4))" 2>/dev/null || echo 0)
XFER=$(echo "$INFO" | python3 -c "import json,sys;d=json.load(sys.stdin);print(round((d.get('inet_down_cost') or 0)*45+(d.get('inet_up_cost') or 0)*3,3))" 2>/dev/null || echo 0)
echo "$XFER" > "$RUN/xfer"
if python3 -c "import sys;sys.exit(0 if $REAL > $DPH else 1)"; then
  say "real rate \$$REAL/h incl. storage + 10 % (search said \$$DPH/h)"; DPH=$REAL; echo "$DPH" > "$RUN/dph"
fi
python3 -c "import sys;sys.exit(0 if $XFER > 0 else 1)" && say "transfer fees ~\$$XFER counted in the budget"
MAX_HOURS=${MAX_HOURS_SET:-$(hours_left)}
SSH="ssh -i $KEY -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=15 -o ServerAliveInterval=30 -o BatchMode=yes root@$IP"
OK=""; for i in $(seq 30); do $SSH true 2>/dev/null && { OK=1; break; }; sleep 10; done
if [ -z "$OK" ]; then
  [ "${REATTACH:-0}" = 1 ] && { LEAVE=1; say "couldn't ssh into instance $ID; it keeps running under its own backstop, rerun this command to reattach (or vastai destroy instance $ID -y)"; exit 1; }
  say "couldn't ssh into the new box for 5 min (is this ssh key registered with Vast?)"; exit 1
fi
say "up: $IP:$PORT"

if ! $SSH test -f /workspace/STARTED 2>/dev/null; then
  RS="rsync -a -e \"ssh -i $KEY -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes\""
  eval $RS --exclude runs --exclude .git "\"$HERE/\"" root@$IP:/workspace/pipeline/
  if [ -n "$SMPLX_DIR" ]; then $SSH "mkdir -p /workspace/smplx"; eval $RS "\"$SMPLX_DIR/SMPLX_NEUTRAL.npz\"" root@$IP:/workspace/smplx/
  else printf "%s\n%s\n" "$SMPLX_USER" "$SMPLX_PASS" | $SSH "umask 077; cat > /workspace/.smplx_cred"; fi   # via stdin: never on a command line
  if [ -n "${HF_TOKEN:-}" ]; then printf "%s\n" "$HF_TOKEN" | $SSH "umask 077; cat > /workspace/.hf_token"; fi   # same for the HF token
  eval $RS "\"$VID\"" root@$IP:/workspace/input.mp4
  # the box's own backstop gets the time the budget has left, counted on the box's clock
  LEFT=$(python3 -c "print(max(60,int(min(float('$MAX_HOURS'),float('$(hours_left)'))*3600-($(date +%s)-$T_START))))")
  WD=$([ "${KEEP:-0}" = 1 ] && echo true || echo "setsid nohup bash pipeline/remote/watchdog.sh $LEFT >/dev/null 2>&1 </dev/null &")   # KEEP=1: you manage the box
  $SSH "cd /workspace && ($WD) && touch STARTED && tmux new -d -s job 'export RIFE=${RIFE:-} BOUNCE=${BOUNCE:-0} RIFE_FPS=${RIFE_FPS:-30} STRICT=${STRICT:-0} RUN_ID=$NAME CLIP_START=${CLIP_START:-}; bash pipeline/remote/setup.sh > setup.log 2>&1 && PILOT=${PILOT:-0} bash pipeline/remote/run.sh input.mp4 out > run.log 2>&1; touch /workspace/JOB_EXIT'"
  [ "${KEEP:-0}" = 1 ] && say "setup + run started (KEEP=1: no box backstop)" || say "setup + run started (box backstop armed for $((LEFT / 60)) min)"
fi

LAST=""; FAILS=0; QUIET=0
while true; do
  python3 -c "import sys;sys.exit(0 if $(spent) + $DPH*0.25 < $MAX_USD else 1)" || { say "budget guard hit at \$$(spent)"; break; }
  python3 -c "import sys;sys.exit(0 if ($(date +%s)-$T_START)/3600 < $MAX_HOURS else 1)" || { say "time cap ${MAX_HOURS} h hit"; break; }
  P=$($SSH "touch /workspace/HEARTBEAT; tail -1 /workspace/out/progress.log 2>/dev/null || tail -1 /workspace/setup.log; test -f /workspace/JOB_EXIT && echo JOB_EXIT
            [ -n \"\$(find /workspace/out /workspace/cache /workspace/setup.log /workspace/run.log -mmin -$STALL_MIN -print -quit 2>/dev/null)\" ] || echo QUIET \$(nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits | head -1)
            true" 2>/dev/null) || P="ssh failed"
  if [ "$P" = "ssh failed" ]; then
    FAILS=$((FAILS + 1))
    if [ "$FAILS" -ge 10 ]; then
      # 10 min without an answer: if Vast says the box is no longer running it is dead, stop paying for it. If Vast
      # can't be reached either, the problem is probably this computer's network: keep waiting (guards + box backstop).
      ST=$($VAST show instance "$ID" --raw 2>/dev/null | python3 -c "import json,sys;print(json.load(sys.stdin).get('actual_status'))" 2>/dev/null || echo unknown)
      [ "$ST" != running ] && [ "$ST" != unknown ] && { say "the box stopped answering and Vast reports it as '$ST'"; break; }
      [ "$ST" = unknown ] && say "can't reach the box or Vast for $FAILS min (this computer's network?); still guarding the budget"
      FAILS=0
    fi
  else
    FAILS=0
    NOW=$(echo "$P" | grep -v -e JOB_EXIT -e '^QUIET' | tail -1)
    [ "$NOW" != "$LAST" ] && say "$NOW (spent ~\$$(spent))" && LAST=$NOW
    echo "$P" | grep -q JOB_EXIT && break
    G=$(echo "$P" | sed -n 's/^QUIET *//p')
    if [ -n "$(echo "$P" | grep '^QUIET')" ] && python3 -c "import sys;sys.exit(0 if float('${G:-0}' or 0) < 5 else 1)" 2>/dev/null; then
      QUIET=$((QUIET + 1)); [ "$QUIET" -ge 3 ] && { say "stalled: nothing written for $STALL_MIN min and the GPU is idle"; break; }
    else QUIET=0; fi
  fi
  sleep 60
done

say "pulling results"
RSP="rsync -a --timeout=120 -e \"ssh -i $KEY -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes\""
eval $RSP root@$IP:/workspace/'{setup.log,run.log,watchdog.log}' "\"$RUN/\"" || true
# excludes first: rsync uses the first matching rule, so views/ and frameset/ must be dropped before *.mp4 / *.jpg match
for t in 1 2 3; do
  eval $RSP --exclude='/views/***' --exclude='/frameset/***' --exclude='/result/***' --include='*/' --include='*.log' --include='*.done' \
    --include='ALL_DONE' --include='*.txt' --include='*.jpg' --include='*.mp4' --include='web/***' --include='crop/***' \
    $([ "${PULL_PLY:-0}" = 1 ] && echo "'--include=seq/ply/***'") --exclude='*' root@$IP:/workspace/out/ "\"$RUN/out/\"" && break
  say "pull attempt $t failed"; sleep 20
done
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
if [ "${KEEP:-0}" = 1 ]; then say "KEEP=1: instance $ID left running; destroy it yourself: vastai destroy instance $ID -y"; fi
exit 0
