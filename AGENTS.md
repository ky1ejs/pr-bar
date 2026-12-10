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
- `PRBarTests/`: unit tests, written with Swift Testing.
- `.github/workflows/ci.yml`: build and test on pull requests and pushes to `main`.
- `.github/workflows/release.yml`: on every push to `main`, signs, notarizes, tags and publishes a release when the version has none (see Releasing).
- `.loop/settings.md`: settings for the agent loop that works on this repo.

## Releasing

Bump `MARKETING_VERSION` in `project.yml` (plain `X.Y.Z`) and merge. `release.yml` then runs two jobs:

- `decide` (no environment, no secrets, read-only token) reads the version and checks for a release. A push to `main` whose version is already released does nothing. If tag `v<version>` exists at another commit and the release has no zip, it exits 0 with a warning annotation and publishes nothing: bump `MARKETING_VERSION`, or delete that tag and run the workflow again from `main`.
- `release` starts only when `decide` says to publish. It is the only job that uses the `release` environment and its secrets. It builds and tests, imports the certificate into a temporary keychain, builds the universal Release app signed with Developer ID, notarizes it with `notarytool`, staples the ticket, checks the app and the unzipped zip (`codesign`, `stapler validate`, `spctl` reporting Notarized Developer ID, the team, both architectures, version and build number), then tags `v<version>` on that commit and publishes `PRBar-v<version>.zip`. The publish step does not trust `decide`: it lists the releases and looks up the tag again, and exits 0 without uploading if the release is already complete or the tag sits at another commit. `decide` and the publish step carry the same `check_release` function, so keep the two copies identical. A last step deletes the keychain and the decoded certificate even when an earlier step fails.

### Recovering from a failed release run

- Nothing is published until the last step, so a run that failed before "Publish release" (build, tests, signing, notarization, stapling, verification) left no tag and no release.
- If the cause is outside the code (a secret, Apple's notary service, the runner), re-run that same workflow run. "Re-run failed jobs" and "Re-run all jobs" are both safe: the publish step works out the release state itself, so a release that is already complete is left alone and the run ends green.
- If the cause is in the code, fix it and merge. The push to `main` starts a new run for the same version.
- If the publish step itself failed part-way: a leftover draft is deleted by any later run. A published release without its zip is finished only by re-running the same workflow run, because its tag is at that run's commit. A new push has a different commit, so it warns "not published" and skips; then bump `MARKETING_VERSION` and merge, or have a person delete the release and its tag and run the workflow again from `main`. Never push or move a tag by hand.

The build number is the workflow run number. Never push a tag by hand. The app is a universal binary (arm64 and x86_64): the release build uses a generic macOS destination and the workflow fails unless `lipo -archs` shows both.

The `release` environment is restricted to `main` and holds five secrets: `MACOS_CERTIFICATE` (base64 of the Developer ID Application `.p12`), `MACOS_CERTIFICATE_PWD`, `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD` and `APPLE_TEAM_ID`. If any is empty, the `release` job fails at its first step and names it. Agents never read or set them.

To build Release locally without the certificate, override the identity to ad hoc:

```sh
xcodegen generate && xcodebuild -project PRBar.xcodeproj -scheme PRBar -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- build
```

Without `CODE_SIGN_IDENTITY=-`, a Release build fails with `No signing certificate "Developer ID Application" found`.

## Constraints

- Swift and SwiftUI only. No third-party dependencies unless a task's criteria name one.
- The GitHub token lives in the Keychain only. It never appears in logs, `UserDefaults` or files.
- The `.xcodeproj` is generated by xcodegen and never committed.
- Don't change signing settings or the bundle ID without asking.
