#!/bin/sh
# update-disk.sh DIR ISO SCRIPTS: update a copy of the live Rose
# instance's disk (rose#1441) to a new build, with Rose's own update
# (ADR 0031), rather than installing again as setup.sh does.
#
# DIR has disk.img and memory, which update.sh copies from the running
# instance; ISO and SCRIPTS are as for setup.sh.  This:
#
#   1. boots ISO with DIR/disk.img as hd0, and chooses "Update Rose on
#      hd0" in text mode.  The update restores the disk's checkpoint with
#      the new boot set, writes the set to the disk, installs the
#      commands again and replaces the replaceable servers, then
#      restarts.  Its console has to say that the update is complete.
#   2. boots the new set from the disk.  "Previous" is the menu's last
#      entry from now on, so the new set's serial-console entry is the
#      one above it, which DIR/entry records for run.sh.  Rose restores
#      the checkpoint, with serve running in it: the restored serve keeps
#      the code it was started with, as every process that isn't
#      replaceable does, until a full install.  serve has to answer
#      /status on 127.0.0.1:CHECK_PORT (8381 by default, not the live
#      instance's 8380), and then a checkpoint has to end.
#
# The copy of SCRIPTS goes to DIR/scripts and the logs to DIR/setup, as
# with setup.sh.  The exit status is 0 if the disk is updated, and 1 if
# not; DIR/disk.img is then of no use.

set -u

[ $# -eq 3 ] || { echo "usage: update-disk.sh DIR ISO SCRIPTS" >&2; exit 2; }
DIR=$(realpath "$1")
ISO=$(realpath "$2")
SCRIPTS=$(realpath "$3")
CHECK_PORT=${ROSE_LIVE_CHECK_PORT:-8381}

[ -f "$DIR/disk.img" ] || { echo "update-disk.sh: no $DIR/disk.img" >&2; exit 2; }
[ -f "$DIR/memory" ] || { echo "update-disk.sh: no $DIR/memory" >&2; exit 2; }
[ -f "$ISO" ] || { echo "update-disk.sh: no image $ISO" >&2; exit 2; }
[ -f "$SCRIPTS/qemu-test-lib.sh" ] \
    || { echo "update-disk.sh: no qemu-test-lib.sh in $SCRIPTS" >&2; exit 2; }

rm -rf "$DIR/scripts.new"
cp -r "$SCRIPTS" "$DIR/scripts.new" || exit 2

HERE=$DIR/scripts.new
# The checkpoint is of a machine of this size.
QEMU_MEMORY=$(cat "$DIR/memory")
ROSE_TEST_DIR=$DIR/work
. "$HERE/qemu-test-lib.sh"
echo "Working in $WORK"
DISK=$DIR/disk.img

# The live instance's machine, with no network for the update, and the
# check port forwarded to serve for the boot after it.
start_qemu () {
    rm -f "$MONITOR"
    "$QEMU_SYSTEM" -m "$QEMU_MEMORY" -display none \
        -serial file:"$WORK/serial" -serial file:"$CONSOLE" \
        -netdev "user,id=net0,restrict=on,hostfwd=tcp:127.0.0.1:$CHECK_PORT-:80" \
        -device virtio-net-pci,netdev=net0 \
        -monitor unix:"$MONITOR",server,nowait -pidfile "$WORK/pid" \
        -drive file="$DISK",index=0,if=ide,format=raw "$@" \
        > "$WORK/qemu.log" 2>&1 &
    sleep 2
}

echo "Updating the disk from $(basename "$ISO")"
start_qemu -boot d -drive file="$ISO",if=ide,index=1,media=cdrom
# On the install media with Rose on hd0, entry 0 boots hd0, and entries 1
# and 2 update it, with the framebuffer and in text mode.
choose_entry 2
wait_for_serial "kernel: restarting" 1800 || fail "the update did not finish"
stop_qemu
cp "$CONSOLE" "$WORK/update-console"
cp "$WORK/serial" "$WORK/update-serial"
grep -a -e "restore:" -e "update complete" "$CONSOLE"
grep -a -q "update complete" "$CONSOLE" || fail "the update did not complete"

echo "Booting the new set"
start_qemu
choose_entry_from_bottom 1
deadline=$(($(date +%s) + 1800))
until curl -sf -o /dev/null --max-time 5 "http://127.0.0.1:$CHECK_PORT/status"; do
    check_panic
    [ "$(date +%s)" -lt "$deadline" ] || fail "serve did not answer after the update"
    sleep 5
done
echo "serve answers on the new set"
wait_for_checkpoint 300 || fail "no checkpoint after the update"
stop_qemu

rm -rf "$DIR/scripts"
mv "$DIR/scripts.new" "$DIR/scripts"
echo "from-bottom 1" > "$DIR/entry"
rm -rf "$DIR/setup"
mv "$WORK" "$DIR/setup"
rmdir "$DIR/work" 2> /dev/null
echo "The disk is updated: $DIR/disk.img (logs in $DIR/setup)"
