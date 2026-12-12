# PR Bar: agent guide

A native macOS menu bar app (Swift, SwiftUI) that lists the signed-in user's open GitHub pull requests.

## Build and test

```sh
xcodegen generate && xcodebuild -project PRBar.xcodeproj -scheme PRBar -destination 'platform=macOS' build test
```

- `xcodegen generate` writes `PRBar.xcodeproj` and `PRBar/Info.plist` from `project.yml`. Both are git-ignored: change `project.yml`, never the generated files.
- CI (`.github/workflows/ci.yml`) runs the same command on the GitHub-hosted `macos-26` runner with Xcode 26.6. The project must also build with Xcode 27.1 locally, so use no API or language feature that only one of them has.
- CI pins xcodegen 2.49.0, installed from its GitHub release and checked against a SHA-256 written in the workflow. Older local installs also work: 2.44.1 was checked, and it generates a project that differs only in metadata and still builds and tests.
- Deployment target: macOS 14. Swift language mode: 6.
- `project.yml` sets `settingPresets: none` and spells out every build setting, so an install that can't find its presets still generates a project that builds. Different xcodegen versions do not generate byte-identical projects.

## Layout

- `project.yml`: xcodegen spec. App target `PRBar` (bundle ID `dev.kylejs.prbar`, `LSUIElement = YES`) and unit test target `PRBarTests`, hosted in the app. Signing is manual. Debug is ad hoc signed (`CODE_SIGN_IDENTITY = "-"`) with no team, so build and test need no certificate. Release is signed with "Developer ID Application", the hardened runtime, a secure timestamp (`OTHER_CODE_SIGN_FLAGS = --timestamp`) and no injected `get-task-allow` entitlement; its team comes from `DEVELOPMENT_TEAM`, which the release workflow passes.
- `PRBar/`: app sources. `PRBarApp.swift` is the entry point: a `MenuBarExtra` with `.menuBarExtraStyle(.window)`.
- `PRBar/Auth/`: sign-in and the token. `DeviceFlow` runs GitHub's device flow and trades a refresh token for new tokens; `OAuthApp` holds the client ID and scope; `KeychainTokenStore` stores a `Credential` (a bare token, or JSON with a refresh token) in one Keychain item, under the service `dev.kylejs.prbar`, or `dev.kylejs.prbar.debug` in Debug builds so they never touch the installed app's token; `TokenRenewer` renews a token that has a refresh token before it expires and when GitHub rejects it, one refresh at a time, saving with a compare-and-swap (`TokenStore.replace`). It reads the Keychain once and keeps the credential in memory until `reset()`, which `PullRequestStore.tokenDidChange()` calls. Only a live launch builds a renewer.
- `PRBar/Logging/`: `Log`, the app's `os.Logger`s, and `LogExportModel`, which saves this process's log from the last day through a save panel (`LiveServices.logSaver`; inert outside a live launch).
- `PRBarTests/`: unit tests, written with Swift Testing.
- `scripts/`: the disk image. `make-dmg.sh` builds it from a built `PRBar.app`, `check-dmg.sh` mounts it read-only and checks it, and `dmg-layout.swift` draws its background and writes its window layout (see Releasing, Disk image). Also the README screenshot: `render-screenshot.sh` renders it and `check-screenshot.sh` is CI's check that it is kept current (see README screenshot).
- `docs/decisions/`: decision records, one dated Markdown note per decision, with its context and what it leaves behind.
- `docs/screenshots/`: the README screenshot, `popover-light.png` and `popover-dark.png`, written by `scripts/render-screenshot.sh`. Outside app code, so changing them publishes nothing.
- `.github/workflows/ci.yml`: build and test on pull requests and pushes to `main`, then build and check the disk image from the Debug app; and, on pull requests, the README screenshot check (`readme-screenshot`).
- `.github/workflows/release.yml`: on every push to `main` that changes app code, works out the next version, then signs, notarizes, tags and publishes a release (see Releasing).
- `.github/dependabot.yml`: weekly, grouped Dependabot updates for the workflows' actions, with a 7-day cooldown. Its PRs wait for a person, never auto-merged, because an action's code runs with this repo's secrets. It does not cover Sparkle (no `Package.swift` or `Package.resolved` is committed), which is bumped by hand (see In-app updates).
- `.loop/settings.md`: settings for the agent loop that works on this repo.

## Releasing

Merge. Every push to `main` that changes app code since the latest release publishes one, with the patch number raised automatically:

