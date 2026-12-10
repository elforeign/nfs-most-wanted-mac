#!/bin/sh
# owner_hold.sh [label] - block while the player's own game runs, then stay quiet a grace period before returning, so
# unattended suites and GPU checks never share the GPU with a play session. Called before every offline test
                                                                     
# Why per test and with a grace: a hold only before a 20-minute suite let it start 5 s after one play session ended;
# the player relaunched 2.5 min later and every GPU pass in the game ran 3-5x slower for the rest of the suite.
# player_running.sh detects app executables and player markers and excludes games recorded in launcher slots.
# Env: OWNER_HOLD=0 skips; OWNER_HOLD_GAME (fallback for PLAYER_RUNNING_GAME);
# OWNER_HOLD_POLL (s, default 30); OWNER_HOLD_GRACE (s after the game exits, default 300).
# owner_hold_test.py covers a Combined app, a launcher slot and a relaunch during the grace period.
[ "${OWNER_HOLD:-1}" = 1 ] || exit 0
detector=$(dirname "$0")/player_running.sh
poll=${OWNER_HOLD_POLL:-30}; grace=${OWNER_HOLD_GRACE:-300}

running() {
    PLAYER_RUNNING_GAME="${PLAYER_RUNNING_GAME:-${OWNER_HOLD_GAME:-}}" sh "$detector" >/dev/null
}

waited=0
while running; do
    [ $waited = 1 ] || echo "owner_hold: player's game running, ${1:-check} waits ($(date +%H:%M:%S))" >&2
    waited=1
    while running; do sleep "$poll"; done
    # Quiet period after the game exits; a relaunch inside it keeps holding.
    q=0; while [ $q -lt "$grace" ] && ! running; do sleep "$poll"; q=$((q + poll)); done
done
[ $waited = 0 ] || echo "owner_hold: ${1:-check} resumes ($(date +%H:%M:%S))" >&2
exit 0
