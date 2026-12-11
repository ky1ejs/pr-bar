# pr-bar

PR Bar is a macOS menu bar app that lists your open GitHub pull requests. It shows the pull requests you wrote and the ones waiting on your review, so you can see what needs attention without opening a browser. It only reads from GitHub. It has no Dock icon.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/popover-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/popover-light.png">
  <img width="384" alt="The PR Bar popover. A header reads PR Bar with refresh and settings buttons. The Review requested section lists three pull requests, each with a CI icon (running, passed, failed), a title, an owner/repo#number reference, Review required and an age (40m, 3h, 2d). The Authored by me section lists three more: a draft with checks running, one with checks passed and Approved, and one with checks failed and Changes requested. A Quit PR Bar button is at the bottom." src="docs/screenshots/popover-light.png">
</picture>

The popover, with invented pull requests. The real one floats below the menu bar on the system's translucent material. The picture is drawn from the app's own views by `scripts/render-screenshot.sh` (see `AGENTS.md`, README screenshot).

It works with github.com only. It does not support GitHub Enterprise Server or other hosts.

## Requirements

To run the app: macOS 14 or later, and a GitHub account to sign in with (see [Sign in with GitHub](#sign-in-with-github)).

To build it: Xcode and [xcodegen](https://github.com/yonaskolb/XcodeGen). CI builds with Xcode 26.6 on macOS 26, and the project must also build with Xcode 27.1. CI pins xcodegen 2.49.0. Older local installs also work: `AGENTS.md` records that 2.44.1 generates a project that differs only in metadata and still builds and tests.

## Install a release

Releases are built by CI and listed at <https://github.com/ky1ejs/pr-bar/releases/latest>. The download is the disk image, `PRBar-v<version>.dmg`. The app is a universal binary (Apple silicon and Intel) and needs macOS 14 or later. From v0.1.1, releases are signed with a Developer ID certificate and notarized by Apple; the disk image is signed and notarized too. Older releases, made before disk images were added, have only the zip.

A release is made for every merge to `main` that changes the app (anything under `PRBar/`, or `project.yml`), with the patch number raised automatically: the release workflow builds and tests the app, signs it with the Developer ID certificate, has Apple notarize it and the disk image, then tags and publishes it. `AGENTS.md` has the details under Releasing.

1. Download `PRBar-v<version>.dmg` from the releases page.
2. Open it. A window opens with PR Bar on the left and a shortcut to your Applications folder on the right.
3. Drag PR Bar onto Applications. Then eject the disk image: click the eject button next to "PR Bar" in Finder's sidebar.
4. Open PR Bar from your Applications folder. macOS may ask you to confirm that you want to open an app downloaded from the internet; click Open.

Each release also has `PRBar-v<version>.zip`, which holds `PRBar.app` at the top level; it is the archive in-app updates download, and you can unzip it and move `PRBar.app` to Applications instead.

PR Bar's icon appears in the menu bar. Click it, click the gear icon, and sign in (see [Sign in with GitHub](#sign-in-with-github)).

### v0.1.0

v0.1.0 was ad hoc signed and not notarized, so macOS blocks it when you open it. Use a later release if you can. To open v0.1.0 anyway, open it once, close the alert (do not choose Move to Trash), then:

- **macOS 14:** in Finder, Control-click (or right-click) `PRBar.app` and choose Open from the shortcut menu, then click Open in the dialog. Do not start the app from Launchpad, which has no shortcut menu.
- **macOS 15 and later** (also available on macOS 14): open the Apple menu, then System Settings, then Privacy & Security. Scroll to the Security section and click Open Anyway. Apple says this button is available for about an hour after you try to open the app. macOS may then ask you to confirm and to enter your login password; the exact prompts depend on the macOS version.

macOS then saves PR Bar as an exception, and you can open it by double-clicking. These steps follow Apple's guide, [Open a Mac app from an unknown developer](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac), and its macOS 14 version.

## Sign in with GitHub

Click the menu bar item, then the gear icon. Under "GitHub account", click Sign in with GitHub. PR Bar asks GitHub for a code, using GitHub's device flow, and shows it:

1. Click Open github.com. The browser opens GitHub's page for entering the code. Click Copy first, or select the code, to paste it there.
2. Enter the code on GitHub and authorize PR Bar.
3. PR Bar finds out on its own and loads your pull requests. "Waiting for you to authorize PR Bar on GitHub…" shows until then.

The code expires, and settings shows the time left ("Code expires in 14:05"). Cancel stops the sign-in. Closing the popover does not: the sign-in keeps waiting, and it finishes even while the popover is closed. Open settings again to see the code. Saving a pasted token, or removing the token, cancels a pending sign-in.

If sign-in fails, settings shows why in red, for example that the code expired, that it was cancelled on GitHub, or that GitHub can't be reached. Click Start again for a new code.

When it works, settings says "Signed in with GitHub", with Sign in again and Sign out buttons.

**Signing in again.** Sign in again starts a new sign-in while the current token stays in use. Its token replaces the old one only once GitHub grants it, so cancelling leaves you signed in. The popover offers the same button when GitHub rejects the token (see [Messages](#messages)).

**Token renewal.** A token from a GitHub App sign-in expires after 8 hours and comes with a refresh token that lasts 6 months. PR Bar renews such a token by itself: 10 minutes before it expires, and at once if GitHub rejects it, then it loads again. Only one renewal runs at a time, and a refresh token GitHub refused is never sent again. If renewal fails because GitHub can't be reached, the popover says it can't reach GitHub and the next refresh tries again. If GitHub refuses the refresh token, or it is more than 6 months old, the popover asks you to sign in again.

PR Bar signs in with an OAuth App today. Its tokens never expire and have no refresh token, so there is nothing to renew: GitHub revokes one only when it goes unused for a year, when you or the app's owner revoke it, when it is pushed to a public repository, or when an eleventh token for the same app and scope pushes out the oldest or least recently used one. A rejected OAuth App token needs Sign in again. See [Switching to a GitHub App](#switching-to-a-github-app) for what renewal needs.

**Scope.** PR Bar asks for the `repo` scope, so that pull requests in private repositories are included. `repo` grants read and write access, because GitHub has no read-only scope for private repositories. PR Bar only reads. If GitHub grants less than `repo`, settings says "GitHub didn't grant access to private repositories, so pull requests in them may be missing. Sign out and sign in again to grant it."

**Organizations.** An organization may restrict which OAuth apps its members can use. Until an owner approves PR Bar, it can read only that organization's public repositories, so pull requests in its private repositories are missing. To ask for approval, open GitHub, then Settings, Applications, Authorized OAuth Apps, PR Bar, and under the organization choose Request access, then Request approval from owners. An owner approves it in the organization's Settings, under Third-party Access, OAuth app policy, with Review and Grant access. These steps follow GitHub's documentation and were not tried with PR Bar.

If the organization requires SAML single sign-on, GitHub's documentation says you need an active SSO session when you authorize an OAuth app. If that organization's pull requests are missing and PR Bar's note mentions SAML (see [Partial results](#partial-results)), start a session at `https://github.com/orgs/ORGANIZATION-NAME/sso`, then sign out of PR Bar and sign in again. This was not tried with PR Bar.

**Signing out.** Sign out removes the token from the Keychain on this Mac only. It does not revoke the token on GitHub. To revoke it, open GitHub, then Settings, Applications, Authorized OAuth Apps, and revoke PR Bar.

### Switching to a GitHub App

Token renewal works only with a GitHub App that has expiring user tokens. Registering one is the owner's step, on GitHub:

1. On GitHub, open Settings, Developer settings, GitHub Apps, New GitHub App.
2. Name it PR Bar and set the homepage URL to this repository. Leave the callback URL empty.
3. Under "Identifying and authorizing users", keep "Expire user authorization tokens" ticked and tick "Enable Device Flow".
4. Under Webhook, untick Active.
5. Under Repository permissions, set Pull requests, Commit statuses and Checks to Read-only. Metadata is read-only already. Leave every other permission at No access.
6. Under "Where can this GitHub App be installed?", choose "Any account" if you want it in organizations you don't own.
7. Create the app, then install it (Install App) on your account and on each organization whose pull requests you want, for all repositories or the ones you choose.
8. Copy its client ID. It starts with `Iv`.

Then set `OAuthApp.clientID` in `PRBar/Auth/OAuthApp.swift` to that client ID and `OAuthApp.scope` to `nil`, and release. A token you already have keeps working, since it never expires. Click Sign in again to get a token that renews.

The trade-off: a GitHub App reads only the repositories it is installed on, while the OAuth App reads every repository you can. A pull request in a repository without the app is missing from the lists. An organization owner may have to approve the installation. These permissions follow GitHub's documentation for the API calls PR Bar makes and were not tried with PR Bar.

### Use a personal access token instead

In settings, the "Use a personal access token instead" disclosure opens a field for a token. Press Return or click Save. A token saved this way shows as "Using a personal access token", with a Remove token button. Create one as described below.

## Updates

PR Bar updates itself with [Sparkle](https://sparkle-project.org). It checks GitHub for a new release about once a day, and offers to install it. Settings has "Check for Updates…", an "Automatically check for updates" switch, and shows the version you are running. Every update is signed with the project's update key, and PR Bar installs only an update whose signature matches. Update checks fetch `https://github.com/ky1ejs/pr-bar/releases/latest/download/appcast.xml`, which names the latest release's zip.

In-app updates start with the first release that has Sparkle in it. Older releases (v0.2.0 and earlier) can't update themselves: download the latest release once by hand, as in [Install a release](#install-a-release), and it updates itself from then on.

## Create a token

This is the alternative to signing in. PR Bar uses a personal access token that you paste into its settings. It asks GitHub's GraphQL API for pull requests matching `is:pr is:open author:@me archived:false` and `is:pr is:open review-requested:@me archived:false`. For each result it reads the title, URL, draft flag, creation and update times, review decision, repository name, author, and the combined status of the latest commit. It never writes to GitHub, with either kind of token.

Create the token under GitHub, Settings, Developer settings, Personal access tokens.

**Classic token.** Its scopes are documented, so this is the recommended option. No token was tested against GitHub while writing this section.

- For public repositories only, select `public_repo`, which is what GitHub's GraphQL guide names for public repositories. It also grants write access to public repositories. A token with no scopes has read-only access to public information and may be enough, but that is not confirmed for the queries PR Bar makes.
- For private repositories, select `repo`. It is broad: it grants read and write access to code, commit statuses and more. PR Bar only reads, but classic tokens have no read-only scope for private repositories, so `repo` is the smallest scope that reaches them.
- No other scope is needed.

A classic token is not tied to one owner: it can reach repositories across your account and organizations, within its scopes. An organization can still hide its repositories from the token until it is authorized for SAML single sign-on (below), and an organization can restrict classic tokens altogether.

**Fine-grained token.** Choose a resource owner. A token has one resource owner, and it can read private repositories only for that owner. It always has read-only access to public repositories on GitHub. To see private pull requests from several organizations with one token, use a classic token. Give the token access to the repositories you want, and set these repository permissions to read-only:

- Pull requests
- Commit statuses

GitHub always adds read access to Metadata. Fine-grained tokens have no Checks permission, and GitHub lists calling the Checks API with a fine-grained token as unsupported. The CI icon may therefore show only commit statuses, or "No checks". If the owner is an organization that requires approval for tokens, the token reads only public resources until an organization admin approves it.

**Organizations with SAML single sign-on.** A classic token must be authorized for each such organization: on the token's row in GitHub's token settings, click Configure SSO, then Authorize next to the organization. Fine-grained tokens are authorized when you create them. Until a token is authorized, GitHub hides that organization's pull requests, and PR Bar says so (see [Partial results](#partial-results)).

GitHub's documentation does not say which fine-grained permissions the GraphQL `search` query and `statusCheckRollup` need. Fine-grained tokens are therefore not confirmed to work with PR Bar. If you use one and the CI icon always says "No checks", or pull requests are missing, create a classic token instead.

## Using the app

Click the menu bar item to open the popover. It shows two sections, in this order:

1. **Review requested**: open pull requests where your review is requested.
2. **Authored by me**: open pull requests you wrote.

Each section has a count beside its title. Each section shows at most 50 pull requests, most recently updated first. Archived repositories are left out.

Each row shows:

- A CI icon: passed, failed, running, or no checks. This is the combined status of the latest commit.
- The title, up to two lines.
- The repository and number, as `owner/repo#123`.
- A Draft tag, when the pull request is a draft.
- The review state: Approved, Changes requested, or Review required. Nothing is shown when GitHub reports no review decision.
- The age since the pull request was opened: `now`, then minutes (`5m`), hours, days, weeks (from 2 weeks), months (from 60 days) and years (from 365 days).

Click a row to open the pull request in your browser. Use the refresh button to reload, and the gear button for settings. The Quit PR Bar button (or Command-Q while the popover is open) quits the app.

### Menu bar count

The menu bar item shows an icon. Beside it is the number of pull requests in Review requested, from the last successful load. The number is capped at `99+`. Nothing is shown beside the icon when the count is zero, when nothing has loaded yet, or when there is no token (signed out). Draft pull requests count. Pull requests that GitHub hid from the results do not.

### Refresh

PR Bar loads both sections at launch, every 5 minutes, when you open the popover, and when you click refresh. Opening the popover again within 10 seconds of the last refresh does not refresh again. Signing in, signing out, and saving or removing a token reload at once. Only one refresh runs at a time.

If a refresh fails, the last loaded list stays on screen with a note above it. The app does not refresh while it is not running; there is no background service.

### Messages

- No token: "Sign in with GitHub in Settings to see your pull requests."
- Token rejected (HTTP 401), and PR Bar couldn't renew it: one banner above both sections. After a sign-in it says "GitHub no longer accepts PR Bar's sign-in. Sign in again to keep your pull requests up to date." with a Sign in again button, which opens settings and starts a new sign-in. For a pasted token it says GitHub rejected your personal access token and offers Open Settings.
- Rate limit: says the limit was reached and when to try again. The time comes from GitHub's `retry-after` or `x-ratelimit-reset` header, or is one minute later when GitHub gives none.
- No connection: "Can't reach GitHub. Check your internet connection."
- Any other error: "Couldn't load pull requests." with a short description. The description never contains the token.
- Empty sections: "No pull requests are waiting on your review." and "You have no open pull requests."

### Partial results

GitHub can return some results and an error for the rest. When that happens, PR Bar lists what it got and shows a note that some pull requests are hidden. If GitHub's error mentions SAML, the note says an organization requires SAML single sign-on and the token isn't authorized for it. If you signed in with GitHub, see [Sign in with GitHub](#sign-in-with-github) for what to do. If you pasted a personal access token, authorize it for that organization (see [Create a token](#create-a-token)). Hidden pull requests are not counted in the menu bar.

### Notifications

PR Bar posts a notification in two cases:

- **Review requested**: a pull request appears in Review requested that was not there at the previous load. If it leaves the list and comes back, you are notified again.
- **Checks failed**: an authored pull request's CI status changes to failed. A failure that stays does not notify again. If it passes and then fails again, you are notified again.

The notification shows the repository, number and title. Click it to open the pull request.

Rules and limits, from `PRBar/Notifications/NotificationTracker.swift`:

- The first load after launch or after a token change notifies nothing. It only records what is there. Changes that happen while the app is closed are not notified.
- A section that fails to load notifies nothing and keeps its previous record. The other section is still compared.
- Hidden pull requests (see Partial results) are treated as not there. A pull request that is hidden in one load and shown in the next counts as new and notifies.
- A full page is 50 results as GitHub returned them, including any it returned as null or that are not pull requests. A full page may not be the whole list, so absence from it does not count as leaving. A pull request that really leaves and comes back while the list stays full does not notify again. The first load below a full page resets the record to what it shows. A pull request beyond the first 50 notifies the first time it is shown, however long it has been in the list.

Notifications are on by default. The setting is the "Notify about review requests and failed checks" switch in settings. Turning it off stops notifications, and changes that happen while it is off are not notified when you turn it back on. macOS asks for permission the first time there is something to post, not at launch. If you refuse, or notifications are off for PR Bar in System Settings, the switch stays on and settings shows a note to allow them under Notifications.

### Launch at login

The "Launch at login" switch in settings registers PR Bar as a login item with `SMAppService`. The switch follows the status macOS reports. If macOS needs your approval, the switch shows on, and settings says "Allow PR Bar in System Settings to finish turning this on." An Open System Settings button opens the Login Items pane. If registering or unregistering fails, settings shows "Couldn't turn on launch at login." or "Couldn't turn off launch at login."

### Settings

Click the gear in the popover. Settings has:

- The GitHub account: Sign in with GitHub when no token is stored; "Signed in with GitHub" with Sign out after signing in; or "Using a personal access token" with Remove token (see [Sign in with GitHub](#sign-in-with-github)). The "Use a personal access token instead" disclosure holds the token field, which never shows the stored token.
- The launch at login switch.
- The notifications switch.
- Automatic update checks, Check for Updates… and the running version.
- Export Logs… (see [Logs](#logs)).

Click Done to go back to the lists.

### Logs

PR Bar writes what it does to macOS's unified log, under the subsystem `dev.kylejs.prbar`: signing in, saving and renewing the token, and each load, with counts, HTTP status codes and error kinds. It never logs a token, a refresh token or a sign-in code. Pull request titles, repository names and messages from GitHub are left out or marked private. Console shows a private value as `<private>`, and Export Logs… replaces every value not marked public with `<private>` before it writes the file.

To send a log with a bug report, click Export Logs… in settings and choose where to save it. The file holds the last 24 hours, back to when PR Bar last launched: an app can read only its own process's log. It starts with the version, the macOS version and when it was exported. You can also read the log live in Console, or with `log stream --predicate 'subsystem == "dev.kylejs.prbar"' --level info`.

### Where the token is stored

The token is stored in the macOS Keychain, as a generic password item with service `dev.kylejs.prbar` and account `github-token`. A token that renews is stored in the same item with its refresh token and expiry times, as a small JSON object. Debug builds use the service `dev.kylejs.prbar.debug`, so a build from Xcode never reads, renews or replaces the installed app's token: a refresh token works once, so two apps sharing one would sign each other out. Debug builds also record how the token was added under their own `UserDefaults` key, `tokenSource.debug`. It is not written to `UserDefaults`, files or logs. It is sent only in the `Authorization` header of requests to `https://api.github.com/graphql`. The notifications setting is stored in `UserDefaults`.

**Keychain.** The token is in your login keychain. It is not synced to iCloud. v0.1.0 and builds you make yourself are ad hoc signed, so each build has a different code signature, and macOS may ask for Keychain access again after an update. If it asks, enter your login password and click Always Allow. Releases from v0.1.1 are signed with a stable Developer ID identity, which should stop that prompt after updates, but this is not yet confirmed. The rest of the work on how the token is stored is tracked in [#18](https://github.com/ky1ejs/pr-bar/issues/18). The decision to ship v1 ad hoc signed is in [#16](https://github.com/ky1ejs/pr-bar/issues/16).

## Build from source

You need Xcode and xcodegen (see [Requirements](#requirements)). From a clone:

```sh
git clone https://github.com/ky1ejs/pr-bar.git
cd pr-bar
xcodegen generate
xcodebuild -project PRBar.xcodeproj -scheme PRBar -configuration Release -destination 'platform=macOS' -derivedDataPath build/DerivedData CODE_SIGN_IDENTITY=- build
```

`xcodegen generate` writes `PRBar.xcodeproj` and `PRBar/Info.plist` from `project.yml`. Neither is committed. The Release configuration signs with a Developer ID certificate that only the release workflow has; `CODE_SIGN_IDENTITY=-` signs your build ad hoc instead. The build puts the app at `build/DerivedData/Build/Products/Release/PRBar.app`. A build made on your own Mac is not quarantined, so macOS opens it without a warning even though it is not notarized. Sparkle's documentation warns that an ad hoc signed app with the hardened runtime (which Release turns on) may not be allowed to load Sparkle; if your build quits at launch, add `ENABLE_HARDENED_RUNTIME=NO` to the command. This was not tried while writing this.

To run it, either open the app from the command line:

```sh
open build/DerivedData/Build/Products/Release/PRBar.app
```

or run `open PRBar.xcodeproj` and press Run in Xcode.

To build and run the tests:

```sh
xcodegen generate && xcodebuild -project PRBar.xcodeproj -scheme PRBar -destination 'platform=macOS' build test
```

## Development

`AGENTS.md` has the project layout, the build and test command CI runs, the xcodegen guidance, how releases are made, and the constraints (Swift and SwiftUI only, no third-party dependencies, the token only in the Keychain). Change `project.yml`, not the generated project.
