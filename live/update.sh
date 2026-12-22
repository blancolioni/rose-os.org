#!/bin/sh
# update.sh ISO SCRIPTS: move the live Rose instance (rose#1441) to a new
# build, with only a few seconds without it.
#
# ISO and SCRIPTS are as for setup.sh.  The live instance keeps running
# while setup.sh makes the new disk in ROSE_LIVE/next.  Then this stops
# rose-live.service, keeps the running disk, scripts and memory as
# *.prev, moves the new ones into place, and starts the service again.
#
# If serve doesn't answer http://127.0.0.1:PORT/status within five
# minutes, the new disk goes to disk.img.failed, the .prev files go back,
# and the service starts again on the old build.
#
# ROSE_LIVE/version names the ISO that the running disk was made from.
# The exit status is 0 if the new build is live, 1 if the old one still
# is, and 2 if this could not start, or could not put the old one back.
# The last line printed says which.

set -u

[ $# -eq 2 ] || { echo "usage: update.sh ISO SCRIPTS" >&2; exit 2; }
ISO=$(realpath "$1")
SCRIPTS=$(realpath "$2")
LIVE=${ROSE_LIVE:-$HOME/rose-live}
PORT=${ROSE_LIVE_PORT:-8380}
SOURCE=$(cd "$(dirname "$0")" && pwd)
NEXT=$LIVE/next
FILES="disk.img scripts memory version"

[ -f "$ISO" ] || { echo "update.sh: no image $ISO" >&2; exit 2; }
mkdir -p "$LIVE" || exit 2

# One update at a time: the nightly's and one started by hand.
exec 9> "$LIVE/.update.lock"
flock -n 9 || { echo "update.sh: another update is running" >&2; exit 2; }

old=$(cat "$LIVE/version" 2> /dev/null || echo "an unknown build")
new=$(basename "$ISO")

say () {
    echo "update.sh: $*"
}

answers () {
    # answers SECONDS: whether serve answers /status within SECONDS
    deadline=$(($(date +%s) + $1))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if curl -sf -o /dev/null --max-time 5 \
            "http://127.0.0.1:$PORT/status"; then
            return 0
        fi
        sleep 5
    done
    return 1
}

say "making the disk for $new in $NEXT"
rm -rf "$NEXT"
if ! ROSE_LIVE=$NEXT "$SOURCE/setup.sh" "$ISO" "$SCRIPTS"; then
    say "not updated: setup failed (logs in $NEXT/work); still on $old"
    exit 1
fi
echo "$new" > "$NEXT/version"

say "stopping rose-live"
systemctl --user stop rose-live.service

for file in $FILES; do
    rm -rf "$LIVE/$file.prev"
    if [ -e "$LIVE/$file" ]; then
        mv "$LIVE/$file" "$LIVE/$file.prev"
    fi
    mv "$NEXT/$file" "$LIVE/$file"
done
rm -rf "$LIVE/setup"
mv "$NEXT/setup" "$LIVE/setup"
rm -rf "$NEXT"

say "starting rose-live on $new"
systemctl --user start rose-live.service
if answers 300; then
    say "updated to $new (was $old)"
    exit 0
fi

say "serve did not answer on $new; going back to $old"
systemctl --user stop rose-live.service
rm -f "$LIVE/disk.img.failed"
mv "$LIVE/disk.img" "$LIVE/disk.img.failed"
for file in $FILES; do
    rm -rf "$LIVE/$file"
    if [ -e "$LIVE/$file.prev" ]; then
        mv "$LIVE/$file.prev" "$LIVE/$file"
    fi
done
systemctl --user start rose-live.service
if answers 300; then
    say "not updated: serve did not answer on $new (disk in" \
        "$LIVE/disk.img.failed); still on $old"
    exit 1
fi
say "not updated, and serve did not answer on $old either"
exit 2
