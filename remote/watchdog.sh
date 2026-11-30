#!/bin/bash
# remote/watchdog.sh <seconds_left>: the backstop that runs on the Vast box itself, next to the job, so a run can't keep
# billing when the launcher on your machine is gone (laptop asleep or closed, crash, lost network, killed terminal).
# It destroys this instance, using the per-instance key Vast puts in every container (CONTAINER_API_KEY), when:
#   - the budget's time is up (seconds_left, counted on this box from when the launcher started it), or
#   - the job has ended (JOB_EXIT) and no launcher has checked in (HEARTBEAT, touched on every launcher poll) for
#     GRACE_MIN minutes (default 45): nobody is coming to pull the results, so stop paying for the box.
# While a launcher is checking in, it is the one that pulls the results and destroys the box; this only acts if it doesn't.
# If destroy is refused it stops the instance instead (no GPU charge; Vast still bills the disk until it is destroyed).
# DRY=1 logs instead of calling the API (tests). STEP sets the check interval in seconds (default 60).
WORK=${WORK:-/workspace}; LEFT=${1:?usage: watchdog.sh <seconds_left>}; GRACE=$(( ${GRACE_MIN:-45} * 60 )); STEP=${STEP:-60}
API=${VAST_URL:-https://console.vast.ai}/api/v0
END=$(( $(date +%s) + LEFT ))
log() { echo "$(date '+%F %T') watchdog: $*" >> "$WORK/watchdog.log"; }
# Vast sets these on the container; ssh sessions don't always inherit them, so fall back to PID 1's environment
envof() { local v=${!1:-}; [ -n "$v" ] || v=$({ tr '\0' '\n' < /proc/1/environ; } 2>/dev/null | sed -n "s/^$1=//p" | head -1); echo "$v"; }
ID=$(envof CONTAINER_ID); KEYV=$(envof CONTAINER_API_KEY)
call() {  # call METHOD JSON: one API call on this instance, returns the HTTP status
  local hdr; hdr=$(mktemp); chmod 600 "$hdr"; printf 'Authorization: Bearer %s\n' "$KEYV" > "$hdr"
  curl -s -o /dev/null -w '%{http_code}' --max-time 30 -X "$1" -H @"$hdr" -H 'Content-Type: application/json' -d "$2" "$API/instances/$ID/"
  rm -f "$hdr"
}
destroy() {
  log "destroying this instance ($ID): $1"
  [ "${DRY:-0}" = 1 ] && { log "DRY=1: not calling the API"; exit 0; }
  for i in 1 2 3 4 5; do log "destroy request -> HTTP $(call DELETE '{}')"; sleep 30; done
  # still alive after five tries: at least stop the GPU charge
  for i in 1 2 3; do log "destroy did not take; stop request -> HTTP $(call PUT '{"state": "stopped"}')"; sleep 30; done
  log "still running: destroy instance $ID by hand"; exit 1
}
if [ -z "$ID" ] || [ -z "$KEYV" ]; then
  log "no CONTAINER_ID / CONTAINER_API_KEY in this container: backstop off, only the launcher guards the budget"; exit 0
fi
touch "$WORK/HEARTBEAT"
log "armed: destroys instance $ID in $((LEFT / 60)) min at the latest, or $((GRACE / 60)) min after the job ends with no launcher checking in"
while sleep "$STEP"; do
  now=$(date +%s)
  [ "$now" -ge "$END" ] && destroy "the budget's time is up"
  if [ -f "$WORK/JOB_EXIT" ]; then
    hb=$(stat -c %Y "$WORK/HEARTBEAT" 2>/dev/null || echo 0); ex=$(stat -c %Y "$WORK/JOB_EXIT")
    [ $((now - hb)) -ge "$GRACE" ] && [ $((now - ex)) -ge "$GRACE" ] \
      && destroy "the job ended $(( (now - ex) / 60 )) min ago and no launcher has checked in since"
  fi
done
