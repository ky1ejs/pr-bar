# Renew the sign-in token instead of asking for a new sign-in

Date: 2026-12-12

## Context

PR Bar signs in with GitHub's device flow through an OAuth App. On Dec 11, renewal was removed (f7f0c2b) on the belief that an OAuth App's tokens never expire and come with no refresh token.

The next day's exported log showed otherwise. A token granted at 23:16:40 on Dec 11 got HTTP 401 between 07:05 and 07:22 on Dec 12. That is 8 hours, the lifetime of an expiring user token. GitHub lets an OAuth App issue expiring tokens: an access token that lasts 8 hours and a refresh token that lasts 6 months ([Authorizing OAuth apps](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps)). From January 5, 2027, new apps can only issue expiring tokens ([changelog](https://blog.github.com/changelog/2026-12-04-require-expiring-user-tokens-for-new-github-apps-and-oauth-apps-ga-ga/)).

## Decision

Keep the refresh token from each sign-in and renew the access token by itself, before it expires and after a 401. This brings back the renewal code from f7f0c2b, written for an OAuth App rather than a switch to a GitHub App.

The app's owner could instead turn expiring tokens off in the OAuth App's settings. That was not chosen. Expiring tokens are what GitHub recommends and now requires of new apps, and renewal works either way: a token with no refresh token is left as it is.

The refresh timer skips its refreshes while the Mac sleeps, including maintenance wakes. A refresh token works once, so a renewal whose answer is lost on a waking network would leave a spent refresh token and sign the user out.

## Consequences

- A token saved before this change has no refresh token, so it needs one more Sign in again.
- A Debug build uses its own Keychain service, so it never spends the installed app's refresh token.
- If the refresh token is refused, or goes unused for 6 months, the popover asks for a new sign-in.
