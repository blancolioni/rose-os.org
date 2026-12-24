# The live Rose instance

https://rose-os.org/live/ is served by Rose itself (rose#1441): a Rose
system in QEMU on this machine, where `serve` serves the directory `site`
in the first user's home. QEMU forwards 127.0.0.1:8380 to the guest's
port 80, and nginx proxies `/live/` to it (`nginx-live.conf`). The guest
can't reach the host or anything beyond it (`restrict=on`).

- `setup.sh ISO SCRIPTS` makes the disk in `~/rose-live`: it installs
  Rose from ISO with the text-only install, which has no display server
  (rose#1941), boots it, copies `site/` in through `site-fixture.sh`,
  starts `sudo network serve site &live`, and waits for a checkpoint.
  SCRIPTS is the `scripts` directory of the Rose tree that built ISO; its
  `qemu-test-lib.sh` drives QEMU, and setup keeps a copy for `run.sh`.
- `update-disk.sh DIR ISO SCRIPTS` updates a copy of that disk to a new
  build with Rose's own update (ADR 0031): it boots ISO's "Update Rose
  on hd0" entry, then boots the new set and checks that the restored
  `serve` answers on 127.0.0.1:8381.
- `update.sh ISO SCRIPTS` moves the running instance to a new build
  (see Updating).
- `run.sh` boots that disk, for `systemd/rose-live.service`, choosing the
  menu entry that `~/rose-live/entry` names. Rose restores its last
  checkpoint, so `serve` is running without being started again.

## Updating

Each nightly build that passes and is published also goes live:
`nightly-build.sh` runs `update.sh` with its ISO, and `status.txt` in
/nightly/ says whether the live instance was updated. To run a build by
hand, or a changed `site/`:

    ~/rose-site/live/update.sh rose.iso ~/git/rose/scripts

`update.sh` copies the running disk to `~/rose-live/next`, pausing QEMU
for the moment a reflink copy takes, and updates the copy with
`update-disk.sh` while the live instance keeps running. If the update,
or the boot after it, fails, its logs go to `~/rose-live/update-failed`
and `setup.sh` installs the build on a new disk instead. Then
`update.sh` stops the instance, swaps the disk in, and starts it again.
It is down until Rose has restored the checkpoint, which takes longer
the longer the disk's log is (rose#2061). The old disk, scripts, memory,
version and entry are kept as `*.prev`. If serve doesn't answer
`/status` within twenty minutes, the new disk goes to `disk.img.failed`
and the old one comes back. `~/rose-live/version` names the ISO the
running disk was made from, and the last line of `update.sh`'s output
says whether it went live by an update or by a full install.

An update replaces only the replaceable servers (ADR 0031). `serve`,
like every process that isn't replaceable, keeps the code it was
started with until a full install, and a changed `site/` also goes in
only with a full install. To install again by hand:

    systemctl --user stop rose-live.service
    ~/rose-site/live/setup.sh rose.iso ~/git/rose/scripts
    systemctl --user start rose-live.service

The logs of the last update or setup are in `~/rose-live/setup`, and those of the
running machine in `~/rose-live/run` (`serial`, `console`).

## Looking at it

    python3 ~/rose-live/scripts/qemu-screen.py ~/rose-live/run/monitor
    curl -s http://127.0.0.1:8380/status
