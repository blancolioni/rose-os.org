#!/bin/sh
# Build Rose from the latest main branches of rose, syn and idle, test it,
# and publish its installation ISOs, for i686 and x86_64, to /nightly/ on
# the website.
#
# It keeps its own clones in ~/nightly, which only track origin/main, so
# branches, worktrees and the idle in ~/bin never reach a nightly build.
# Each night it:
#
#   1. fetches the three repositories, with their tags, and stops if
#      none of them has moved since the last build that passed;
#   2. builds idle with alr, and Rose with clean-build.sh;
#   3. runs scripts/test-boot, with ROSE_TEST_NIGHTLY=1, which adds the
#      checks that CI leaves out for time (rose#1642): kilo, the second
#      and third self-test runs, and Leander's whole suite; then
#      test-boot-e1000, which is test-boot again on QEMU's e1000 card in
#      place of the virtio card (rose#1760), without those checks, if the
#      Rose being built has the e1000 driver; then test-boot-x86_64,
#      which builds the same commit for x86_64 in a tree of its own and
#      runs test-boot on it, with those checks (rose#1771); then the
#      checkpoint log's tests,
#      test-log-clean, test-log-crash and test-log-full,
#      each that the Rose being built has, one after the other, then the
#      same three on x86_64, and then
#      test-update-repeat, which updates an installation again and
#      again, and so needs a second ISO whose programs differ: it builds
#      that from the same tree with an uncommitted change, which changes
#      login's build id; and then test-bochs, which installs and tests
#      Rose under Bochs, a second emulator, and takes half an hour;
#   4. if all of them passed, copies the ISO built in step 2 to
#      rose-DATE-COMMIT.iso, with a .txt file that names the three
#      commits, and points rose-latest.iso at it; does the same with the
#      x86_64 tree's ISO, as rose-x86_64-DATE-COMMIT.iso and
#      rose-x86_64-latest.iso, if the x86_64 tests ran; and updates
#      SHA256SUMS;
#   5. keeps the last seven nightly ISOs of each architecture, and the
#      first of each month;
#   6. moves the live instance behind https://rose-os.org/live/ to that
#      ISO, with live/update.sh, which keeps the old build running if
#      the new one doesn't serve.  A failed update doesn't make the
#      night fail: status.txt says how it went.
#
# status.txt says how the last night went, whether or not it published
# an ISO.  The logs are in ~/scratch/nightly/DATE, for a week, with the
# ISOs if a test failed.
#
# NIGHTLY, OUT and LOGS can be set in the environment, for testing; with
# NIGHTLY_FORCE=1 it builds even if nothing has moved, and NIGHTLY_TESTS
# replaces the list of tests.  NIGHTLY_LIVE=0 leaves the live instance
# alone.

set -eu

