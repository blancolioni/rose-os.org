#!/bin/sh
# Build Rose from the latest main branches of rose, syn and idle, test it,
# and publish its installation ISOs, for i686 and x86_64, to /nightly/ on
# the website, with the packages of rose-nightly, aragain's among them.
#
# It keeps its own clones in ~/nightly, which only track origin/main, so
# branches, worktrees and the idle in ~/bin never reach a nightly build.
# Each night it:
#
#   1. fetches the four repositories, rose, syn, idle and aragain, with
#      their tags, and stops if none of them has moved since the last
#      build that passed;
#   2. builds idle with alr, and Rose for i686 with clean-build.sh;
#   3. runs scripts/test-boot, with ROSE_TEST_NIGHTLY=1, which adds the
#      checks that CI leaves out for time (rose#1642): kilo, the second
#      and third self-test runs, and Leander's whole suite, on QEMU's
#      e1000 card if the Rose being built has the e1000 driver
#      (rose#1760): CI boots the virtio card on every pull request, and
#      nothing else boots the e1000, so the night's one i686 boot test
#      does (rose#2469); then test-boot-x86_64,
#      which builds Rose for x86_64 in the same tree, beside the i686
#      build (rose#2205), and runs test-boot on it, with those checks
#      (rose#1771); then test-random-boot, the random driver across a
#      restore on a processor with RDRAND and RDSEED (rose#1877), on the
#      i686 ISO, moved here from CI for time; then the
#      checkpoint log's tests,
#      test-log-clean, test-log-crash and test-log-full,
#      each that the Rose being built has, one after the other, on one
#      architecture a night: i686 on even-numbered days since 1970 and
#      x86_64 on odd ones, so each runs every other night (rose#2469);
#      and then
#      test-update-repeat, which updates an installation again and
#      again, and so needs a second ISO whose programs differ: it builds
#      that from the same tree with an uncommitted change, which changes
#      login's build id; and then test-bochs, which installs and tests
#      Rose under Bochs, a second emulator, on Sundays (UTC) only, as
#      it takes more than an hour (rose#2485);
#   4. if all of them passed, copies the ISO built in step 2 to
#      rose-DATE-COMMIT.iso, with a .txt file that names the three
#      commits, and points rose-latest.iso at it; does the same with the
#      x86_64 ISO, as rose-x86_64-DATE-COMMIT.iso and
#      rose-x86_64-latest.iso, if the x86_64 tests ran; and updates
#      SHA256SUMS;
#   5. keeps the last seven nightly ISOs of each architecture, and the
#      first of each month;
#   6. publishes the night's packages to rose-nightly, the package source
#      in /nightly/packages/ (rose#2087), for each architecture built:
#      make nightly-packages makes the next index, with only the packages
#      whose files changed, signed by the nightly key, and make
#      publish-packages checks it and puts it in place.  aragain, which
#      left Rose's core for its own repository (rose#2243), is built
#      first, against the night's Rose SDK (make sdk), with the night's
#      version, and its archive goes in with the core's packages
#      (NIGHTLY_OUTSIDE_PACKAGES).  If it doesn't build, the night
#      publishes the rest and status.txt says so: nothing in the core
#      depends on it;
#   7. moves the live instance behind https://rose-os.org/live/ to that
#      ISO, with live/update.sh, which keeps the old build running if
#      the new one doesn't serve.  A failed update doesn't make the
#      night fail: status.txt says how it went.
#
# The nightly key is in NIGHTLY_KEY_DIR, ~/.config/rose-nightly-key by
# default, outside the clones: nightly.key, which signs, and
# nightly.public, which the night's ISOs trust.  With it, every build is
# make NIGHTLY=yes, so the packages have nightly versions,
# VERSION-dev.YYYYMMDD, and florist's sources list rose-nightly and then
# rose.  Without it, or with a Rose that has no scripts/nightly-packages,
# the night builds as before and publishes no packages.
#
# status.txt says how the last night went, whether or not it published
# an ISO.  The logs are in ~/scratch/nightly/DATE, for a week, with the
# ISOs if a test failed.
#
# NIGHTLY, OUT and LOGS can be set in the environment, for testing; with
# NIGHTLY_FORCE=1 it builds even if nothing has moved, and NIGHTLY_TESTS
# replaces the list of tests, which then run as listed, the log tests of
# both architectures included.  NIGHTLY_LOG_ARCH=i686 or x86_64 picks the
# log tests' architecture in place of the day, and NIGHTLY_BOCHS=yes or
# no runs test-bochs or leaves it out in place of the day.
# NIGHTLY_LIVE=0 leaves the live instance
# alone.  A failure to publish the packages fails the night, after the
# ISOs are published, so the next night tries again.

