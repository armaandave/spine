#!/usr/bin/env bash
# Ship from a Mac that isn't HomeMac (Armaan's laptop) through HomeMac's ship line, so there's
# only ever one line. scripts/ship-merge.sh runs this by itself there; use that, not this.
#
# It sends the branch straight to HomeMac's main checkout as laptop/<branch>-<commit>, starts
# HomeMac's own scripts/ship-merge.sh on it, and prints its output and result here.
#
# The ship runs on HomeMac by itself, never inside this connection: a laptop that falls asleep
# mid-ship would otherwise leave a half-done merge in HomeMac's main checkout and stop every
# other chat's ship. If contact is lost this keeps trying, and running the same command again
# picks up the same ship. Stopping this command takes a ship that's still waiting out of the
# line; one that's already being merged and checked finishes.
#
# Usage: scripts/ship-via-homemac.sh <branch> <merge commit message>
# SPINE_HOMEMAC overrides HomeMac's ssh name (default homemac).
set -euo pipefail

# ---- On HomeMac: this same file, sent over ssh and run in the main checkout.
if [ "${1:-}" = --on-homemac ]; then
  export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
  action=$2 id=$3
  job=.git/spine-ship-laptop/$id
  case "$action" in
    poll)  # poll <id> <lines already printed>: "<none|running|lost|done> <exit code> <lines>", then new lines
      [ -d "$job" ] || { echo "none 0 0"; exit 0; }
      # Alive first, then the exit code: a ship that ends in between has written its code.
      # The start time too: after a restart another process can have its number.
      state=lost code=1
      started=$(ps -o lstart= -p "$(cat "$job/pid" 2>/dev/null || echo 0)" 2>/dev/null || true)
      [ -n "$started" ] && [ "$started" = "$(cat "$job/started" 2>/dev/null)" ] && state=running
      [ -f "$job/exit" ] && state=done code=$(cat "$job/exit")
      lines=0
      [ -f "$job/log" ] && lines=$(($(wc -l < "$job/log")))
      echo "$state $code $lines"
      [ "$lines" -le "$4" ] || sed -n "$(($4 + 1)),${lines}p" "$job/log"
      ;;
    start)  # start <id> <message, base64>
      [ -d "$HOME/projects/spine-deploy" ] || { echo "that Mac has no ~/projects/spine-deploy, so it isn't HomeMac" >&2; exit 1; }
      message=$(printf '%s' "$4" | base64 --decode)
      mkdir -p .git/spine-ship-laptop
      mkdir "$job"
      (
        trap '' HUP
        code=0
        # agent-cleanup keeps its command's output to itself, so the command writes the log.
        agent-cleanup run --owner laptop-ship --label spine-ship-merge --timeout 14400 -- \
          bash -c 'exec scripts/ship-merge.sh "$1" "$2" > "$3" 2>&1' ship "laptop/$id" "$message" "$job/log" || code=$?
        if ! grep -qE '^(SHIPPED|STOPPED):' "$job/log"; then
          grep -v '^{' "$job/wrapper.log" >> "$job/log" || true  # without agent-cleanup's JSON
          echo "STOPPED: the ship ended on HomeMac with exit $code and no result (124 is its 4 hour deadline). Check whether origin/myapp-main has the branch, and that HomeMac's main checkout is clean, before shipping again." >> "$job/log"
        fi
        git update-ref -d "refs/heads/laptop/$id" || true
        echo "$code" > "$job/exit.new" && mv "$job/exit.new" "$job/exit"
      ) < /dev/null > "$job/wrapper.log" 2>&1 &
      ps -o lstart= -p $! > "$job/started" || true
      echo $! > "$job/pid"
      ;;
    stop)  # stop <id>: out of the line if it's only waiting; prints stopped, shipping or unknown
      if [ ! -d "$job" ]; then  # sent at most, never started
        git update-ref -d "refs/heads/laptop/$id" 2>/dev/null || true
        echo stopped
        exit 0
      fi
      # It may not have its ticket yet, and once it's out, the job has to end before the same
      # ship can be sent again, so look for a few seconds.
      out=0
      for _ in $(seq 40); do
        if [ -f "$job/exit" ]; then
          [ $out -eq 1 ] || { echo shipping; exit 0; }
          rm -rf "$job"
          break
        fi
        for t in .git/spine-ship-queue/*/; do
          t=${t%/}
          [ "$(cat "$t/branch" 2>/dev/null)" = "laptop/$id" ] || continue
          ln -s stopped "$t/claim" 2>/dev/null || true
          case "$(readlink "$t/claim")" in
            stopped) out=1 ;;
            shipping) echo shipping; exit 0 ;;
            *) continue ;;
          esac
          # Nobody ships it now. End its wait, unless it just got the line: then it ends itself.
          pid=$(cat "$t/pid" 2>/dev/null || true)
          [ -z "$pid" ] || pgrep -P "$pid" > /dev/null || kill -KILL "$pid" 2>/dev/null || true
        done
        sleep 0.2
      done
      [ $out -eq 1 ] && echo stopped || echo unknown
      ;;
    forget)  # forget <id>: its result has been printed on the laptop
      rm -rf "$job"
      ;;
  esac
  exit 0
fi

# ---- On the laptop.
[ $# -eq 2 ] || { sed -n '2,16p' "$0"; exit 2; }
branch=$1
homemac=${SPINE_HOMEMAC:-homemac}
poll_seconds=${SPINE_SHIP_POLL_SECONDS:-10}
ssh_opts=(-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o ServerAliveCountMax=2 -o LogLevel=ERROR)
self=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")

die() { echo "STOPPED: $*" >&2; exit 1; }
on_homemac() { ssh "${ssh_opts[@]}" "$homemac" "cd projects/spine && bash -s -- --on-homemac $*" < "$self"; }

sha=$(git rev-parse --verify --quiet "refs/heads/$branch^{commit}") || die "no branch $branch"
# The commit is in the name, so the same ship is found again and a fixed branch is a new one.
id=$(printf '%s' "$branch" | tr -c 'A-Za-z0-9._-' '-')-$(git rev-parse --short=10 "$sha")

# From before anything is sent, so a stop is never missed.
stopped() {
  trap '' INT TERM HUP
  case "$(on_homemac stop "$id" 2>/dev/null)" in
    stopped) echo "STOPPED: $branch is out of HomeMac's line and won't ship" ;;
    shipping) echo "Note:     $branch is already being shipped on HomeMac and will finish there. Run the same command again for its result." ;;
    *) echo "Note:     couldn't confirm the stop with HomeMac, so $branch may still ship. Run the same command again to follow it." ;;
  esac
  exit 130
}
trap stopped INT TERM HUP

out=$(on_homemac poll "$id" 0) || die "HomeMac isn't reachable over ssh ($homemac); nothing was sent. Ships go through its line, so try again when it is."
if [ "${out%% *}" = none ]; then
  GIT_SSH_COMMAND="ssh ${ssh_opts[*]}" git push -q "$homemac:projects/spine" "$sha:refs/heads/laptop/$id" ||
    die "couldn't send $branch to HomeMac; nothing was shipped"
  on_homemac start "$id" "$(printf '%s' "$2" | base64 | tr -d '\n')" ||
    die "couldn't confirm the ship started on HomeMac. Run the same command again: it picks the ship up if it did."
  echo "Sent:     $branch to HomeMac's ship line, as laptop/$id"
else
  echo "Found:    $branch is already in HomeMac's ship line, as laptop/$id"
fi

seen=0 contact=1
while :; do
  rc=0
  out=$(on_homemac poll "$id" "$seen" 2>/dev/null) || rc=$?
  if [ $rc -eq 0 ]; then
    [ $contact -eq 1 ] || echo "Note:     HomeMac answers again"
    contact=1
    read -r state code lines <<< "${out%%$'\n'*}"
    [ "$lines" -le "$seen" ] || printf '%s\n' "${out#*$'\n'}"
    seen=$lines
    case "$state" in
      done) on_homemac forget "$id" 2>/dev/null || true; exit "$code" ;;
      lost)
        on_homemac forget "$id" 2>/dev/null || true
        die "the ship ended on HomeMac without a result (did it restart?). Check whether origin/myapp-main has $branch, and that HomeMac's main checkout is clean, before shipping again."
        ;;
      none) die "another run of this command already printed this ship's result. Check origin/myapp-main for $branch." ;;
    esac
  elif [ $contact -eq 1 ]; then
    echo "Note:     lost contact with HomeMac. The ship carries on there; trying again until it answers."
    contact=0
  fi
  sleep "$poll_seconds" & wait $! || true
done
