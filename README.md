# rose-os.org

The landing page for [Rose](https://github.com/blancolioni/rose), a persistent, capability-based operating system written in Ada.

## Layout

- `src/index.html`: the page. It is a fragment (title, styles and `<main>`), so it can also be previewed as a Claude artifact. The generator adds the document wrapper.
- `src/rose.jpg`: the rose photo, from `icons/rose-small.png` in the Rose repository.
- `src/rose-disc.webp`: the label art for the installation CD-ROM, the link to the ISO download, with its version and size beside it; 320 px wide, with a transparent background.
- `update-site.py`: fills in the "Recently merged" list with the last five pull requests merged into blancolioni/rose, the ISO download link with the version and size of the published ISO (`rose.iso.version`, written by `make publish-iso`): the x86_64 release (`rose-x86_64.iso`) once there is one, with the i686 release (`rose.iso`) on a line under it, and the i686 release until then, a release candidate's downloads while one is newer than the release (`rose-rc.iso`, and `rose-x86_64-rc.iso` for x86_64, with their `.version` files, which `make publish-iso` writes for a version with `-rc`), and the link to the latest nightly build, and writes `index.html` and `rose.jpg` to the web root.
- `nightly-build.sh`: keeps its own clones of rose, syn and idle in `~/nightly`, tracking `main`. Each night that any of them has moved, it builds idle and Rose, runs `test-boot` on QEMU's e1000 card (CI boots the virtio card), `test-boot-x86_64`, `test-random-boot` and the checkpoint log's tests (`test-log-clean`, `test-log-crash`, `test-log-full`), on i686 one night and x86_64 the next (rose#2469), then `test-update-repeat` with a second ISO built from the same tree with an uncommitted change, then, on Sundays (UTC), `test-bochs`, which installs and tests the ISO under Bochs and takes more than an hour (rose#2485), and if they all pass, publishes the ISO to `/nightly/` as `rose-DATE-COMMIT.iso`, with a `.txt` naming the three commits, `rose-latest.iso` pointing at it, and `SHA256SUMS`. It then builds and tests x86_64 in the same clone, which holds both architectures' builds, and publishes that ISO beside the i686 one, as `rose-x86_64-DATE-COMMIT.iso` with `rose-x86_64-latest.iso`. It keeps the last seven of each, and the first of each month. With the nightly key in `~/.config/rose-nightly-key` (`nightly.key` and `nightly.public`, made by Rose's `scripts/make-package-key --nightly`), it builds with `make NIGHTLY=yes` and publishes the night's packages to the `rose-nightly` source in `/nightly/packages/` (rose#2087), with aragain's, which it builds from aragain's own repository, in a fourth clone, against the night's Rose SDK (rose#2243); if aragain doesn't build, the rest are still published and `status.txt` says so. `status.txt` says how the last night went; the logs are in `~/scratch/nightly/DATE` for a week.
- `update-book.sh`: keeps its own clone of Rose at `~/rose-book-src`, tracking `main`. When `main` has moved, it builds the Rose Book (`make` in `doc/rose-book`) and publishes the PDF, and the HTML with its stylesheet and diagrams, to `/rose-book/`. Branches and worktrees never reach the website.
- `update-stats.sh`: builds a visitor report with GoAccess from `/var/log/nginx/rose-os.org.log` and its rotated copies, and writes it to `~/rose-stats/index.html`, outside the web root. IP addresses are anonymised; crawlers, 404s and query strings are left out.
- `systemd/`: user services and timers that run the generator and the book updater every 15 minutes, the stats report every hour, the nightly build at 22:00 UTC, and the upload area's cleanup once a day.

The ISOs (`/rose.iso` for i686, `/rose-x86_64.iso` for x86_64) are published separately, from the Rose repository, by `make ARCH=i686 publish-iso` and `make ARCH=x86_64 publish-iso`.

## Running

The generator needs an authenticated `gh`, and write access to `/var/www/rose-os.org/html`.

```sh
./update-site.py                      # publish to /var/www/rose-os.org/html
./update-site.py staging              # write a full page to ./staging instead
./update-site.py --fragment preview   # write the filled-in fragment, for previews
```

## Installing the timer

The units run the generator from `~/rose-site`, so clone this repository there.

```sh
cp systemd/rose-site.service systemd/rose-site.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now rose-site.timer
```

Lingering must be on (`loginctl enable-linger`) for the timer to run while you are logged out. `journalctl --user -u rose-site.service` shows the output of each run.

Changes to `src/index.html` are published by the next run, or at once with `systemctl --user start rose-site.service`.

The book's timer is installed the same way, and needs the TeX packages, make4ht and rsvg-convert that Rose's README lists for the book, and `python3-pyyaml`. The first run clones Rose, so give it a few minutes.

```sh
cp systemd/rose-book.service systemd/rose-book.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now rose-book.timer
```

The nightly build's timer is installed the same way. It needs what building and testing Rose needs (see Rose's README): `alr` in `~/bin`, GNAT, `qemu-system-x86`, `bochs` (with its `term` display), `xorriso` and the GRUB tools. Its directory has to exist, be writable by the user, and be listed by nginx, with a block like this in the site's server block:

```nginx
location /nightly/ {
    autoindex on;
    autoindex_localtime off;
    location ~ \.iso$ {
        types { }
        default_type application/octet-stream;
        add_header Content-Disposition "attachment";
    }
}
```

```sh
mkdir -p /var/www/rose-os.org/html/nightly
cp systemd/rose-nightly.service systemd/rose-nightly.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now rose-nightly.timer
```

The first run clones the three repositories. A build and the tests take about seven hours on two processors, and more than an hour longer on Sundays, with `test-bochs`; `NIGHTLY_FORCE=1 ./nightly-build.sh` builds at once, even if nothing has moved.

The stats timer needs `goaccess`, and read access to `/var/log/nginx`: the user must be in the group that owns the logs (`weblogs`), and `/etc/logrotate.d/nginx` must create new logs with that group (`create 0640 nginx weblogs`). nginx writes the site's own log, set in its server block with `access_log /var/log/nginx/rose-os.org.log main;`.

```sh
cp systemd/rose-stats.service systemd/rose-stats.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now rose-stats.timer
```

The report is private; copy it with `scp thewhitelion.eu:rose-stats/index.html .`. A user service only sees a group added after login once the user manager restarts, so if the first run says "Permission denied", run `loginctl terminate-user fraser` and log in again.

## The upload area

Rose's `copy` writes to a URL with a PUT (rose#1431), and `/upload/` on rose-os.org is somewhere for it to write to. Rose's `http_writer` sends no credentials, so the key is a secret part of the path: `http(s)://rose-os.org/upload/SECRET/NAME`. The secret is kept on the server in `~/rose-upload/secret` (mode 600), and never in this repository. Every other path under `/upload/` is a 404.

A file can be up to 16 MB. It can be read back at the URL it was put to, but the area isn't listed, and it is served as `application/octet-stream`, with `nosniff` and a sandboxing CSP, so no browser runs it as a page. The area is flat: a name with a `/` in it is refused. A PUT replaces a file of the same name. Each client gets one request a second, five at once in a burst. The limit applies before the method check, so a burst of refused methods gets 429, not 403.

The directory, outside the web root, has to be writable by nginx's group, and labelled for SELinux:

```sh
openssl rand -hex 16 > ~/rose-upload/secret && chmod 600 ~/rose-upload/secret
sudo mkdir -p /var/www/rose-os.org/upload
sudo chown fraser:nginx /var/www/rose-os.org/upload
sudo chmod 2770 /var/www/rose-os.org/upload
sudo semanage fcontext -a -t httpd_sys_rw_content_t '/var/www/rose-os.org/upload(/.*)?'
sudo restorecon -R /var/www/rose-os.org/upload
```

nginx needs a zone at the top level, and these blocks in both the https and the port-80 rose-os.org server blocks, with the secret in place of `SECRET`:

```nginx
limit_req_zone $binary_remote_addr zone=rose_upload:1m rate=1r/s;

location /upload/ {
    return 404;
}
location ^~ /upload/SECRET/ {
    alias /var/www/rose-os.org/upload/;
    limit_except GET HEAD PUT { deny all; }
    dav_methods PUT;
    create_full_put_path off;
    dav_access user:rw group:rw all:r;
    client_max_body_size 16m;
    limit_req zone=rose_upload burst=5 nodelay;
    limit_req_status 429;
    autoindex off;
    types { }
    default_type application/octet-stream;
    add_header X-Content-Type-Options nosniff always;
    add_header Content-Security-Policy "sandbox" always;
    location ~ ^/upload/[^/]+/[^/]*/ {
        return 404;
    }
}
```

Files are deleted 7 days after they were last written, by a timer installed as the others are:

```sh
cp systemd/rose-upload-clean.service systemd/rose-upload-clean.timer ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now rose-upload-clean.timer
```

## Licence

GNU General Public License v3, the same as Rose; see `LICENSE`.
