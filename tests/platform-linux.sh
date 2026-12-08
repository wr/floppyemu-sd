# platform-linux.sh - Linux setup for test-femu-sd.sh (sourced, not run).
#
# The test card is a FAT image made with mkfs.vfat and loop-mounted:
#   - through udisks (udisksctl) when it works without root, as on most
#     desktops - the same way a real card gets auto-mounted;
#   - otherwise with mount, as root or through sudo, owned by the current
#     user (uid=/gid=), like a desktop auto-mount.
# A file lock is the FAT read-only flag, which vfat shows as a file
# without write permission. femu-sd's repair deletes and re-copies on
# Linux (no reformat).

PLAT_NAME="Linux"
REPAIR_REFORMATS=0
_HOW="" _LOOP="" _MNT=""

_mkfs() {
    local p
    for p in mkfs.vfat /sbin/mkfs.vfat /usr/sbin/mkfs.vfat mkfs.fat /sbin/mkfs.fat /usr/sbin/mkfs.fat; do
        command -v "$p" >/dev/null 2>&1 && { printf '%s\n' "$p"; return 0; }
    done
    return 1
}

_sudo() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }

plat_check() {
    _mkfs >/dev/null || { echo "mkfs.vfat not found (install dosfstools)"; return 1; }
    command -v rsync >/dev/null || { echo "rsync not found (repair needs it)"; return 1; }
    if [ "$(id -u)" = 0 ]; then
        _HOW=mount
    elif command -v udisksctl >/dev/null 2>&1 && udisksctl status >/dev/null 2>&1; then
        _HOW=udisks   # tried at mount time; falls back to sudo if refused
    elif command -v sudo >/dev/null 2>&1; then
        _HOW=mount
    else
        echo "need udisks (udisksctl), root, or sudo to mount the test image"; return 1
    fi
}

plat_create() {  # image-file volume-name
    dd if=/dev/zero of="$1" bs=1M count=64 status=none && "$(_mkfs)" -n "$2" "$1" >/dev/null
}

_mount_udisks() {  # image-file [ro]
    local out ro=()
    [ "${2:-}" = ro ] && ro=(-r)
    out=$(udisksctl loop-setup --no-user-interaction ${ro+"${ro[@]}"} -f "$1" 2>&1) || return 1
    _LOOP=$(printf '%s\n' "$out" | grep -o '/dev/loop[0-9]*' | head -1)
    [ -n "$_LOOP" ] || return 1
    # some udisks versions auto-mount the new loop device; otherwise mount it
    sleep 1
    CARD=$(findmnt -nro TARGET "$_LOOP" 2>/dev/null | head -1)
    if [ -z "$CARD" ]; then
        out=$(udisksctl mount --no-user-interaction -b "$_LOOP" 2>&1) \
            || { udisksctl loop-delete --no-user-interaction -b "$_LOOP" >/dev/null 2>&1; _LOOP=""; return 1; }
        CARD=$(printf '%s\n' "$out" | sed -n 's/^Mounted .* at \(.*\)$/\1/p' | sed 's/\.$//')
    fi
    [ -d "$CARD" ]
}

_mount_sudo() {  # image-file [ro]
    local opts="loop,uid=$(id -u),gid=$(id -g),umask=022"
    [ "${2:-}" = ro ] && opts="$opts,ro"
    _MNT="$TMP/mnt"; mkdir -p "$_MNT"
    _sudo mount -t vfat -o "$opts" "$1" "$_MNT" || return 1
    CARD="$_MNT"
}

plat_mount() {  # image-file [ro] -> sets CARD
    if [ "$_HOW" = udisks ]; then
        _mount_udisks "$@" && return 0
        command -v sudo >/dev/null 2>&1 || return 1
        echo "(udisks refused the loop mount; using sudo mount)"
        _HOW=mount
    fi
    _mount_sudo "$@"
}

plat_unmount() {
    if [ -n "$_LOOP" ]; then
        udisksctl unmount --no-user-interaction -b "$_LOOP" >/dev/null 2>&1
        udisksctl loop-delete --no-user-interaction -b "$_LOOP" >/dev/null 2>&1
        _LOOP=""
    elif [ -n "$_MNT" ] && mountpoint -q "$_MNT" 2>/dev/null; then
        _sudo umount "$_MNT"
    fi
}

plat_card_after_repair() { printf '%s\n' "$CARD"; }   # no reformat: same mount

plat_fat_source() { printf '%s\n' "$TMP/card.img"; }   # what fatmap.py reads (no root needed)

plat_lock()      { chmod a-w "$1"; }
plat_is_locked() { [ -z "$(find "$1" -maxdepth 0 -perm -200)" ]; }
plat_unlock_all() { chmod -R u+rwX "$1" 2>/dev/null; }
