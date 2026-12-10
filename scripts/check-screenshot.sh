#!/bin/bash
# Fails a pull request that changes how the popover in the README screenshot
# looks without also changing the screenshot. CI runs it on every pull
# request; run it locally the same way:
#
#   scripts/check-screenshot.sh BASE HEAD
#
# BASE and HEAD are commits (the pull request's base and head). The files
# compared are those changed between HEAD and its merge base with BASE.
#
# View-defining files: the files that decide what the screenshot shows.
#   PRBar/PullRequests/PopoverView.swift     the popover's views
#   PRBar/PullRequests/PopoverSizing.swift   its width and height
#   PRBar/PullRequests/RowFormatting.swift   row text, symbols, colours, messages
#   PRBar/GitHub/PullRequestSection.swift    the section titles
#   PRBarTests/ReadmeScreenshotTests.swift   the screenshot's data and card
# Screenshot files: docs/screenshots/popover-light.png and popover-dark.png.
#
# A change with no visual effect passes with a commit trailer, in any commit
# of the pull request, that says why:
#
#   No-Screenshot-Change: only renames a private helper
set -euo pipefail

VIEW_FILES=(
  PRBar/PullRequests/PopoverView.swift
  PRBar/PullRequests/PopoverSizing.swift
  PRBar/PullRequests/RowFormatting.swift
  PRBar/GitHub/PullRequestSection.swift
  PRBarTests/ReadmeScreenshotTests.swift
)
SCREENSHOT_FILES=(
  docs/screenshots/popover-light.png
  docs/screenshots/popover-dark.png
)
TRAILER=No-Screenshot-Change

if [ $# -ne 2 ] || [ -z "$1" ] || [ -z "$2" ]; then
  echo "usage: $0 BASE HEAD" >&2
  exit 2
fi
base=$1
head=$2
for commit in "$base" "$head"; do
  if ! git cat-file -e "${commit}^{commit}" 2>/dev/null; then
    echo "::error::check-screenshot: commit ${commit} is not in this clone (fetch more history)" >&2
    exit 2
  fi
done
if ! merge_base=$(git merge-base "$base" "$head"); then
  echo "::error::check-screenshot: ${base} and ${head} have no common ancestor (fetch more history)" >&2
  exit 2
fi

changed=$(git diff --name-only --no-renames "$merge_base" "$head")

in_list() {
  local path=$1; shift
  local item
  for item in "$@"; do
    [ "$path" = "$item" ] && return 0
  done
  return 1
}

views=()
shots=()
while IFS= read -r path; do
  [ -n "$path" ] || continue
  if in_list "$path" "${VIEW_FILES[@]}"; then views+=("$path"); fi
  if in_list "$path" "${SCREENSHOT_FILES[@]}"; then shots+=("$path"); fi
done <<<"$changed"

if [ ${#views[@]} -eq 0 ]; then
  echo "check-screenshot: no view-defining file changed; nothing to check."
  exit 0
fi
echo "check-screenshot: view-defining files changed: ${views[*]}"

if [ ${#shots[@]} -gt 0 ]; then
  echo "check-screenshot: screenshot files changed too: ${shots[*]}. OK."
  exit 0
fi

reasons=$(git log --format="%(trailers:key=${TRAILER},valueonly)" "${merge_base}..${head}" | sed '/^[[:space:]]*$/d')
if [ -n "$reasons" ]; then
  echo "check-screenshot: no screenshot change, and a commit says the change has no visual effect:"
  printf '  %s: %s\n' "$TRAILER" "$reasons"
  exit 0
fi

echo "::error title=README screenshot not updated::This pull request changes ${views[*]} but not docs/screenshots/. Run scripts/render-screenshot.sh and commit the PNGs it writes. If the change has no visual effect, add a commit with the trailer '${TRAILER}: <why>' (see AGENTS.md, README screenshot)."
exit 1
