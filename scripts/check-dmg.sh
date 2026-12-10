#!/bin/bash
# check-dmg.sh IMAGE.dmg [APP]
#
# Checks a disk image made by scripts/make-dmg.sh: hdiutil verifies it and it
# is compressed (UDZO); mounted read-only, its volume is named "PR Bar" and
# holds exactly PRBar.app, an Applications symlink to /Applications, the
# .background folder and the .DS_Store; the app's signature verifies; and the
# .DS_Store and background are the layout in scripts/dmg-layout.swift (its
# records are printed). With APP, the image's PRBar.app must also be APP byte
# for byte: every path, type, mode, symlink target and file's SHA-256.
#
# Mounts where only this script looks (a temporary folder next to the image),
# not browsable, and detaches by its own device, even on failure. Doesn't
# check the image's own signature or notarization; the release workflow does.
set -euo pipefail

if [ "$#" != 1 ] && [ "$#" != 2 ]; then
  echo "usage: $0 IMAGE.dmg [APP]" >&2
  exit 2
fi
dmg=$1
app=${2:-}
[ -f "$dmg" ] || { echo "check-dmg: no image at ${dmg}" >&2; exit 1; }
if [ -n "$app" ] && [ ! -d "$app" ]; then
  echo "check-dmg: no app at ${app}" >&2
  exit 1
fi
script_dir=$(cd "$(dirname "$0")" && pwd)
dmg_dir=$(cd "$(dirname "$dmg")" && pwd)

fail() {
  echo "::error::check-dmg: $*"
  exit 1
}

work=$(mktemp -d "${dmg_dir}/.check-dmg.XXXXXX")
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
    echo "check-dmg: could not detach the image at ${mnt}; detach it, then delete ${work}" >&2
  else
    rm -rf "$work"
  fi
}
trap cleanup EXIT

hdiutil verify "$dmg"
format=$(hdiutil imageinfo "$dmg" | sed -n 's/^Format: //p')
echo "Format: ${format}"
[ "$format" = UDZO ] || fail "the image's format is '${format}', not UDZO (compressed, read-only)"

mkdir "$mnt"
attach=$(hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -noverify -mountpoint "$mnt")
device=$(awk '$1 ~ /^\/dev\/disk[0-9]+$/ { print $1; exit }' <<<"$attach")
case "$device" in
  /dev/disk[0-9]*) ;;
  *) device=""; fail "could not read the device from hdiutil attach: ${attach}" ;;
esac
echo "Attached ${device} read-only at ${mnt}"

volinfo=$(diskutil info -plist "$mnt")
volname=$(plutil -extract VolumeName raw -o - - <<<"$volinfo")
writable=$(plutil -extract WritableVolume raw -o - - <<<"$volinfo")
fstype=$(plutil -extract FilesystemType raw -o - - <<<"$volinfo")
echo "Volume: '${volname}', file system ${fstype}, writable ${writable}"
[ "$volname" = "PR Bar" ] || fail "the volume is named '${volname}', not 'PR Bar'"
[ "$writable" = false ] || fail "the volume is mounted writable"
[ "$fstype" = hfs ] || fail "the file system is ${fstype}, not HFS+"

entries=$(cd "$mnt" && ls -A | LC_ALL=C sort | tr '\n' ' ')
echo "Contents: ${entries}"
[ "$entries" = ".DS_Store .background Applications PRBar.app " ] \
  || fail "the volume holds '${entries}', not exactly .DS_Store, .background, Applications and PRBar.app"
[ "$(cd "$mnt/.background" && ls -A)" = background.tiff ] || fail ".background holds more than background.tiff"
[ -L "$mnt/Applications" ] || fail "Applications is not a symlink"
target=$(readlink "$mnt/Applications")
echo "Applications -> ${target}"
[ "$target" = /Applications ] || fail "Applications points at '${target}', not /Applications"
[ -d "$mnt/PRBar.app" ] && [ ! -L "$mnt/PRBar.app" ] || fail "PRBar.app is not a folder"
[ -f "$mnt/.DS_Store" ] && [ ! -L "$mnt/.DS_Store" ] || fail ".DS_Store is not a file"
codesign --verify --deep --strict "$mnt/PRBar.app" || fail "PRBar.app on the image fails codesign --verify --deep --strict"
echo "PRBar.app on the image: codesign --verify --deep --strict passed"

xcrun swiftc -O -suppress-warnings -o "$work/dmg-layout" "$script_dir/dmg-layout.swift"
"$work/dmg-layout" check "$mnt" || fail "the window layout is not as intended"

if [ -n "$app" ]; then
  # manifest DIR: one line per path under DIR, sorted: type, mode, and the
  # symlink's target or the file's SHA-256.
  manifest() {
    (
      cd "$1"
      find . -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' p; do
        if [ -L "$p" ]; then
          printf 'l %s -> %s\n' "$p" "$(readlink "$p")"
        elif [ -d "$p" ]; then
          printf 'd %s %s\n' "$(stat -f %Lp "$p")" "$p"
        elif [ -f "$p" ]; then
          printf 'f %s %s %s\n' "$(stat -f %Lp "$p")" "$(shasum -a 256 <"$p" | awk '{ print $1 }')" "$p"
        else
          printf '? %s\n' "$p"
        fi
      done
    )
  }
  manifest "$app" >"$work/app.manifest"
  manifest "$mnt/PRBar.app" >"$work/image.manifest"
  if ! cmp -s "$work/app.manifest" "$work/image.manifest"; then
    diff "$work/app.manifest" "$work/image.manifest" | head -40 || true
    fail "PRBar.app on the image is not ${app} byte for byte"
  fi
  echo "PRBar.app on the image is ${app} byte for byte ($(wc -l <"$work/app.manifest" | tr -d ' ') paths)."
fi

hdiutil detach "$device" -quiet
device=""
echo "Detached. The disk image is as intended."
