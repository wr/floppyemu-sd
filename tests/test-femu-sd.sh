#!/usr/bin/env bash
# test-femu-sd.sh - end-to-end tests for femu-sd on a throwaway FAT volume.
#
#   tests/test-femu-sd.sh              run everything
#   tests/test-femu-sd.sh --no-repair  skip the repair tests
#
# Runs on macOS and Linux: the platform-specific parts (making and mounting
# the test card, file locks) are in platform-macos.sh / platform-linux.sh.
# To run the Linux tests from a Mac (or anywhere with Docker), use
# tests/test-in-docker.sh.
#
# It creates a 64 MB FAT disk image, mounts it as a stand-in card, and runs
# femu-sd against it. Every command names that volume's mount point
# explicitly, so real cards (or other FAT volumes) are never touched. On
# macOS the repair tests REFORMAT the disk image - only the image.
# Everything is removed at the end. Exit status: number of failed checks.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
FEMU="$HERE/../femu-sd"
[ -x "$FEMU" ] || { echo "can't find femu-sd at $FEMU"; exit 2; }
DO_REPAIR=1
[ "${1:-}" = --no-repair ] && DO_REPAIR=0

case "$(uname -s)" in
    Darwin) . "$HERE/platform-macos.sh" ;;
    Linux)  . "$HERE/platform-linux.sh" ;;
    *)      echo "no test setup for $(uname -s) - only macOS and Linux"; exit 2 ;;
esac
plat_check || exit 2

# ------------------------------------------------------------- harness
PASS=0 FAIL=0 SKIP=0 TEST=""
OUT="" RC=0
t()    { TEST="$*"; printf '\n%s\n' "$TEST"; }
ok()   { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"
         [ -n "$OUT" ] && printf '%s\n' "$OUT" | sed 's/^/          | /'; }
