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
# The image itself is not signed here. Work files go in a temporary folder
# next to OUTPUT, which is removed at the end; the writable image is detached
# by its own device, even on failure. Check the result with
# scripts/check-dmg.sh.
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

work=$(mktemp -d "${out_dir}/.make-dmg.XXXXXX")
mnt="$work/mnt"
device=""
# mounted: whether something is mounted on $mnt (it is on another device).
mounted() {
  [ -d "$mnt" ] && [ "$(stat -f %d "$mnt")" != "$(stat -f %d "$work")" ]
}
cleanup() {
  if [ -n "$device" ]; then
    hdiutil detach "$device" -quiet || hdiutil detach "$device" -force -quiet || true
  fi
  if mounted; then
    hdiutil detach "$mnt" -force -quiet || true
  fi
  # Never delete through a mount point.
  if mounted; then
    echo "make-dmg: could not detach the image at ${mnt}; detach it, then delete ${work}" >&2
  else
    rm -rf "$work"
  fi
}
trap cleanup EXIT

echo "Compiling the layout tool"
xcrun swiftc -O -suppress-warnings -o "$work/dmg-layout" "$script_dir/dmg-layout.swift"

# A writable image with room for the app and some to spare; the compressed
# image made from it at the end does not keep the free space's bytes.
app_kb=$(du -sk "$app" | awk '{ print $1 }')
size_kb=$((app_kb + 20 * 1024))
hdiutil create -quiet -size "${size_kb}k" -fs HFS+ -volname "PR Bar" -type UDIF "$work/rw.dmg"

# Attached where only this script looks: not browsable, so it is not shown in
# Finder and no Finder window is opened or remembered for it.
mkdir "$mnt"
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
