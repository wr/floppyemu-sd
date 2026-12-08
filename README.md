# femu-sd

Get disk images onto a [BMOW FloppyEmu](https://www.bigmessowires.com/floppy-emu/)
SD card without ever seeing **"file not contiguous"** again.

## The problem

FloppyEmu requires every disk image to occupy a contiguous run of sectors on
the SD card's FAT filesystem. That sounds like it should just happen — and on
a fresh card it does — but modern OSes sabotage it:

- macOS's FAT driver allocates **first-fit from the front of the card**, so
  once you've deleted and re-copied images a few times, free space is Swiss
  cheese and the next copy gets shredded into the holes.
- Spotlight, fseventsd, and AppleDouble `._*` files write to the card
  *during* your copy and split it — even on an otherwise clean card.

The result is the classic FloppyEmu experience: the image you copied
yesterday works, today's refuses, and renaming it sometimes "fixes" it
(that's luck, not the filename — the copy landed past the fragmentation).

We diagnosed this by parsing a misbehaving card's FAT directly; every image
the Emu refused really was fragmented, every one it accepted was contiguous.

## The tool

```
femu-sd image.dsk                copy an image to the card, the safe way
femu-sd push a.dsk b.po          several at once (push is the default verb)
femu-sd a.dsk --to Games/Mac    into a folder on the card (created if needed)
femu-sd a.dsk --to Mac/Lode.dsk  to a specific path and name on the card
femu-sd list                     what FloppyEmu can load, folders included
femu-sd check                    read the FAT: which files are contiguous?
femu-sd repair                   repack a fragmented card (one-time fix)
femu-sd repair --backup-dir DIR  ... keeping the backup in DIR
femu-sd eject                    flush + eject
```

The card is auto-detected (it's the mounted FAT volume); pass its mount
point, like `/Volumes/SDCARD`, as the last argument if you have several.

`--to` gives the destination: a path on the card, relative to its root (the
root if omitted), or a full path that starts with the card's mount point,
like `/Volumes/SDCARD/Games/`. It's treated as a **folder** if it ends in
`/`, already exists as a folder on the card, or its last part has no
extension; otherwise it's the **full path and filename** to use (one image
only). An existing folder on the card can also be given by its full path
without `--to` (`femu-sd a.dsk /Volumes/SDCARD/Games`).

Every other argument is an image, so a mistyped image name stops with
"no such image" instead of overwriting a file on the card, and a full path
that isn't on a mounted card (a mistyped card name, say) is refused rather
than created. Each install prints `source -> destination`.

What `push` does that `cp` doesn't:

- If a **same-size file already exists** on the card, it's overwritten
  **in place** (`dd conv=notrunc`) — the file keeps its clusters, so an
  image the Emu already loads can never become fragmented by an update.
  Raw floppy images are fixed-size, so this covers the everyday case.
- A **new image, or one of a different size**, is copied next to the old
  one, compared with your file, and only then swapped in. If the copy
  fails, the card's copy is untouched.
- On macOS, `push` checks that the new copy landed **in one piece**, without
  sudo. If it didn't, it leaves that copy there to plug the holes, makes
  another after it, and deletes the extras at the end. If the card is too
  full for that, it warns you to run `repair`. (On Linux there's no
  way to see this without root, so `push` can't check; run `femu-sd check`.)
- Before changing anything, `push` checks that every image can be read and
  that the new one fits. If it only fits in the space the old copy gives
  back, the old copy is emptied first, so an error during that copy can
  leave it incomplete; `push` tells you if so.
- Fresh copies are made with Spotlight indexing disabled and the
  AppleDouble droppings cleaned up once the whole batch is done (deleting
  them between copies leaves holes the next copy would fragment into).
- **Locked image files stay locked.** This is the per-file lock (Finder's
  "Locked", the FAT read-only flag), not the card's lock switch: the Emu
  uses it to write-protect that one disk. If the image on the card is
  locked, `push` unlocks it to write and locks it again. A Finder lock on
  your local copy is *not* carried over to the card. (If the card's lock
  switch is on, the whole card is read-only and `push` stops before
  writing anything.)

`check` reads the FAT tables straight off the raw device (sudo, read-only,
FAT16 and FAT32), walks every folder, and tells you *before* the Emu does.

`repair` is the documented BMOW remedy, automated: copy everything off,
**reformat the card**, copy everything back in one pass. Deleting the files
isn't enough. Directory clusters the root folder grew into, and macOS's
Spotlight/fseventsd files, survive a delete-all and split images copied back
around them. Reformatting is the only clean slate. Safety rails:

- It only reformats the device behind the card's own mount point, and only
  if it is removable media, FAT16/FAT32, and not part of the boot disk.
  The volume name and FAT type are kept.
- Before asking to continue, it shows the device's name, size, and how it's
  connected, and says whether it's confirmed to be an SD card. That's only
  possible in an SD slot macOS reports as "Secure Digital" (like a Mac's
  built-in reader). A USB card reader looks the same to macOS as a flash
  drive or external disk, so it says so.
- It refuses to start if the card is read-only (e.g. the lock switch is on)
  or there isn't room for the backup.
- The backup is compared with the card **byte for byte** before anything
  is erased, and the card is compared with the backup again afterwards.
- The backup goes in `~/femu-sd-backups/<card>-<date>/` by default, not a
  temp folder macOS might clean out. Choose another folder with
  `--backup-dir DIR` (or the `FEMU_SD_BACKUPS` environment variable); repair
  shows the folder before asking to continue, and refuses one that's on
  the card itself. The backup is kept until you delete it, and if anything
  fails, repair tells you how to restore from it.
- Locked (write-protected) image files are recorded in the backup's
  `locked.txt` and locked again after the copy back.

## File types

`list` and `check` cover every file type the FloppyEmu manual lists:

- **Disk images:** `.dsk .do .po .nib .woz .2mg .hdv` (Apple II),
  `.img .image .moof` (Mac/Lisa floppy), `.hda .iso .cdr .toast`
  (Mac hard disk / CD-ROM).
- **Archives:** `.sit .hqx .bin .cpt .txt`. The Emu wraps these in a
  temporary "box" floppy on the fly, but only if they are under 1.4 MB;
  `list` flags the ones that are too big. (`favdisks.txt`, the Favorites
  menu config, is not treated as an archive.)

`check` skips other files, since their layout doesn't matter to the Emu.
`push` will copy anything, with a note if it isn't a type the Emu loads.

## Install

It's one shell script and one Python file, no dependencies beyond python3
for `check`:

```sh
git clone https://github.com/wr/floppyemu-sd
cd floppyemu-sd && ln -s "$PWD/femu-sd" /usr/local/bin/femu-sd
```

macOS and Linux. (On Linux the metadata-noise problem mostly doesn't exist,
but first-fit fragmentation still does. `check` and `push` work the same;
`repair` on Linux deletes and re-copies the files rather than reformatting,
so it can't clear the leftovers described above.)

## Get help

Questions? Ask in [Wells Workshop on Discord](https://discord.gg/gACNgfyB7k), where other FloppyEmu users can help too. Found a bug or want a feature? Open an [issue](https://github.com/wr/floppyemu-sd/issues).

## Not affiliated

Not affiliated with Big Mess o' Wires — just fans who lost an evening to a
fragmented card. The FloppyEmu manual (Appendix A) documents the contiguity
requirement and the manual repair procedure this tool automates.

MIT license.
