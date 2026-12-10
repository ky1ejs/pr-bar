#!/bin/bash
# Fails a pull request that changes how the popover in the README screenshot
# looks without also changing the screenshot. CI runs it on every pull
# request; run it locally the same way:
#
#   scripts/check-screenshot.sh BASE HEAD
#
# BASE and HEAD are commits (the pull request's base and head). The pull
# request's commits are those from the merge base of BASE and HEAD to HEAD.
#
# View-defining files: the files that decide what the screenshot shows.
#   PRBar/PullRequests/PopoverView.swift      the popover's views
#   PRBar/PullRequests/PopoverSizing.swift    its width and height
#   PRBar/PullRequests/RowFormatting.swift    row text, symbols, colours, messages
#   PRBar/PullRequests/PullRequestStore.swift the order of the sections
#   PRBar/PullRequests/SectionState.swift     the order of the rows
#   PRBar/GitHub/PullRequestSection.swift     the section titles
#   PRBarTests/ReadmeScreenshotTests.swift    the screenshot's data and card
# Screenshot files: docs/screenshots/popover-light.png and popover-dark.png.
#
# The rule. If no view-defining file differs between the merge base and HEAD,
# it passes. Otherwise every commit of the pull request that changes a
# view-defining file must be covered: that commit itself, or a later commit of
# the pull request (one that has it as an ancestor), either changes a
# screenshot file or carries this trailer, saying why the change has no visual
# effect:
#
#   No-Screenshot-Change: only renames a private helper
#
# A screenshot change or a trailer covers only the commits before it and its
# own, never a view change pushed after it. Merge commits' own diffs are not
# counted (their parents' commits are), but a trailer on one counts.
set -euo pipefail

VIEW_FILES=(
  PRBar/PullRequests/PopoverView.swift
  PRBar/PullRequests/PopoverSizing.swift
  PRBar/PullRequests/RowFormatting.swift
  PRBar/PullRequests/PullRequestStore.swift
  PRBar/PullRequests/SectionState.swift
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
range="${merge_base}..${head}"

# 1. Does the pull request as a whole change a view-defining file?
views=$(git diff --name-only --no-renames "$merge_base" "$head" -- "${VIEW_FILES[@]}" | tr '\n' ' ')
if [ -z "$views" ]; then
  echo "check-screenshot: no view-defining file changed; nothing to check."
  exit 0
fi
echo "check-screenshot: view-defining files changed: ${views}"

# 2. The commits that cover: those that change a screenshot file, and those
# with a non-empty trailer.
covering=()
while IFS= read -r commit; do
  [ -n "$commit" ] && covering+=("$commit")
done < <(git rev-list --no-merges --full-history "$range" -- "${SCREENSHOT_FILES[@]}")
while IFS=$'\t' read -r commit reason; do
  if [ -n "$commit" ] && [ -n "${reason//[[:space:]]/}" ]; then
    covering+=("$commit")
    echo "check-screenshot: $(git log -1 --format='%h' "$commit") has ${TRAILER}: ${reason}"
  fi
done < <(git log --format="%H%x09%(trailers:key=${TRAILER},valueonly,separator=%x20)" "$range")

# 3. Every commit that changes a view-defining file must be covered by itself
# or a later commit.
covered_by() {
  local view=$1 c
  for c in "${covering[@]+"${covering[@]}"}"; do
    if [ "$c" = "$view" ] || git merge-base --is-ancestor "$view" "$c"; then
      echo "$c"
      return 0
    fi
  done
  return 1
}

uncovered=()
while IFS= read -r commit; do
  [ -n "$commit" ] || continue
  if by=$(covered_by "$commit"); then
    echo "check-screenshot: $(git log -1 --format='%h %s' "$commit") is covered by $(git log -1 --format='%h' "$by")."
  else
    uncovered+=("$(git log -1 --format='%h (%s)' "$commit")")
  fi
done < <(git rev-list --no-merges --full-history "$range" -- "${VIEW_FILES[@]}")

if [ ${#uncovered[@]} -eq 0 ]; then
  echo "check-screenshot: every commit that changes a view-defining file is covered. OK."
  exit 0
fi

list=$(printf '%s, ' "${uncovered[@]}")
list=${list%, }
echo "::error title=README screenshot not updated::These commits change a view-defining file, and neither they nor any later commit of this pull request change docs/screenshots/ or carry a '${TRAILER}:' trailer: ${list}. Run scripts/render-screenshot.sh and commit the PNGs it writes after them. If the changes have no visual effect, add the trailer '${TRAILER}: <why>' to the last of those commits or a later one (an empty commit works). A screenshot change or a trailer covers only the commits before it and its own (see AGENTS.md, README screenshot)."
exit 1