skip() { SKIP=$((SKIP + 1)); printf '  skip  %s\n' "$1"; }
run()  { OUT=$("$@" 2>&1 </dev/null); RC=$?; }                 # no stdin: a prompt fails
run_in() { local in="$1"; shift; OUT=$(printf '%s\n' "$in" | "$@" 2>&1); RC=$?; }
expect_rc()  { if [ "$RC" = "$1" ]; then ok "exit $1"; else bad "exit $1 (got $RC)"; fi; }
expect_out() { case "$OUT" in *"$1"*) ok "output has: $1" ;; *) bad "output has: $1" ;; esac; }
expect()     { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
locked()     { plat_is_locked "$1"; }
same()       { cmp -s "$1" "$2"; }
one_piece()  {  # path on the card -> true if fatmap says it's contiguous
    sync; OUT=$(python3 -I "$HERE/../fatmap.py" "$(plat_fat_source)" 2>&1)
    printf '%s\n' "$OUT" | grep -qE "^  CONTIGUOUS +$1 "
}
no_temps()   { [ -z "$(find "$CARD" -name '*.femu-sd-probe.*' 2>/dev/null)" ]; }
mkimg()      { dd if=/dev/urandom of="$1" bs=1k count="$2" status=none; }

# ------------------------------------------------------------- setup
TMP=$(mktemp -d) || exit 2
VOL="FEMUT$((RANDOM % 100000))"
CARD=""
cleanup() {
    cd /
    plat_unmount
    plat_unlock_all "$TMP"
    rm -rf "$TMP"
}
trap cleanup EXIT

plat_create "$TMP/card.img" "$VOL" || { echo "couldn't create the test disk image"; exit 2; }
plat_mount "$TMP/card.img" || { echo "couldn't mount the test disk image"; exit 2; }
echo "platform:  $PLAT_NAME"
echo "test card: $CARD"

L="$TMP/local"; mkdir -p "$L/v2"
mkimg "$L/a.dsk" 800; mkimg "$L/b.dsk" 800; mkimg "$L/c.po" 140
mkimg "$L/saves.dsk" 800; cp "$L/saves.dsk" "$L/saves.orig"
"$FEMU" "$L/saves.dsk" "$CARD" >/dev/null 2>&1 </dev/null    # a file only the card has
rm "$L/saves.dsk"
cd "$L" || exit 2

# ------------------------------------------------------------- review #1
t "#1 a missing image is an error, never a destination"
run "$FEMU" a.dsk saves.dsk "$CARD"
expect_rc 1
expect_out "no such image: saves.dsk"
expect "the card's saves.dsk is untouched" same "$CARD/saves.dsk" "$L/saves.orig"

t "#1 a missing folder-like name suggests --to"
run "$FEMU" a.dsk Games "$CARD"
expect_rc 1
expect_out "use --to Games/"
expect "nothing created on the card" test ! -e "$CARD/Games"

# ------------------------------------------------------------- review #2
t "#2 --to puts images in a folder (created if needed)"
run "$FEMU" a.dsk c.po --to Games/Apple2/ "$CARD"
expect_rc 0
expect "Games/Apple2/a.dsk matches" same a.dsk "$CARD/Games/Apple2/a.dsk"
expect "Games/Apple2/c.po matches"  same c.po  "$CARD/Games/Apple2/c.po"

t "#2 --to=DEST form, and a full filename"
run "$FEMU" b.dsk --to=Mac/Lode.dsk "$CARD"
expect_rc 0
expect "Mac/Lode.dsk matches" same b.dsk "$CARD/Mac/Lode.dsk"

t "#2 --to with a full path (/Volumes/CARD/...)"
run "$FEMU" a.dsk --to "$CARD/Full/Path/"
expect_rc 0
expect "Full/Path/a.dsk matches" same a.dsk "$CARD/Full/Path/a.dsk"
expect "no copy of the card's path made on the card" test ! -e "$CARD/${CARD#/}"

t "#2 an existing card folder by full path, without --to (old behavior)"
run "$FEMU" b.dsk "$CARD/Games"
expect_rc 0
expect "Games/b.dsk matches" same b.dsk "$CARD/Games/b.dsk"
expect "no copy of the card's path made on the card" test ! -e "$CARD/${CARD#/}"

t "#2 a missing card folder by full path, without --to, is refused"
run "$FEMU" a.dsk "$CARD/NoSuch/"
expect_rc 1
expect_out "no such image"
expect "nothing created on the card" test ! -e "$CARD/NoSuch"

t "#2 a mistyped card name is refused"
BADCARD="$(dirname "$CARD")/NOPE$VOL"
run "$FEMU" a.dsk --to "$BADCARD/Games/"
expect_rc 1
expect_out "is not on a mounted FloppyEmu card"
expect "no copy of the path made on the card" test ! -e "$CARD/${BADCARD#/}"

t "#2 --to /Games/ (absolute, not on a card) is refused with a hint"
run "$FEMU" a.dsk --to /Games/ "$CARD"
expect_rc 1
expect_out "relative to its root (--to Games/)"

t "#2 a local folder is not a destination"
run "$FEMU" a.dsk "$L/v2"
expect_rc 1
expect_out "is not on a mounted FloppyEmu card"

t "#2 a filename DEST with several images is refused"
run "$FEMU" a.dsk b.dsk --to Mac/x.dsk "$CARD"
expect_rc 1
expect_out "DEST must be a folder"

t "#2 two destinations are refused"
run "$FEMU" a.dsk --to Games/ "$CARD/Mac"
expect_rc 1
expect_out "more than one destination"

t "options only go with their command"
run "$FEMU" list --to Games/ "$CARD";        expect_rc 1; expect_out "--to only goes with push"
run "$FEMU" a.dsk --backup-dir x "$CARD";    expect_rc 1; expect_out "--backup-dir only goes with repair"
run "$FEMU" a.dsk --bogus "$CARD";           expect_rc 1; expect_out "unknown option"

t "a file named with a leading dash, after --"
cp a.dsk ./-dash.dsk
run "$FEMU" "$CARD" -- -dash.dsk
expect_rc 0
expect "-dash.dsk matches" same ./-dash.dsk "$CARD/-dash.dsk"

# ------------------------------------------------------------- review #3 (push)
t "#3 a lock on the local file (Finder lock / no write permission) is not copied"
cp b.dsk lockedlocal.dsk; plat_lock lockedlocal.dsk
run "$FEMU" lockedlocal.dsk "$CARD"
expect_rc 0
expect "card copy is not locked" eval '! locked "$CARD/lockedlocal.dsk"'
run "$FEMU" lockedlocal.dsk "$CARD"
expect_rc 0
expect_out "updated in place"

t "#3 a lock on the card survives an in-place push"
plat_lock "$CARD/Mac/Lode.dsk"
mkimg v2/Lode.dsk 800
run "$FEMU" v2/Lode.dsk --to Mac/ "$CARD"
expect_rc 0
expect_out "still locked"
expect "contents updated" same v2/Lode.dsk "$CARD/Mac/Lode.dsk"
expect "still locked" locked "$CARD/Mac/Lode.dsk"

t "#3 a lock on the card survives a push of a different size"
mkimg v2/Lode.dsk 900
run "$FEMU" v2/Lode.dsk --to Mac/ "$CARD"
expect_rc 0
expect "contents updated" same v2/Lode.dsk "$CARD/Mac/Lode.dsk"
expect "still locked" locked "$CARD/Mac/Lode.dsk"

t "#3 a failed push onto a locked file leaves it locked, contents intact"
if [ "$(id -u)" = 0 ]; then
    skip "running as root, which can read an unreadable file - run as a normal user"
else
    cp "$CARD/Mac/Lode.dsk" v2/Lode.before
    mkimg v2/Lode.dsk 700; chmod 000 v2/Lode.dsk
    run "$FEMU" v2/Lode.dsk --to Mac/ "$CARD"
    chmod 644 v2/Lode.dsk
    expect_rc 1
    expect "still locked" locked "$CARD/Mac/Lode.dsk"
    expect "card copy unchanged" same v2/Lode.before "$CARD/Mac/Lode.dsk"
fi

# ------------------------------------------------------------- one piece
# The Emu refuses an image that's in more than one piece. Three images in a
# row, then changes that leave holes between them.
if ! command -v python3 >/dev/null; then
    t "images stay in one piece"; skip "python3 not found (fatmap.py needs it)"
else
    mkimg p1.dsk 400; mkimg p2.dsk 400; mkimg p3.dsk 400
    "$FEMU" p1.dsk p2.dsk p3.dsk --to Pieces/ "$CARD" >/dev/null 2>&1 </dev/null

    t "replacing an image with a bigger one keeps it in one piece"
    mkimg v2/p1.dsk 900
    run "$FEMU" v2/p1.dsk --to Pieces/ "$CARD"
    expect_rc 0
    expect "contents updated" same v2/p1.dsk "$CARD/Pieces/p1.dsk"
    expect "in one piece" one_piece Pieces/p1.dsk

    t "a new image that's bigger than the hole left behind is in one piece"
    mkimg p4.dsk 700
    run "$FEMU" p4.dsk --to Pieces/ "$CARD"
    expect_rc 0
    expect "Pieces/p4.dsk matches" same p4.dsk "$CARD/Pieces/p4.dsk"
    expect "in one piece" one_piece Pieces/p4.dsk

    t "a batch that replaces several images with bigger ones"
    mkimg v2/p2.dsk 1000; mkimg v2/p3.dsk 1100; mkimg v2/p4.dsk 1200
    run "$FEMU" v2/p2.dsk v2/p3.dsk v2/p4.dsk --to Pieces/ "$CARD"
    expect_rc 0
    for i in 2 3 4; do
        expect "p$i.dsk matches" same "v2/p$i.dsk" "$CARD/Pieces/p$i.dsk"
        expect "p$i.dsk in one piece" one_piece "Pieces/p$i.dsk"
    done
    expect "no temporary files left on the card" no_temps
fi

# ------------------------------------------------------------- failed pushes
# A push that fails must leave the card's copy as it was - the card may
# have the only copy.

t "a copy that goes wrong partway leaves the card's copy intact"
mkimg half.dsk 300; "$FEMU" half.dsk "$CARD" >/dev/null 2>&1 </dev/null
mkimg v2/half.dsk 500
mkdir -p "$TMP/badcmp"; printf '#!/bin/sh\nexit 1\n' > "$TMP/badcmp/cmp"; chmod +x "$TMP/badcmp/cmp"
run env PATH="$TMP/badcmp:$PATH" "$FEMU" v2/half.dsk "$CARD"   # the copy never matches
expect_rc 1
expect_out "half.dsk was not changed"
expect "card copy unchanged" same half.dsk "$CARD/half.dsk"
expect "no temporary files left on the card" no_temps

t "a push of an unreadable image leaves the card's copy intact"
if [ "$(id -u)" = 0 ]; then
    skip "running as root, which can read an unreadable file - run as a normal user"
else
    mkimg keep.dsk 800; "$FEMU" keep.dsk "$CARD" >/dev/null 2>&1 </dev/null
    mkimg v2/keep.dsk 900; chmod 000 v2/keep.dsk
    run "$FEMU" v2/keep.dsk "$CARD"
    chmod 644 v2/keep.dsk
    expect_rc 1
    expect_out "can't read v2/keep.dsk"
    expect "card copy unchanged" same keep.dsk "$CARD/keep.dsk"
fi

t "a batch with an unreadable image copies nothing"
if [ "$(id -u)" = 0 ]; then
    skip "running as root, which can read an unreadable file - run as a normal user"
else
    mkimg v2/first.dsk 300; mkimg v2/second.dsk 300; chmod 000 v2/second.dsk
    run "$FEMU" v2/first.dsk v2/second.dsk "$CARD"
    chmod 644 v2/second.dsk
    expect_rc 1
    expect_out "can't read v2/second.dsk"
    expect "first image not copied either" test ! -e "$CARD/first.dsk"
fi

t "a push that doesn't fit on the card leaves the card's copy intact"
mkimg roomy.dsk 800; "$FEMU" roomy.dsk "$CARD" >/dev/null 2>&1 </dev/null
free_k=$(df -k "$CARD" | awk 'NR==2 {print $4}')
dd if=/dev/zero of="$CARD/filler.bin" bs=1k count=$((free_k - 1024)) status=none 2>/dev/null
mkimg v2/roomy.dsk 3000    # needs ~3 MB; ~1 MB free + the 800 KB it replaces
OUT="card free space after filler: $(df -k "$CARD" | awk 'NR==2 {print $4}') KB"
run "$FEMU" v2/roomy.dsk "$CARD"
expect_rc 1
expect_out "not enough room"
expect_out "roomy.dsk was not changed"
expect "card copy unchanged" same roomy.dsk "$CARD/roomy.dsk"

t "a push that fits only by reusing the old copy's space succeeds"
# ~1 MB free + 800 KB given back by the old copy: room for 1,500 KB
mkimg v2/roomy.dsk 1500
run "$FEMU" v2/roomy.dsk "$CARD"
expect_rc 0
expect "new copy installed" same v2/roomy.dsk "$CARD/roomy.dsk"
rm -f "$CARD/filler.bin" "$CARD/roomy.dsk"

# ------------------------------------------------------------- list
t "list shows folders, spaces, and archive notes"
cp a.dsk "My Disk.dsk"; "$FEMU" "My Disk.dsk" --to "Mac/" "$CARD" >/dev/null 2>&1 </dev/null
mkimg big.sit 2000; "$FEMU" big.sit "$CARD" >/dev/null 2>&1 </dev/null
run "$FEMU" list "$CARD"
expect_rc 0
expect_out "Games/Apple2/c.po"
expect_out "Mac/My Disk.dsk"
expect_out "too big for the Emu to box"

t "list is fast with 1,000 files (was ~6-11 s)"
mkdir "$CARD/many"
for i in $(seq 1 1000); do : > "$CARD/many/f$i.dsk"; done
TIMEFORMAT=%R
secs=$( { time "$FEMU" list "$CARD" >/dev/null 2>&1 </dev/null; } 2>&1 )
OUT="took ${secs}s"
expect "under 2 s ($OUT)" awk -v s="$secs" 'BEGIN { exit !(s < 2) }'
rm -rf "$CARD/many"

# ------------------------------------------------------------- review #4 (repair)
if [ "$DO_REPAIR" = 1 ]; then
    BK="$TMP/backups"
    snapshot() {  # checksums of every user file on the card
        ( cd "$CARD" && find . \( -name '.Spotlight-V100' -o -name '.fseventsd' -o -name '.Trashes' \) -prune \
              -o -type f ! -name '._*' ! -name '.DS_Store' -print0 | xargs -0 cksum | LC_ALL=C sort -k3 )
    }
    BEFORE=$(snapshot)

    t "#4 a backup folder on the card itself is refused, before the prompt"
    run "$FEMU" repair --backup-dir "$CARD/bk" "$CARD"
    expect_rc 1
    expect_out "is on the card itself"
    expect "no prompt was shown" eval 'case "$OUT" in *Continue*) false ;; *) true ;; esac'

    t "#4 the prompt shows the backup folder; answering n creates nothing"
    run_in n "$FEMU" repair --backup-dir "$BK" "$CARD"
    expect_rc 1
    expect_out "backup folder: $BK"
    expect "no backup folder created" test ! -e "$BK"

    if [ "$REPAIR_REFORMATS" = 1 ]; then ERASE="the reformat"; ERASE_MSG="reformatting"
    else ERASE="deleting"; ERASE_MSG="deleting everything"; fi

    t "#4 a backup that differs only in contents stops repair before $ERASE"
    # a stand-in rsync that runs the real one, then corrupts one byte of the
    # backup: same names, same sizes, different contents. (macOS's openrsync
    # runs a second copy of "rsync" from PATH as its receiver; pass those
    # --server calls straight through.)
    mkdir -p "$TMP/shim"
    cat > "$TMP/shim/rsync" <<EOF
#!/bin/bash
case " \$* " in *" --server "*) exec $(command -v rsync) "\$@" ;; esac
$(command -v rsync) "\$@" || exit \$?
for last; do :; done
f=\$(find "\$last" -type f -path '*/Games/b.dsk' | head -1)
printf XXXX | dd of="\$f" bs=1 seek=100 conv=notrunc status=none
EOF
    chmod +x "$TMP/shim/rsync"
    run_in y env PATH="$TMP/shim:$PATH" "$FEMU" repair --backup-dir "$BK/corrupt" "$CARD"
    expect_rc 1
    expect_out "contents differ: Games/b.dsk"
    expect_out "card untouched"
    expect "$ERASE never started" eval 'case "$OUT" in *"$ERASE_MSG"*) false ;; *) true ;; esac'
    expect "every file on the card unchanged" eval '[ "$(snapshot)" = "$BEFORE" ]'

    t "#3/#4 full repair: byte-for-byte backup, contents intact, locks restored"
    plat_lock "$CARD/Games/Apple2/c.po"
    run_in y "$FEMU" repair --backup-dir "$BK/real" "$CARD"
    expect_rc 0
    expect_out "backup verified byte for byte"
    expect_out "locking 2 file(s) again"
    expect_out "$ERASE_MSG"
    CARD=$(plat_card_after_repair)   # a reformat remounts the card
    expect "card mounted" test -d "$CARD"
    expect "every file's contents intact" eval '[ "$(snapshot)" = "$BEFORE" ]'
    expect "Mac/Lode.dsk locked again"       locked "$CARD/Mac/Lode.dsk"
    expect "Games/Apple2/c.po locked again"  locked "$CARD/Games/Apple2/c.po"
    expect "unlocked files stay unlocked"    eval '! locked "$CARD/Games/b.dsk"'
    root=$(ls -d "$BK"/real/*/ 2>/dev/null | head -1)
    expect "backup kept, with files/ and locked.txt" test -d "${root}files" -a -s "${root}locked.txt"
    expect "locked.txt lists both locked files" \
        eval 'grep -qx "Mac/Lode.dsk" "${root}locked.txt" && grep -qx "Games/Apple2/c.po" "${root}locked.txt"'
fi

# ------------------------------------------------------------- the card's lock switch
t "a read-only card (like the lock switch) stops push and repair before writing"
cd "$L"
plat_unmount
plat_mount "$TMP/card.img" ro || { echo "couldn't remount the test image read-only"; exit 2; }
OUT=""
expect "file locks were written to the card (still there after a remount)" locked "$CARD/Mac/Lode.dsk"
expect "unlocked files are still unlocked after a remount" eval '! locked "$CARD/Games/b.dsk"'
run "$FEMU" a.dsk --to Games/ "$CARD";  expect_rc 1; expect_out "read-only"
run "$FEMU" repair "$CARD";             expect_rc 1; expect_out "read-only"

# ------------------------------------------------------------- summary
printf '\n%s: %d passed, %d failed, %d skipped\n' "$PLAT_NAME" "$PASS" "$FAIL" "$SKIP"
exit "$FAIL"
