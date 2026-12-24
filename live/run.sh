#!/bin/sh
# run.sh: run the live Rose instance (rose#1441), for rose-live.service.
#
# Boots ROSE_LIVE/disk.img (~/rose-live by default), which setup.sh or
# update-disk.sh made, choosing the menu entry that ROSE_LIVE/entry names:
# "last", the serial-console entry of a disk that setup.sh installed, or
# "from-bottom 1", the new set's serial-console entry above "Previous"
# once update-disk.sh has updated it.  Then it waits for QEMU to end.
# Rose restores its last checkpoint, with serve running in it.
#
# The guest's only connection to anything is QEMU's forward of
# 127.0.0.1:PORT (8380 by default) on the host to its port 80, which
# nginx proxies /live/ to.  restrict=on keeps it from reaching the host
# or anything beyond.
#
# The kernel's serial log, the console, QEMU's monitor and its pid file
# are in ROSE_LIVE/run, which each start begins afresh.

set -u

LIVE=${ROSE_LIVE:-$HOME/rose-live}
PORT=${ROSE_LIVE_PORT:-8380}

[ -f "$LIVE/disk.img" ] || { echo "run.sh: no $LIVE/disk.img" >&2; exit 2; }
[ -f "$LIVE/memory" ] || { echo "run.sh: no $LIVE/memory" >&2; exit 2; }

HERE=$LIVE/scripts
# The machine's memory, which setup.sh installed with: the checkpoint is
# of a machine of that size.
QEMU_MEMORY=$(cat "$LIVE/memory")
ROSE_TEST_DIR=$LIVE/work
. "$HERE/qemu-test-lib.sh"
rm -rf "$WORK"

WORK=$LIVE/run
rm -rf "$WORK"
mkdir -p "$WORK" || exit 2
DISK=$LIVE/disk.img
MONITOR=$WORK/monitor
CONSOLE=$WORK/console

"$QEMU_SYSTEM" -m "$QEMU_MEMORY" -display none \
    -serial file:"$WORK/serial" -serial file:"$CONSOLE" \
    -netdev "user,id=net0,restrict=on,hostfwd=tcp:127.0.0.1:$PORT-:80" \
    -device virtio-net-pci,netdev=net0 \
    -monitor unix:"$MONITOR",server,nowait -pidfile "$WORK/pid" \
    -drive file="$DISK",index=0,if=ide,format=raw \
    > "$WORK/qemu.log" 2>&1 &
qemu=$!
sleep 2

entry=$(cat "$LIVE/entry" 2> /dev/null || echo last)
case $entry in
    "from-bottom "[0-9]*) choose_entry_from_bottom "${entry#from-bottom }" ;;
    *) choose_last_entry ;;
esac
echo "run.sh: Rose is booting (QEMU pid $qemu)"
wait "$qemu"
status=$?
echo "run.sh: QEMU ended with status $status"
exit "$status"