set -eu

NIGHTLY=${NIGHTLY:-$HOME/nightly}
OUT=${OUT:-/var/www/rose-os.org/html/nightly}
LOGS=${LOGS:-$HOME/scratch/nightly}
LIVE_UPDATE=${NIGHTLY_LIVE:-1}
SOURCE=$(cd "$(dirname "$0")" && pwd)
KEEP=7
# A test whose name ends in -x86_64 is the test without that ending, run
# on the x86_64 build.  Every build and test gives ARCH, so the night
# doesn't depend on which architecture make builds by default.
# The log tests run on one architecture a night, from the day's number
# (rose#2469), unless NIGHTLY_TESTS lists the tests.
if [ -n "${NIGHTLY_TESTS:-}" ]; then
    log_arch=any
else
    log_arch=${NIGHTLY_LOG_ARCH:-$(
        [ $(( $(date -u +%s) / 86400 % 2 )) -eq 0 ] && echo i686 \
            || echo x86_64)}
fi
# test-bochs runs on Sundays (rose#2485), unless NIGHTLY_TESTS lists the
# tests.
if [ -n "${NIGHTLY_TESTS:-}" ]; then
    bochs=yes
else
    bochs=${NIGHTLY_BOCHS:-$(
        [ "$(date -u +%u)" -eq 7 ] && echo yes || echo no)}
fi
TESTS=${NIGHTLY_TESTS:-test-boot test-boot-x86_64
       test-random-boot
       test-log-clean test-log-crash test-log-full
       test-log-clean-x86_64 test-log-crash-x86_64 test-log-full-x86_64
       test-update-repeat test-bochs}

today=$(date -u +%F)
log_dir=$LOGS/$today
mkdir -p "$NIGHTLY" "$OUT" "$log_dir"

# One build at a time: a build that runs past the next night's start
# makes that night's run stop here.
exec 9> "$NIGHTLY/.lock"
flock -n 9 || { echo "nightly: a build is already running"; exit 0; }

say () {
    echo "nightly: $*"
}

status () {
    # status RESULT: write status.txt, in place
    {
        echo "Nightly build of $today: $1"
        echo
        for repo in rose syn idle aragain; do
            echo "$repo $(git -C "$NIGHTLY/$repo" log -1 \
                --format='%h %cs %s' 2> /dev/null || echo '(no clone)')"
        done
    } > "$OUT/.status.txt.new"
    chmod 644 "$OUT/.status.txt.new"
    mv -f "$OUT/.status.txt.new" "$OUT/status.txt"
}

failed () {
    # failed STEP: say that STEP failed, and stop
    say "$1 failed; the log is in $log_dir"
    status "failed: $1"
    exit 1
}

for repo in rose syn idle aragain; do
    if [ ! -d "$NIGHTLY/$repo/.git" ]; then
        git clone -q "https://github.com/blancolioni/$repo.git" \
            "$NIGHTLY/$repo" || failed "cloning $repo"
    fi
    # --tags: a fetch that names a branch brings no tags, and Rose's
    # build checks endpoint ids against its series' release tag.
    # --force: a tag that moved on GitHub replaces the clone's copy;
    # without it, the fetch is refused, and so is every night after.
    git -C "$NIGHTLY/$repo" fetch -q --tags --force origin main \
        || failed "fetching $repo"
    git -C "$NIGHTLY/$repo" reset -q --hard origin/main
    git -C "$NIGHTLY/$repo" clean -q -f -d -x
    # Rose has submodules since #1459 (HAC): bring them to the
    # commits main records.
    git -C "$NIGHTLY/$repo" submodule update -q --init --recursive \
        || failed "updating $repo submodules"
done

heads=$(for repo in rose syn idle aragain; do
            git -C "$NIGHTLY/$repo" rev-parse HEAD
        done)
