#!/bin/bash
# vast/start.sh <video> <run_name> <budget_usd>: starts vast/launch.sh detached from this terminal, so closing the
# terminal (or the agent that ran this) doesn't stop it. On macOS it also keeps the computer from idle-sleeping while the
# run lasts (caffeinate). Environment variables set for this command (SMPLX_DIR, PILOT, HF_TOKEN, ...) pass through.
# Follow it with: tail -f runs/<run_name>/launch.log   Reattach after a crash: run the same command again.
set -euo pipefail
[ $# -eq 3 ] || { echo "usage: vast/start.sh <video> <run_name> <budget_usd>"; exit 1; }
HERE=$(cd "$(dirname "$0")/.." && pwd); RUN=$HERE/runs/$2; mkdir -p "$RUN"
CMD=("$HERE/vast/launch.sh" "$@")
command -v caffeinate >/dev/null && CMD=(caffeinate -i "${CMD[@]}")
# a new session (setsid, done portably through python) so the launcher has no controlling terminal to lose
N0=$({ wc -l < "$RUN/launch.log"; } 2>/dev/null || echo 0)
python3 -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "${CMD[@]}" >> "$RUN/launcher.out" 2>&1 < /dev/null &
PID=$!
# wait for the checks before renting: the launcher either rents / reattaches, or stops with a reason (up to 90 s)
for i in $(seq 90); do
  NEW=$(tail -n +"$((N0 + 1))" "$RUN/launch.log" 2>/dev/null || true)
  if echo "$NEW" | grep -q -e "renting offer" -e "reattaching"; then echo "$NEW" | tail -2; echo "running in the background (pid $PID). Follow: tail -f runs/$2/launch.log"; exit 0; fi
  if ! kill -0 "$PID" 2>/dev/null; then echo "the launcher stopped:"; { echo "$NEW"; tail -3 "$RUN/launcher.out"; } | grep . | awk '!s[$0]++' | tail -4; exit 1; fi
  sleep 1
done
echo "still checking after 90 s (pid $PID). Follow: tail -f runs/$2/launch.log"