- App code means a path under `PRBar/`, or `project.yml`, in `git diff --name-only <latest tag>..HEAD`. A push that changes only `PRBarTests/`, `.github/` or docs publishes nothing. With no release tag at all, it publishes.
- The version: base is `MARKETING_VERSION` in `project.yml` (plain `X.Y.Z`), latest is the highest `vX.Y.Z` tag, compared number by number (0.1.10 is above 0.1.9; other tag names are ignored). If base is above latest, the release is base; otherwise it is latest with the patch plus one. Edit `MARKETING_VERSION` only for a minor or major bump, and set it above the latest tag: a value at or below it has no effect. `project.yml` is not updated by releases, so it keeps the last hand-set version; local builds carry that.

`release.yml` runs two jobs:

- `decide` (no environment, no secrets, read-only token) checks out full history and tags and works out the version. A commit that already has a `vX.Y.Z` tag (a re-run) gets that tag's version. A commit older than the latest tag (a re-run after a later commit was released) publishes nothing, since the later release contains it. A latest tag that is on another line of history (neither in this commit's history nor containing it) fails the run with an error naming the tag, so it can't silently stop every later release; a person must delete that tag and its release, or bring its commit into `main`. Then it checks for a release of that version. If it is already complete, nothing happens. If tag `v<version>` exists at another commit without a complete release, it exits 0 with a warning annotation and publishes nothing; a person must delete that tag, or raise `MARKETING_VERSION` above it, then run the workflow again from `main`.
- `release` starts only when `decide` says to publish. It is the only job that uses the `release` environment and its secrets. It builds and tests, imports the certificate into a temporary keychain, builds the universal Release app signed with Developer ID with `MARKETING_VERSION=<version>`, notarizes it with `notarytool`, staples the ticket, checks the app and the unzipped zip (`codesign`, `stapler validate`, `spctl` reporting Notarized Developer ID, the team, both architectures, version and build number), then signs the final zip with Sparkle's `sign_update` (from the pinned Sparkle package, its SHA-256 checked first, key on stdin), verifies that signature with the app's `SUPublicEDKey`, writes `appcast.xml` for this release, then builds the disk image `PRBar-v<version>.dmg` from the same stapled app (checked to be that app byte for byte), signs it with the app's Developer ID identity and a secure timestamp, notarizes it (a second notary wait), staples it and checks it (`codesign --verify`, `stapler validate`, `spctl -a -t open --context context:primary-signature` reporting accepted and Notarized Developer ID, and its contents again), and tags `v<version>` on that commit and publishes `PRBar-v<version>.zip`, `appcast.xml` and `PRBar-v<version>.dmg` together. A release is complete only with all three assets. The appcast still names and signs the zip; the disk image is the download for people. Every helper inside the embedded `Sparkle.framework` is checked for the Developer ID identity, the hardened runtime and a secure timestamp. The publish step does not trust `decide`: it lists the releases and looks up the tag again, and exits 0 without uploading if the release is already complete, the tag sits at another commit, or a higher `vX.Y.Z` tag has appeared since. `decide` and the publish step carry the same `check_release` function, so keep the two copies identical. A last step deletes the keychain and the decoded certificate even when an earlier step fails.

Runs on `main` queue one at a time and a publishing run is never cancelled. A newer pending run replaces an older pending one; its commit contains the older change, so that change ships in the newer run's release.

### Recovering from a failed release run

- Nothing is published until the last step, so a run that failed before "Publish release" (build, tests, signing, notarization, stapling, verification, for the app or the disk image) left no tag and no release.
- If the cause is outside the code (a secret, Apple's notary service, the runner), re-run that same workflow run. "Re-run failed jobs" and "Re-run all jobs" are both safe: the publish step works out the release state itself, so a release that is already complete is left alone and the run ends green.
- If the cause is in the code, fix it and merge. The push to `main` starts a new run, which works out the same version, since nothing was tagged.
- If the publish step itself failed part-way: a published release without its zip, its appcast or its disk image is finished by a run at the tag's commit (it uploads a new zip, a new disk image and the appcast that signs the zip, removing the old appcast first and putting the new one up last), which is a re-run of that same workflow run, or a "Run workflow" dispatch from `main` while `main` is still at that commit (the way to go once the run is past GitHub's re-run window). A leftover draft is deleted only by a later run that publishes the same version; otherwise a person must delete it. The release's tag still counts as the latest, so the next push with an app change publishes the patch after it, and that version stays incomplete unless a person finishes it this way or deletes the release and its tag. Never push or move a tag by hand.

The build number is the workflow run number. It is `sparkle:version` in the appcast, which Sparkle compares with the running app's `CFBundleVersion`, so it must only rise. Never push a tag by hand. The app is a universal binary (arm64 and x86_64): the release build uses a generic macOS destination and the workflow fails unless `lipo -archs` shows both.

