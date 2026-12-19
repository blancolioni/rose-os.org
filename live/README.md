# The live Rose instance

https://rose-os.org/live/ is served by Rose itself (rose#1441): a Rose
system in QEMU on this machine, where `serve` serves the directory `site`
in the first user's home. QEMU forwards 127.0.0.1:8380 to the guest's
port 80, and nginx proxies `/live/` to it (`nginx-live.conf`). The guest
can't reach the host or anything beyond it (`restrict=on`).

- `setup.sh ISO SCRIPTS` makes the disk in `~/rose-live`: it installs
  Rose from ISO, boots it, copies `site/` in through `site-fixture.sh`,
  starts `sudo network serve site &live`, and waits for a checkpoint.
  SCRIPTS is the `scripts` directory of the Rose tree that built ISO; its
  `qemu-test-lib.sh` drives QEMU, and setup keeps a copy for `run.sh`.
- `run.sh` boots that disk, for `systemd/rose-live.service`. Rose
  restores its last checkpoint, so `serve` is running without being
  started again.

## Updating

To run a new build of Rose, or a changed `site/`:

    systemctl --user stop rose-live
    ~/rose-site/live/setup.sh rose.iso ~/git/rose/scripts
    systemctl --user start rose-live

The old disk stays in place until setup has finished. The logs of the
last setup are in `~/rose-live/setup`, and those of the running machine
in `~/rose-live/run` (`serial`, `console`).

## Looking at it

    python3 ~/rose-live/scripts/qemu-screen.py ~/rose-live/run/monitor
    curl -s http://127.0.0.1:8380/status
