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
- `update.sh ISO SCRIPTS` moves the running instance to a new build
  (see Updating).
- `run.sh` boots that disk, for `systemd/rose-live.service`. Rose
  restores its last checkpoint, so `serve` is running without being
  started again.

## Updating

Each nightly build that passes and is published also goes live:
`nightly-build.sh` runs `update.sh` with its ISO, and `status.txt` in
/nightly/ says whether the live instance was updated. To run a build by
hand, or a changed `site/`:

    ~/rose-site/live/update.sh rose.iso ~/git/rose/scripts

`update.sh` makes the new disk in `~/rose-live/next` while the live
instance keeps running, then stops it, swaps the disk in, and starts it
again: a few seconds without it. The old disk, scripts and memory are
kept as `*.prev`. If serve doesn't answer `/status` within five minutes,
the new disk goes to `disk.img.failed` and the old one comes back.
`~/rose-live/version` names the ISO the running disk was made from.

The logs of the last setup are in `~/rose-live/setup`, and those of the
running machine in `~/rose-live/run` (`serial`, `console`).

## Looking at it

    python3 ~/rose-live/scripts/qemu-screen.py ~/rose-live/run/monitor
    curl -s http://127.0.0.1:8380/status
