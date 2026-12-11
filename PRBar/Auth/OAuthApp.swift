import Foundation

/// The GitHub app PR Bar signs in with: the one place its client ID and the
/// scope it asks for are defined.
///
/// The client ID is public. The device flow needs no client secret, and the
/// app has none.
///
/// Today this is an OAuth App. Its tokens never expire and come with no
/// refresh token, so `TokenRenewer` has nothing to renew and a revoked token
/// needs a new sign-in. A GitHub App with expiring user tokens gives each
/// sign-in a refresh token, and the app then renews the token by itself. To
/// switch, set `clientID` to the GitHub App's client ID and `scope` to nil:
/// a GitHub App takes no scope, its permissions set what the token can read.
/// README.md, "Sign in with GitHub", says what the GitHub App needs.
enum OAuthApp {
    /// The app's client ID.
    static let clientID = "Ov23lix199E5m1PoUJNH"

    /// The scope the app asks for: `repo`, so private repositories are
    /// included. It allows writes too; the app only reads. nil for a GitHub
    /// App, which takes no scope.
    static let scope: String? = "repo"
}