NIGHTLY=${NIGHTLY:-$HOME/nightly}
OUT=${OUT:-/var/www/rose-os.org/html/nightly}
LOGS=${LOGS:-$HOME/scratch/nightly}
LIVE_UPDATE=${NIGHTLY_LIVE:-1}
SOURCE=$(cd "$(dirname "$0")" && pwd)
KEEP=7
# A test whose name ends in -x86_64 is the test without that ending, run
# in the x86_64 tree.
TESTS=${NIGHTLY_TESTS:-test-boot test-boot-e1000 test-boot-x86_64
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
        for repo in rose syn idle; do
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

for repo in rose syn idle; do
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

heads=$(for repo in rose syn idle; do
            git -C "$NIGHTLY/$repo" rev-parse HEAD
        done)
if [ "${NIGHTLY_FORCE:-0}" != 1 ] \
   && [ "$heads" = "$(cat "$NIGHTLY/.built" 2> /dev/null || true)" ]; then
    say "nothing has moved since the last build"
    exit 0
fi

say "building idle"
(cd "$NIGHTLY/idle" && alr -n build) > "$log_dir/idle.log" 2>&1 \
    || failed "building idle"

say "building Rose"
(cd "$NIGHTLY/rose" \
     && IDLE=$NIGHTLY/idle/bin/idle JOBS=${JOBS:-2} ./clean-build.sh) \
    > "$log_dir/build.log" 2>&1 \
    || failed "building Rose"

# built_iso TREE ARCH: the ISO that make built in TREE for ARCH.  Since
# rose#2205 each architecture has its own, images/ARCH/rose.iso; before,
# a tree built one architecture, in images/rose.iso.
built_iso () {
    if [ -f "$1/images/$2/rose.iso" ]; then
        echo "$1/images/$2/rose.iso"
    else
        echo "$1/images/rose.iso"
    fi
}

# The ISO that is published.  The built ISO doesn't stay this build's:
# test-update-repeat's second ISO replaces it.
iso=$log_dir/rose.iso
cp "$(built_iso "$NIGHTLY/rose" i686)" "$iso"

# second_iso: build the ISO that test-update-repeat updates to and from,
# in $log_dir/rose-dirty.iso.  An uncommitted change in the tree makes
# the build id "COMMIT-dirty", so login, which shows it, differs.
second_iso () {
    say "building a second ISO for test-update-repeat"
    echo >> "$NIGHTLY/rose/README.md"
    (cd "$NIGHTLY/rose" \
         && IDLE=$NIGHTLY/idle/bin/idle make -j"${JOBS:-2}") \
        > "$log_dir/build-dirty.log" 2>&1 \
        || failed "building the second ISO"
    git -C "$NIGHTLY/rose" checkout -q -- README.md
    cp "$(built_iso "$NIGHTLY/rose" i686)" "$log_dir/rose-dirty.iso"
}

# x86_64_tree: build Rose for x86_64 (rose#1771) in $NIGHTLY/rose-x86_64,
# a worktree of the rose clone at the same commit, since a tree builds one
# architecture at a time (rose#1769).
x86_64_tree () {
    if [ ! -d "$x86_64" ]; then
        git -C "$NIGHTLY/rose" worktree prune
        git -C "$NIGHTLY/rose" worktree add -q --detach "$x86_64" HEAD \
            || failed "making the x86_64 tree"
    fi
    git -C "$x86_64" reset -q --hard "$(git -C "$NIGHTLY/rose" rev-parse HEAD)"
    git -C "$x86_64" clean -q -f -d -x
    git -C "$x86_64" submodule update -q --init --recursive \
        || failed "updating the x86_64 tree's submodules"
    say "building Rose for x86_64"
    (cd "$x86_64" \
         && ARCH=x86_64 IDLE=$NIGHTLY/idle/bin/idle JOBS=${JOBS:-2} \
                ./clean-build.sh) \
        > "$log_dir/build-x86_64.log" 2>&1 \
        || failed "building Rose for x86_64"
    # The ISO that is published for x86_64, copied before any test runs
    # in the tree.
    iso_x86_64=$log_dir/rose-x86_64.iso
    cp "$(built_iso "$x86_64" x86_64)" "$iso_x86_64"
}

x86_64=$NIGHTLY/rose-x86_64
x86_64_built=
iso_x86_64=
passed=""
for test in $TESTS; do
    script=$test
    card=virtio
    nightly=1
    tree=$NIGHTLY/rose
    arch=i686
    case $test in
        *-x86_64)
            # Only a Rose with one architecture per tree builds for
            # x86_64.  The tree is built once, for the first such test.
            # scripts/switch-arch until rose#2205, and per-architecture
            # images since.
            [ -f "$NIGHTLY/rose/scripts/switch-arch" ] \
                || grep -q 'images/\$ARCH' "$NIGHTLY/rose/scripts/rose-iso-install" \
                || continue
            if [ -z "$x86_64_built" ]; then
                x86_64_tree
                x86_64_built=1
            fi
            script=${test%-x86_64}
            tree=$x86_64
            arch=x86_64
            ;;
    esac
    if [ "$test" = test-boot-e1000 ]; then
        # test-boot on the e1000 card (rose#1760). It comes before
        # test-update-repeat, which replaces the built ISO.
        [ -d "$NIGHTLY/rose/src/drivers/e1000" ] || continue
        script=test-boot
        card=e1000
        nightly=
    fi
    [ -f "$tree/scripts/$script" ] || continue
    args=""
    if [ "$test" = test-update-repeat ]; then
        second_iso
        args="$iso $log_dir/rose-dirty.iso"
    elif [ "$test" = test-bochs ]; then
        # the built ISO is test-update-repeat's second ISO by now
        args=$iso
    fi
    say "running $test"
    rm -rf "${log_dir:?}/$test"
    mkdir -p "$log_dir/$test"
    # shellcheck disable=SC2086 # args is word-split on purpose
    (cd "$tree" \
         && ARCH=$arch NETWORK_CARD=$card ROSE_TEST_NIGHTLY=$nightly \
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

# Only a build that passed counts: after a failure, the next night
# tries again even if nothing has moved.
echo "$heads" > "$NIGHTLY/.built"
status "passed; published $published"
say "published $published"

if [ "$LIVE_UPDATE" = 1 ]; then
    say "updating the live instance"
    # update.sh's last line says whether the new build went live, and
    # whether by an update or a full install.
    "$SOURCE/live/update.sh" "$OUT/$name.iso" "$NIGHTLY/rose/scripts" \
        > "$log_dir/live-update.log" 2>&1
    live="live instance $(tail -n 1 "$log_dir/live-update.log" \
        | sed 's/^update.sh: //')"
    say "$live"
    status "passed; published $published; $live"
fi
rm -f "$iso" "$log_dir/rose-dirty.iso" "$log_dir/rose-x86_64.iso"

# A week of logs; a test's directory is empty after it passes.
find "$LOGS" -mindepth 1 -maxdepth 1 -type d -mtime +7 -exec rm -rf {} +