if [ "${NIGHTLY_FORCE:-0}" != 1 ] \
   && [ "$heads" = "$(cat "$NIGHTLY/.built" 2> /dev/null || true)" ]; then
    say "nothing has moved since the last build"
    exit 0
fi

# The nightly key (rose#2087).  Every make, and every test, runs with
# build_env, which says whether this is a nightly build: NIGHTLY is also
# this script's own variable, the clones' directory, which make mustn't
# take from the environment.  The packages' date is the night's.
KEY_DIR=${NIGHTLY_KEY_DIR:-$HOME/.config/rose-nightly-key}
packages=
build_env=NIGHTLY=no
if [ -f "$KEY_DIR/nightly.key" ] && [ -f "$KEY_DIR/nightly.public" ] \
   && [ -f "$NIGHTLY/rose/scripts/nightly-packages" ]; then
    packages=1
    build_env="NIGHTLY=yes NIGHTLY_KEY=$KEY_DIR/nightly.public"
    build_env="$build_env NIGHTLY_DATE=$(echo "$today" | tr -d -)"
fi

say "building idle"
(cd "$NIGHTLY/idle" && alr -n build) > "$log_dir/idle.log" 2>&1 \
    || failed "building idle"

say "building Rose"
(cd "$NIGHTLY/rose" \
     && env $build_env ARCH=i686 IDLE=$NIGHTLY/idle/bin/idle \
            JOBS=${JOBS:-2} ./clean-build.sh) \
    > "$log_dir/build.log" 2>&1 \
    || failed "building Rose"

# The ISO that is published.  The built ISO doesn't stay this build's:
# test-update-repeat's second ISO replaces it.
iso=$log_dir/rose.iso
cp "$NIGHTLY/rose/images/i686/rose.iso" "$iso"

# second_iso: build the ISO that test-update-repeat updates to and from,
# in $log_dir/rose-dirty.iso.  An uncommitted change in the tree makes
# the build id "COMMIT-dirty", so login, which shows it, differs.
second_iso () {
    say "building a second ISO for test-update-repeat"
    echo >> "$NIGHTLY/rose/README.md"
    (cd "$NIGHTLY/rose" \
         && env $build_env ARCH=i686 IDLE=$NIGHTLY/idle/bin/idle \
                make -j"${JOBS:-2}") \
        > "$log_dir/build-dirty.log" 2>&1 \
        || failed "building the second ISO"
    git -C "$NIGHTLY/rose" checkout -q -- README.md
    cp "$NIGHTLY/rose/images/i686/rose.iso" "$log_dir/rose-dirty.iso"
}

# x86_64_build: build Rose for x86_64 (rose#1771) in the same tree.  Each
# architecture builds into its own directories (rose#2205), so the i686
# build stays as it was.  clean-build.sh's make clean would remove the
# i686 run-time systems, so it is make alone: the tree is clean from the
# i686 build's start.
x86_64_build () {
    say "building Rose for x86_64"
    (cd "$NIGHTLY/rose" \
         && env $build_env ARCH=x86_64 IDLE=$NIGHTLY/idle/bin/idle \
                make -j"${JOBS:-2}") \
        > "$log_dir/build-x86_64.log" 2>&1 \
        || failed "building Rose for x86_64"
    # The ISO that is published for x86_64, copied before any test runs.
    iso_x86_64=$log_dir/rose-x86_64.iso
    cp "$NIGHTLY/rose/images/x86_64/rose.iso" "$iso_x86_64"
}