The `release` environment is restricted to `main` and holds six secrets: `MACOS_CERTIFICATE` (base64 of the Developer ID Application `.p12`), `MACOS_CERTIFICATE_PWD`, `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD`, `APPLE_TEAM_ID` and `SPARKLE_PRIVATE_KEY` (Sparkle's EdDSA update key). If any is empty, the `release` job fails at its first step and names it. Agents never read or set them.

To build Release locally without the certificate, override the identity to ad hoc:

```sh
xcodegen generate && xcodebuild -project PRBar.xcodeproj -scheme PRBar -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- build
```

Without `CODE_SIGN_IDENTITY=-`, a Release build fails with `No signing certificate "Developer ID Application" found`.

Releases published before the disk image was added (v0.2.2 and earlier) have no `.dmg`. Nothing goes back to add one; a run at such a release's commit (a dispatch while `main` is at it) would count it incomplete and replace its zip and appcast with a new build along with the image.

### Disk image

`scripts/make-dmg.sh APP OUT.dmg` makes a writable HFS+ image with the volume name "PR Bar", copies `APP` in with `ditto` as `PRBar.app`, adds an `Applications` symlink to `/Applications`, has `scripts/dmg-layout.swift` draw `.background/background.tiff` (600x400 points, 1x and 2x) and write `.DS_Store`, then converts it to a compressed read-only UDZO image. The writable image and its mount point are private folders it makes with `mktemp -d` under `/tmp` (`/private/tmp/prbar-dmg.*` and `prbar-mnt.*`, 29 characters each) and removes at the end, so the `.DS_Store`, whose background bookmark records both paths, is the same size wherever the checkout is. `scripts/check-dmg.sh IMAGE [APP]` mounts it read-only (not browsable, under a temporary folder next to the image), checks the volume name, exactly those four entries, the symlink's target, the app's signature, the layout, and with `APP` that the image's app is `APP` byte for byte, then detaches it. Both detach the image by its own device even on failure. Neither signs anything; the release job signs, notarizes and staples the image.

The window layout (size and position, no toolbar or sidebar, 128-point icons, the app at the left and Applications at the right, the background) is written by `dmg-layout.swift` from the constants in its `Layout` enum, in Finder's `.DS_Store` format (one B-tree leaf when the records fit a 4096-byte page, as now with about 950 bytes free; split across nodes and levels if they ever don't; `dmg-layout.swift selftest`, run by `make-dmg.sh`, writes and reads back trees of many shapes), at build time: nothing scripts Finder, so it works on a headless runner. It is not committed because its reference to the background (an alias record and a bookmark) names the image's own volume and file IDs. To change the layout or the background, edit `Layout` (and `drawBackground`) and run `scripts/make-dmg.sh build/DerivedData/Build/Products/Release/PRBar.app build/PRBar.dmg` and `scripts/check-dmg.sh build/PRBar.dmg`; `check` prints every record and each B-tree node's use, and fails unless it matches `Layout` and both background references resolve to the image's background. How Finder draws the window can only be seen by opening the image in Finder.

### In-app updates (Sparkle)

The app updates itself with Sparkle 2, the project's only third-party dependency, pinned in `project.yml` to the commit of a release tag (`revision:`), not the tag name. To bump Sparkle, change that revision and `SIGN_UPDATE_SHA256` in `release.yml` together: the release job refuses to hand the update key to a `sign_update` whose SHA-256 differs from that constant. Its feed is `https://github.com/ky1ejs/pr-bar/releases/latest/download/appcast.xml`: each release carries an `appcast.xml` with one item for itself, so the latest release's appcast is the feed. `SUFeedURL`, `SUPublicEDKey` and `SUEnableAutomaticChecks` are in `project.yml`. The updater sits behind `AppUpdater` (`PRBar/Updates/`): `SparkleUpdater` is built only for a live launch, through `LiveServices.makeUpdater`; test-host and DEBUG fake modes get `InertUpdater`, so no test creates Sparkle or reaches the network. A build phase, "Sign Sparkle helpers", re-signs Sparkle's helpers with the app's identity, because Xcode re-signs only the framework itself; it is why the `PRBar` target turns off `ENABLE_USER_SCRIPT_SANDBOXING`.

## Constraints

- Swift and SwiftUI only. No third-party dependencies unless a task's criteria name one.
- The GitHub token, and any refresh token, lives in the Keychain only. It never appears in logs, `UserDefaults` or files. `Credential`, `AccessGrant` and every error type describe themselves without one.
- Log through `Log` (`PRBar/Logging/Log.swift`), never `print` or `NSLog`, and follow the rules in its doc comment: no token or sign-in code in any form; `.public` only for counts, status codes, error kinds and other values the app defines; everything else private or left out. Settings' Export Logs… saves the log to a file a user may send anyone.
- The `.xcodeproj` is generated by xcodegen and never committed.
- Don't change signing settings or the bundle ID without asking.

