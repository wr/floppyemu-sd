# platform-macos.sh - macOS setup for test-femu-sd.sh (sourced, not run).
#
# The test card is a FAT disk image attached with hdiutil. Disk Arbitration
# mounts it for the logged-in user, so no root is needed - including for
# the reformat in repair, since the image's device belongs to the user.
# A file lock is the "uchg" flag (Finder's "Locked").

PLAT_NAME="macOS (hdiutil disk image)"
REPAIR_REFORMATS=1
_WHOLE="" _DEV=""

plat_check() {
    command -v hdiutil >/dev/null || { echo "hdiutil not found"; return 1; }
}

plat_create() {  # image-file volume-name
    hdiutil create -quiet -size 64m -fs MS-DOS -volname "$2" -layout MBRSPUD "$1.dmg" 2>/dev/null \
        && mv "$1.dmg" "$1"
}

plat_mount() {  # image-file [ro] -> sets CARD
    local out opt=()
    [ "${2:-}" = ro ] && opt=(-readonly)
    out=$(hdiutil attach -nobrowse ${opt+"${opt[@]}"} "$1" 2>/dev/null) || return 1
    _WHOLE=$(printf '%s\n' "$out" | head -1 | awk '{print $1}')
    _DEV=$(printf '%s\n' "$out" | tail -1 | awk -F'\t' '{print $1}' | sed 's/ *$//')
    CARD=$(printf '%s\n' "$out" | tail -1 | awk -F'\t' '{print $3}')
    [ -d "$CARD" ]
}

plat_unmount() {
    [ -n "$_WHOLE" ] && hdiutil detach -force "$_WHOLE" >/dev/null 2>&1
    _WHOLE=""
}

plat_card_after_repair() {  # repair reformats; the card remounts, maybe elsewhere
    diskutil info "$_DEV" | awk -F': *' '/Mount Point/ {print $2; exit}'
}

plat_fat_source() { printf '%s\n' "${_DEV/\/dev\/disk//dev/rdisk}"; }   # what fatmap.py reads

plat_lock()      { chflags uchg "$1"; }
plat_is_locked() { case ",$(stat -f %Sf "$1")," in *,uchg,*) return 0 ;; esac; return 1; }
plat_unlock_all() { chflags -R nouchg "$1" 2>/dev/null; chmod -R u+rwX "$1" 2>/dev/null; }
