#!/bin/sh
# update.sh ISO SCRIPTS: move the live Rose instance (rose#1441) to a new
# build with Rose's own update (ADR 0031), with only a short time without
# it.
#
# ISO and SCRIPTS are as for setup.sh.  The live instance keeps running
# while the new disk is made in ROSE_LIVE/next:
#
#   1. QEMU is paused for as long as it takes to copy the running disk
#      (a reflink copy on btrfs: a moment), and goes on.  What the
#      instance writes after the copy is lost at the swap.
#   2. update-disk.sh updates the copy from ISO, boots it, and checks
#      that the restored serve answers.  If anything in that fails, its
#      logs go to ROSE_LIVE/update-failed and setup.sh installs ISO on a
#      new disk instead, so the live instance still moves to the new
#      build.  An update doesn't replace the processes that aren't
#      replaceable, serve among them; a full install does.
#
# Then this stops rose-live.service, keeps the running disk, scripts,
# memory, version and entry as *.prev, moves the new ones into place, and
# starts the service again.  Rose restores the checkpoint, which takes
# longer the longer the disk's log is (rose#2061).
#
# If serve doesn't answer http://127.0.0.1:PORT/status within
# ANSWER_WAIT seconds (1200), the new disk goes to disk.img.failed, the
# .prev files go back, and the service starts again on the old build.
#
# ROSE_LIVE/version names the ISO that the running disk was made from.
# The exit status is 0 if the new build is live, 1 if the old one still
# is, and 2 if this could not start, or could not put the old one back.
# The last line printed says which, and whether by an update or a full
# install.

set -u

[ $# -eq 2 ] || { echo "usage: update.sh ISO SCRIPTS" >&2; exit 2; }
ISO=$(realpath "$1")
SCRIPTS=$(realpath "$2")
LIVE=${ROSE_LIVE:-$HOME/rose-live}
PORT=${ROSE_LIVE_PORT:-8380}
ANSWER_WAIT=${ANSWER_WAIT:-1200}
SOURCE=$(cd "$(dirname "$0")" && pwd)
NEXT=$LIVE/next
FILES="disk.img scripts memory version entry"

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

monitor () {
    # monitor COMMAND: send COMMAND to the running instance's QEMU monitor
    python3 - "$LIVE/run/monitor" "$1" <<'EOF'
import socket, sys, time
c = socket.socket(socket.AF_UNIX)
c.connect(sys.argv[1])
c.sendall((sys.argv[2] + "\n").encode())
time.sleep(0.5)
EOF
}

copy_disk () {
    # copy_disk: copy the running disk to NEXT. QEMU's stop finishes and
    # flushes the disk writes in flight, so the copy is the disk as it
    # would be after a power cut, which Rose's log is made to come back
    # from.
    if systemctl --user -q is-active rose-live.service \
        && [ -S "$LIVE/run/monitor" ]; then
        monitor stop || return 1
        cp --reflink=auto "$LIVE/disk.img" "$NEXT/disk.img"
        copied=$?
        monitor cont || say "could not resume QEMU: see $LIVE/run"
        return $copied
    fi
    cp --reflink=auto "$LIVE/disk.img" "$NEXT/disk.img"
}

rm -rf "$NEXT"
mkdir -p "$NEXT" || exit 2
how=
if [ -f "$LIVE/disk.img" ] && [ -f "$LIVE/memory" ]; then
    say "copying the running disk to $NEXT"
    if copy_disk && cp "$LIVE/memory" "$NEXT/memory"; then
        say "updating the copy to $new"
        if "$SOURCE/update-disk.sh" "$NEXT" "$ISO" "$SCRIPTS"; then
            how="an update"
        fi
    fi
    if [ -z "$how" ]; then
        rm -rf "$LIVE/update-failed"
        mkdir -p "$LIVE/update-failed"
        for logs in "$NEXT"/setup "$NEXT"/work/*; do
            [ -d "$logs" ] && mv "$logs" "$LIVE/update-failed/"
        done
        how="a full install: the update failed (logs in $LIVE/update-failed)"
    fi
else
    how="a full install: no running disk to update"
fi

if [ "$how" != "an update" ]; then
    say "$how; installing $new in $NEXT"
    rm -rf "$NEXT"
    if ! ROSE_LIVE=$NEXT "$SOURCE/setup.sh" "$ISO" "$SCRIPTS"; then
        say "not updated: the update and the install failed" \
            "(logs in $NEXT/work); still on $old"
        exit 1
    fi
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
if answers "$ANSWER_WAIT"; then
    say "updated to $new by $how (was $old)"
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
if answers "$ANSWER_WAIT"; then
    say "not updated: serve did not answer on $new, made by $how (disk in" \
        "$LIVE/disk.img.failed); still on $old"
    exit 1
fi
say "not updated, and serve did not answer on $old either"
exit 2
