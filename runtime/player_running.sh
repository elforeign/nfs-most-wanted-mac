#!/bin/sh
# player_running.sh - exit 0 iff the player's own game runs (stdout: "<pid> <path>" per game), else exit 1.
# The player's game is NFSMW inside NFSMW.app, or NFSCarbon or NFSCombined inside any .app bundle.
# Launchers record their game's pid in $NFS_RUNS/slots/<launcher pid> ("<kind> <pid>"),
# so the parent does not matter (the player may open the app, or start it from a terminal). Matching command lines
                                                                                                                  
# matrix waited 17 min on one.
# A launcher the player runs outside the app bundle marks its session with a file $NFS_RUNS/player/<pid> (the name is
# the game's pid): while that pid is alive the player is playing ("<pid> marker"). A dead pid or a name that is not all
# digits is ignored; a missing folder is fine.
# Env: NFS_RUNS (default <checkout parent>/.runs), PLAYER_RUNNING_GAME (path suffix, default
# /NFSMW.app/Contents/MacOS/NFSMW), PLAYER_RUNNING_CARBON (default .app/Contents/MacOS/NFSCarbon),
# PLAYER_RUNNING_COMBINED (default .app/Contents/MacOS/NFSCombined).
# player_running_test.py covers launch origin, all three app names, quoted paths, slots and markers.
game=${PLAYER_RUNNING_GAME:-/NFSMW.app/Contents/MacOS/NFSMW}
carbon=${PLAYER_RUNNING_CARBON:-.app/Contents/MacOS/NFSCarbon}
combined=${PLAYER_RUNNING_COMBINED:-.app/Contents/MacOS/NFSCombined}
runs=${NFS_RUNS:-$(cd "$(dirname "$0")/../.." && pwd)/.runs}
ours=" "
for f in "$runs"/slots/*; do
    [ -f "$f" ] || continue
    read -r _ g _ < "$f" 2>/dev/null && ours="$ours$g "
done
players() {
    for p in $(pgrep -x 'NFSMW|NFSCarbon|NFSCombined' 2>/dev/null); do
        case "$ours" in *" $p "*) continue;; esac
        path=$(ps -p "$p" -o comm= 2>/dev/null) || continue
        case "$path" in *"$game"|*"$carbon"|*"$combined") echo "$p $path";; esac
    done
}
markers() {
    for f in "$runs"/player/*; do
        [ -f "$f" ] || continue
        p=${f##*/}
        case "$p" in ''|*[!0-9]*) continue;; esac
        kill -0 "$p" 2>/dev/null && echo "$p marker"
    done
}
found=$(players; markers)
[ -n "$found" ] || exit 1
echo "$found"