x86_64_built=
iso_x86_64=
passed=""
for test in $TESTS; do
    script=$test
    card=virtio
    nightly=1
    cpu=
    tree=$NIGHTLY/rose
    arch=i686
    case $test in
        *-x86_64)
            # x86_64 is built once, for the first such test.
            if [ -z "$x86_64_built" ]; then
                x86_64_build
                x86_64_built=1
            fi
            script=${test%-x86_64}
            arch=x86_64
            ;;
    esac
    if [ "$test" = test-boot ] \
           && [ -d "$NIGHTLY/rose/src/drivers/e1000" ]; then
        # The i686 boot test on the e1000 card (rose#1760, rose#2469):
        # CI boots the virtio card.
        card=e1000
    fi
    case $test in
        test-log-*)
            # one architecture's log tests a night (rose#2469)
            case $log_arch in
                any) ;;
                "$arch") ;;
                *) continue ;;
            esac
            ;;
        test-bochs)
            # Sundays only: it takes more than an hour (rose#2485)
            [ "$bochs" = yes ] || continue
            ;;
    esac
    [ -f "$tree/scripts/$script" ] || continue
    args=""
    if [ "$test" = test-random-boot ]; then
        # The processor that "make test-random-boot" gives it for i686
        # (rose#1877), on the night's i686 ISO: the x86_64 build may have
        # replaced the tree's.
        cpu=qemu32,+rdrand,+rdseed
        args=$iso
    elif [ "$test" = test-update-repeat ]; then
        second_iso
        args="$iso $log_dir/rose-dirty.iso"
    elif [ "$test" = test-bochs ]; then
        # the built ISO is test-update-repeat's second ISO by now
        args=$iso
    fi
    # An install here takes more than the 20 minutes CI allows it
    # (the nightly of 2026-12-28, rose#2376), so the tests may wait an hour.
    say "running $test"
    rm -rf "${log_dir:?}/$test"
    mkdir -p "$log_dir/$test"
    # shellcheck disable=SC2086 # args is word-split on purpose
    (cd "$tree" \
         && env $build_env \
                ARCH=$arch NETWORK_CARD=$card ROSE_TEST_NIGHTLY=$nightly \
                ROSE_TEST_CPU=$cpu ROSE_TEST_INSTALL_SECONDS=3600 \
                ROSE_TEST_DIR=$log_dir/$test sh "scripts/$script" $args) \
        > "$log_dir/$test.log" 2>&1 \
        || failed "$test"
    passed="$passed $test"
done

# Publish: each file goes to a temporary name and is renamed into place,
# so that a download never gets half a file.

commit=$(git -C "$NIGHTLY/rose" rev-parse --short=7 HEAD)

