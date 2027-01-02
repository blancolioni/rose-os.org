#!/bin/sh
# setup.sh ISO SCRIPTS: make the disk of the live Rose instance (rose#1441).
#
# ISO is a Rose install image and SCRIPTS the scripts directory of the
# Rose tree it was built from, whose qemu-test-lib.sh this uses to drive
# QEMU.  The disk, and a copy of SCRIPTS for run.sh, go in ROSE_LIVE
# (~/rose-live by default):
#
#   1. Install Rose on a new disk, as Rose's boot tests do, answering the
#      install's questions with the first user fraser.  It is the
#      text-only install (rose#1941): serve needs no display server.
#   2. Boot the disk, log in, copy the files of live/site into a
#      directory site in the home, from site-fixture.sh at
#      http://10.0.2.100/, and start serve on it as a background job.
#   3. Wait for a checkpoint, which has serve running, and stop.
#
# run.sh boots the disk from then on; Rose restores that checkpoint, and
# carries on from its later ones.  Stop rose-live.service first when
# ROSE_LIVE is the directory it runs from, ~/rose-live: the disk is
# replaced only once all three steps have worked.  update.sh updates a
# copy of the disk with update-disk.sh, and uses this, in another
# directory while the service runs, only when that fails.

set -u

[ $# -eq 2 ] || { echo "usage: setup.sh ISO SCRIPTS" >&2; exit 2; }
ISO=$(realpath "$1")
SCRIPTS=$(realpath "$2")
LIVE=${ROSE_LIVE:-$HOME/rose-live}
SOURCE=$(cd "$(dirname "$0")" && pwd)

[ -f "$ISO" ] || { echo "setup.sh: no image $ISO" >&2; exit 2; }
[ -f "$SCRIPTS/qemu-test-lib.sh" ] \
    || { echo "setup.sh: no qemu-test-lib.sh in $SCRIPTS" >&2; exit 2; }
mkdir -p "$LIVE" || exit 2
if [ "$(realpath "$LIVE")" = "$(realpath "$HOME/rose-live")" ] \
    && systemctl --user -q is-active rose-live.service; then
    echo "setup.sh: rose-live.service is running; stop it first" >&2
    exit 2
fi

rm -rf "$LIVE/scripts.new"
cp -r "$SCRIPTS" "$LIVE/scripts.new" || exit 2
# qemu-test-lib.sh makes the install's media stick from the contract tree
# in the build beside the scripts (rose#2035), so the copy needs it too
# (rose#2498).
contract=build/library-generated/rose/core/tests/contract.zip
mkdir -p "$LIVE/${contract%/*}" \
    && cp "$SCRIPTS/../$contract" "$LIVE/$contract" || exit 2

HERE=$LIVE/scripts.new
# The scripts take ARCH, x86_64 unless set, and from it MIN_MEMORY and so
# which of the install's checks run: give them the ISO's, i686 unless its
# name says x86_64 (rose-x86_64-*), as the nightly names them (rose#2498).
case $(basename "$ISO") in
    rose-x86_64-*) ARCH=x86_64 ;;
    *) ARCH=i686 ;;
esac
# 256 MB, rather than the boot tests' MIN_MEMORY, for a system that runs
# for months. Above twice MIN_MEMORY (192 MB on i686) the install's check
# that init's page test met a pinned page is skipped (rose#1690). run.sh
# boots with the same, which the checkpoint needs: setup writes it to
# ROSE_LIVE/memory.
QEMU_MEMORY=${QEMU_MEMORY:-256}
# The text-only test install entry, which leaves out the display server
# and the programs that draw on it (rose#1941); install_rose reads it.
ROSE_TEST_TEXT_ONLY=1
ROSE_TEST_DIR=$LIVE/work
. "$HERE/qemu-test-lib.sh"
echo "Working in $WORK"

install_rose "$ISO"
cp "$CONSOLE" "$WORK/install-console"

# The rest boots with the site fixture at 10.0.2.100 port 80, and no
# other route out.
start_qemu () {
    rm -f "$MONITOR"
    "$QEMU_SYSTEM" -m "$QEMU_MEMORY" -display none \
        -serial file:"$WORK/serial" -serial file:"$CONSOLE" \
        -netdev "user,id=net0,restrict=on,guestfwd=tcp:10.0.2.100:80-cmd:sh $SOURCE/site-fixture.sh $SOURCE/site" \
        -device virtio-net-pci,netdev=net0 \
        -monitor unix:"$MONITOR",server,nowait -pidfile "$WORK/pid" \
        -drive file="$DISK",index=0,if=ide,format=raw "$@" \
        > "$WORK/qemu.log" 2>&1 &
    sleep 2
}

echo "Booting the disk"
start_qemu
choose_last_entry
# As log_in does, but with longer waits: the first boot restores the
# install's checkpoint, and its hold tests rewrite their pages, more of
# them in 256 MB, so petal's prompt can take more than log_in's minute
# (rose#2498).  A new text-only install has no locked session or
# sign-in page.
wait_for "login:" 300 || fail "no login prompt"
send_line "$first_user"
wait_for "password:" 60 || fail "no password prompt"
send_line "$first_password"
wait_for "petal>" 600 || fail "could not log in"

echo "Copying the site"
run_to_prompt "mkdir site" 60 || fail "mkdir site did not finish"
for file in "$SOURCE"/site/*; do
    name=$(basename "$file")
    run_to_prompt "copy http://10.0.2.100/$name site" 60 \
        || fail "copying $name did not finish"
done
run_to_prompt "list site" 60 || fail "list site did not finish"

echo "Starting serve"
mark=$(console_mark)
type_text "sudo network serve site &live
"
wait_for_console "serve: listening on port 80" 60 "$mark" \
    || fail "serve did not start"

echo "Waiting for a checkpoint"
wait_for_checkpoint 180 || fail "no checkpoint after serve started"
stop_qemu

cp "$CONSOLE" "$WORK/setup-console"
rm -rf "$LIVE/scripts"
mv "$LIVE/scripts.new" "$LIVE/scripts"
mv "$DISK" "$LIVE/disk.img"
echo "$QEMU_MEMORY" > "$LIVE/memory"
# run.sh chooses the menu's last entry, the serial-console one, until an
# update adds "Previous" below it (update-disk.sh).
echo last > "$LIVE/entry"
rm -rf "$LIVE/setup"
mv "$WORK" "$LIVE/setup"
echo "The disk is ready: $LIVE/disk.img (logs in $LIVE/setup)"