## README screenshot

The README shows the popover, rendered from invented pull requests, in light and dark: `docs/screenshots/popover-light.png` and `popover-dark.png`. `docs/` is outside the release rule's app code, so changing them publishes nothing.

- **A PR that changes what the popover or settings look like regenerates the screenshot with `scripts/render-screenshot.sh` and commits it.** Settings is not in the picture today, so a settings-only change usually leaves the PNGs unchanged; commit whatever the script writes.
- `scripts/render-screenshot.sh` (from the repo root; under a minute once the project has built) runs one test, `PRBarTests/ReadmeScreenshotTests`, with `TEST_RUNNER_PRBAR_SCREENSHOT_DIR` set. The test hosts the app's real `PopoverView` in an off-screen `NSHostingView` with a `FakeClient` and an in-memory token, sets the window's appearance to light, then dark (never the system setting), and draws it into a 2x bitmap with `cacheDisplay(in:to:)`. No token, network, screen or screen capture permission is needed, and nothing is added to the app. In a normal test run the same test renders and checks both images but writes nothing. Derived data and the log go to `build/`.
- The data is `ReadmeScreenshotFixture` in that test file: both sections, CI passed, failed and running, Approved, Changes requested and Review required, a draft, invented owners (none had a GitHub account when added) and titles. Keep it invented.
- The clock: rows show their age, and the popover reads the real clock. Each pull request is opened a fixed time before the render, in the middle of its age's range ("3h" for 3 hours 30 minutes), and the test checks every age text, so the image does not depend on when it runs. Two runs on one Mac give byte-identical PNGs. Another macOS version, font or accessibility setting (Increase Contrast, Reduce Transparency) can change pixels, which is why CI never compares them.
- What it does not show: the popover's window (its translucent material, shadow and arrow to the menu bar) is drawn by the system around the view, so the picture puts the content on a plain rounded card in the window background colour. Hover highlights and the refresh spinner are not shown.

CI's `readme-screenshot` job (`scripts/check-screenshot.sh BASE HEAD`, pull requests only) checks the pull request's commits, from the merge base of BASE and HEAD to HEAD. View-defining files are exactly the files that decide what the picture shows, the `VIEW_FILES` list in the script:

- `PRBar/PullRequests/PopoverView.swift`, `PopoverSizing.swift` and `RowFormatting.swift` (the views, their size, and the rows' text, symbols and colours)
- `PRBar/PullRequests/PullRequestStore.swift` (the order of the sections) and `SectionState.swift` (the order of the rows)
- `PRBar/GitHub/PullRequestSection.swift` (the section titles)
- `PRBarTests/ReadmeScreenshotTests.swift` (the picture's data and card)

The rule: if no view-defining file differs between the merge base and HEAD, it passes. Otherwise every commit of the pull request that changes a view-defining file must be covered: that commit itself, or a later commit of the pull request (one that has it as an ancestor), either changes `docs/screenshots/popover-light.png` or `popover-dark.png`, or carries this trailer, saying why the change has no visual effect:

```
No-Screenshot-Change: renames a private helper only
```

A screenshot change or a trailer covers its own commit and the ones before it, never a view change pushed after it. So a view-defining change made after the screenshot was regenerated fails until the screenshot is regenerated again or a trailer is added on or after it; if regenerating gives identical PNGs (git then sees no change), use the trailer. The error lists the uncovered commits and names `scripts/render-screenshot.sh`.

Put the trailer in the last paragraph of the commit message, with the other trailers. To add it later, push an empty commit (`git commit --allow-empty`) that carries it: it covers everything before it. It is read from the commits, not the PR description, because editing a description does not re-run CI. Squashing or rebasing the branch yourself is fine as long as the trailer stays in the last paragraph of a commit at or after the view change; squashing joins the commits' messages, so a trailer from any but the last of them ends up mid-message and stops counting; move it to the end. How the merge into `main` is done does not matter: the check runs on the pull request's commits, not on `main`.

Files whose views are not in the picture (`SettingsView.swift`, `MenuBarLabel.swift`, `PRBarApp.swift`) and data types that don't change how it looks (`PullRequest.swift`, `SearchResults.swift`) are left out, so the rule doesn't ask for a regeneration that cannot change the image. `PullRequestStore.swift` and `SectionState.swift` are mostly loading logic, so changes to them usually need the trailer; they are in the list because one line in each (`sections`, `sorted(_:)`) reorders the picture. Keep the list in the script, the comment in `ci.yml` and this section identical.
