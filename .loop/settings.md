# Loop settings

Settings every agent-loop goal in this repo shares. Change them only through a PR the human approves.

## Repo

- repo: ky1ejs/pr-bar
- main-branch: main
- build-and-test: `xcodegen generate && xcodebuild -project PRBar.xcodeproj -scheme PRBar -destination 'platform=macOS' build test`
- agent-guidance: AGENTS.md
- merge-method: squash
- merging-deploys: no
- reverts-allowed: no, ask
- branch-prefix: loop/
- worktree-prefix: loop-
- worktree-folder: beside the parent agent's clone
- require-ci: yes
- deny: `gh release (create|delete|edit|upload)`

## Ask first

- adding a third-party dependency
- pushing a tag or publishing a release
- changing `.github/workflows/` outside a task whose criteria name the workflow
- changing signing settings or the bundle ID

## Tracker

- tool: GitHub issues in ky1ejs/pr-bar
- goal item: an issue labelled `goal`; tasks are its sub-issues
- label per goal: the goal's slug
- dependencies: issue "blocked by" links
- status: `loop:ready`, `loop:blocked`, `loop:in-progress`, `loop:in-review` labels; closed means merged
- loop state: the last line of the issue description
- questions: issues labelled `needs-human`, assigned to ky1ejs

## Status commands

- `gh issue list -R ky1ejs/pr-bar --label <goal-slug> --state all --json number,title,state,labels --jq '.[] | "#\(.number)\t\(.state)\t\([.labels[].name | select(startswith("loop:") or . == "needs-human" or . == "follow-up" or . == "goal")] | join(","))\t\(.title)"'`
- the agent-loop plugin's `harness/loop-status.sh`

## Models

- fast tier: sonnet
- strong tier: opus

## Limits

- parallel tasks: 3
- failure limit per task: 3
- review cycles per task: 3

## Reaching the human

- GitHub notifications on issues assigned to ky1ejs
