#!/bin/bash
# make-dmg.sh APP OUTPUT.dmg
#
# Builds PR Bar's disk image from a built PRBar.app: a compressed, read-only
# (UDZO) HFS+ image whose volume is named "PR Bar" and holds a copy of APP as
# PRBar.app, a symlink named Applications to /Applications, and the Finder
# window's layout: .background/background.tiff and a .DS_Store, both written
# by scripts/dmg-layout.swift (see it for the layout). Nothing scripts Finder,
# so it works on a headless runner.
#
# The app is copied with ditto, unchanged: sign, notarize and staple it first.
# The image itself is not signed here. Work files and the mount point are
# private temporary folders under /tmp (see below), removed at the end; the
# writable image is detached by its own device, even on failure. Check the
# result with scripts/check-dmg.sh.
set -euo pipefail

if [ "$#" != 2 ]; then
  echo "usage: $0 APP OUTPUT.dmg" >&2
  exit 2
fi
app=$1
out=$2
case "$out" in
  *.dmg) ;;
  *) echo "make-dmg: the output must end in .dmg" >&2; exit 2 ;;
esac
if [ ! -d "$app" ] || [ -L "$app" ] || [ "$(basename "$app")" != PRBar.app ]; then
  echo "make-dmg: ${app} is not a PRBar.app folder" >&2
  exit 1
fi
script_dir=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$(dirname "$out")"
out_dir=$(cd "$(dirname "$out")" && pwd)
out="${out_dir}/$(basename "$out")"

# The writable image and its mount point live at short paths of fixed
# length, whatever the checkout's or OUTPUT's path: the .DS_Store's background
# bookmark records both the mount point and the path of the image file
# mounted there, and the alias records the mount point, so their length would
# otherwise change the .DS_Store's size with where the repo lives.
# dmg-layout.swift splits its B-tree across nodes if the records ever don't
# fit one 4096-byte page; these short paths keep them in one leaf, as Finder
# writes for a small folder. /tmp is short on every Mac (TMPDIR is not) and
# shared, so each folder is new, unique and private (mktemp -d, mode 700):
# $work holds the writable image and the layout tool, and $mnt is used only
# as the mount point. Both are removed at the end.
work=$(mktemp -d /tmp/prbar-dmg.XXXXXX)
work=$(cd "$work" && pwd -P)
mnt=""
device=""
# mounted: whether something is mounted on $mnt (it is on another device
# than the folder it is in).
mounted() {
  [ -n "$mnt" ] && [ -d "$mnt" ] && [ "$(stat -f %d "$mnt")" != "$(stat -f %d "$(dirname "$mnt")")" ]
}
cleanup() {
  if [ -n "$device" ]; then
    hdiutil detach "$device" -quiet || hdiutil detach "$device" -force -quiet || true
  fi
  if mounted; then
    hdiutil detach "$mnt" -force -quiet || true
  fi
  # Never delete through a mount point: the mount point is only removed with
  # rmdir, once nothing is mounted on it, and it is not inside $work.
  if mounted; then
    echo "make-dmg: could not detach the image at ${mnt}; detach it, then remove that folder" >&2
  elif [ -n "$mnt" ]; then
    rmdir "$mnt" || echo "make-dmg: could not remove ${mnt}" >&2
  fi
  rm -rf "$work"
}
trap cleanup EXIT

echo "Compiling the layout tool"
xcrun swiftc -O -suppress-warnings -o "$work/dmg-layout" "$script_dir/dmg-layout.swift"
"$work/dmg-layout" selftest

# A writable image with room for the app and some to spare; the compressed
# image made from it at the end does not keep the free space's bytes.
app_kb=$(du -sk "$app" | awk '{ print $1 }')
size_kb=$((app_kb + 20 * 1024))
hdiutil create -quiet -size "${size_kb}k" -fs HFS+ -volname "PR Bar" -type UDIF "$work/rw.dmg"

# Attached where only this script looks: not browsable, so it is not shown in
# Finder and no Finder window is opened or remembered for it.
mnt=$(mktemp -d /tmp/prbar-mnt.XXXXXX)
mnt=$(cd "$mnt" && pwd -P)
# Both are /private/tmp/prbar-xxx.XXXXXX, 29 characters; refuse anything much
# longer (an unusual /tmp).
if [ "${#mnt}" -gt 40 ] || [ "${#work}" -gt 40 ]; then
  echo "make-dmg: ${work} or ${mnt} is longer than 40 characters" >&2
  exit 1
fi
attach=$(hdiutil attach "$work/rw.dmg" -readwrite -nobrowse -noautoopen -noverify -mountpoint "$mnt")
device=$(awk '$1 ~ /^\/dev\/disk[0-9]+$/ { print $1; exit }' <<<"$attach")
case "$device" in
  /dev/disk[0-9]*) ;;
  *) echo "make-dmg: could not read the device from hdiutil attach: ${attach}" >&2; device=""; exit 1 ;;
esac
echo "Attached ${device} at ${mnt}"

ditto "$app" "$mnt/PRBar.app"
ln -s /Applications "$mnt/Applications"
mkdir "$mnt/.background"
"$work/dmg-layout" background "$mnt/.background"
"$work/dmg-layout" write "$mnt"
"$work/dmg-layout" check "$mnt"
# Nothing else belongs on the volume: macOS may have added .fseventsd while it
# was mounted writable.
rm -rf "$mnt/.fseventsd" "$mnt/.Trashes" "$mnt/.Spotlight-V100"

hdiutil detach "$device" -quiet
device=""

rm -f "$out"
hdiutil convert -quiet "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$out"
hdiutil verify -quiet "$out"
echo "Wrote ${out}"