# publish PREFIX ISO ARCH: publish ISO as PREFIX-DATE-COMMIT.iso, with its
# .txt, point PREFIX-latest.iso at it, and keep the last KEEP of
# PREFIX's ISOs, and the first of each month.
publish () {
    prefix=$1
    name=$prefix-$today-$commit
    cp "$2" "$OUT/.$name.iso.new"
    chmod 644 "$OUT/.$name.iso.new"
    mv -f "$OUT/.$name.iso.new" "$OUT/$name.iso"
    {
        echo "Rose nightly build, $today, for $3"
        echo
        for repo in rose syn idle; do
            echo "$repo $(git -C "$NIGHTLY/$repo" log -1 --format='%H %cs %s')"
        done
        echo
        echo "Tests passed:$passed"
    } > "$OUT/.$name.txt.new"
    chmod 644 "$OUT/.$name.txt.new"
    mv -f "$OUT/.$name.txt.new" "$OUT/$name.txt"
    ln -sfn "$name.iso" "$OUT/.$prefix-latest.iso.new"
    mv -fT "$OUT/.$prefix-latest.iso.new" "$OUT/$prefix-latest.iso"

    # The day of the month comes 10 characters after the prefix, past its
    # hyphen: characters 14 and 15 of rose-YYYY-MM-DD-....  The pattern
    # keeps rose- from matching rose-x86_64-'s ISOs.
    ls "$OUT" \
        | grep -E "^$prefix-[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9a-f]+\\.iso\$" \
        | sort -r | awk -v keep=$KEEP -v day=$((${#prefix} + 10)) '
            NR > keep && substr($0, day, 2) != "01" { print }' \
        | while read -r old; do
              rm -f "$OUT/$old" "$OUT/${old%.iso}.txt"
          done
}

publish rose "$iso" i686
published=$name.iso
if [ -n "$iso_x86_64" ]; then
    publish rose-x86_64 "$iso_x86_64" x86_64
    published="$published and $name.iso"
fi
name=rose-$today-$commit

(cd "$OUT" \
     && sha256sum rose-[0-9]*.iso \
            $(ls rose-x86_64-[0-9]*.iso 2> /dev/null) > .SHA256SUMS.new \
     && chmod 644 .SHA256SUMS.new \
     && mv -f .SHA256SUMS.new SHA256SUMS)

# outside_packages ARCH: build the packages of programs that left Rose's
# core, aragain's (rose#2243), against the night's Rose SDK for ARCH,
# with the night's version, VERSION-dev.YYYYMMDD, and set outside to
# their archives.  The SDK is unpacked in the night's log directory, and
# removed once they are built.  A
# failure is added to not_built, and the night goes on without it.
not_built=
outside_packages () {
    outside=
    sdk_dir=$log_dir/sdk-$1
    rm -rf "$sdk_dir"
    mkdir -p "$sdk_dir"
    # shellcheck disable=SC2086 # build_env is word-split on purpose
    if ! (cd "$NIGHTLY/rose" \
              && env $build_env ARCH=$1 IDLE=$NIGHTLY/idle/bin/idle \
                     make sdk \
              && tar -C "$sdk_dir" -xJf build/sdk/rose-sdk-*-"$1".tar.xz) \
            > "$log_dir/sdk-$1.log" 2>&1; then
        say "making the Rose SDK for $1 failed; the log is in $log_dir"
        not_built="$not_built, aragain for $1 (no SDK)"
        return 0
    fi
    sdk=$(echo "$sdk_dir"/rose-sdk-*)
    version=$(sed -n 's/.*Version *=> *"\(.*\)".*/\1/p' \
                  "$NIGHTLY/aragain/idl/game-aragain.idl")
    version=$version-dev.$(echo "$today" | tr -d -)
    say "building aragain $version for $1"
    if (cd "$NIGHTLY/aragain" \
            && make clean \
            && make toolchain \
            && make ROSE_SDK="$sdk" IDLE="$NIGHTLY/idle/bin/idle" \
                    VERSION="$version" package) \
           > "$log_dir/aragain-$1.log" 2>&1; then
        outside=$NIGHTLY/aragain/build/packages/$1/game-aragain-$version.zip
    else
        say "building aragain for $1 failed; the log is in $log_dir"
        not_built="$not_built, aragain for $1"
    fi
    rm -rf "$sdk_dir"
}

# publish_packages ARCH: publish ARCH's packages to rose-nightly
# (rose#2087), in $OUT/packages, with those of outside_packages.
publish_packages () {
    outside_packages "$1"
    say "publishing the packages for $1"
    # shellcheck disable=SC2086 # build_env is word-split on purpose
    (cd "$NIGHTLY/rose" \
         && env $build_env ARCH=$1 IDLE=$NIGHTLY/idle/bin/idle \
                NIGHTLY_SIGNING_KEY=$KEY_DIR/nightly.key \
                NIGHTLY_PUBLISH_DIR=$OUT/packages \
                NIGHTLY_OUTSIDE_PACKAGES="$outside" \
                make nightly-packages publish-packages) \
        > "$log_dir/packages-$1.log" 2>&1 \
        || failed "publishing the packages for $1"
    published="$published, the packages for $1"
}

if [ -n "$packages" ]; then
    publish_packages i686
    if [ -n "$x86_64_built" ]; then
        publish_packages x86_64
    fi
    if [ -n "$not_built" ]; then
        published="$published; not built: ${not_built#, }"
    fi
fi

# Only a build that passed counts: after a failure, the next night
# tries again even if nothing has moved.
echo "$heads" > "$NIGHTLY/.built"
status "passed; published $published"
say "published $published"

if [ "$LIVE_UPDATE" = 1 ]; then
    say "updating the live instance"
    # update.sh's last line says whether the new build went live, and
    # whether by an update or a full install.  Its exit status doesn't
    # fail the night, which has published (rose#2498).
    "$SOURCE/live/update.sh" "$OUT/$name.iso" "$NIGHTLY/rose/scripts" \
        > "$log_dir/live-update.log" 2>&1 || true
    live="live instance $(tail -n 1 "$log_dir/live-update.log" \
        | sed 's/^update.sh: //')"
    say "$live"
    status "passed; published $published; $live"
fi
rm -f "$iso" "$log_dir/rose-dirty.iso" "$log_dir/rose-x86_64.iso"

# A week of logs; a test's directory is empty after it passes.
find "$LOGS" -mindepth 1 -maxdepth 1 -type d -mtime +7 -exec rm -rf {} +
