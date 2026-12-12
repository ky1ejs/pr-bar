import Foundation

/// PR Bar's GitHub OAuth App: the one place its client ID and the scope it
/// asks for are defined.
///
/// The client ID is public. The device flow needs no client secret, and the
/// app has none.
///
/// The app may issue expiring user tokens: a token that lasts 8 hours and a
/// refresh token that lasts 6 months. `TokenRenewer` renews such a token by
/// itself. A token that never expires comes with no refresh token, and is
/// left as it is.
enum OAuthApp {
    /// The OAuth App's client ID.
    static let clientID = "Ov23lix199E5m1PoUJNH"

    /// The scope the app asks for: `repo`, so private repositories are
    /// included. It allows writes too; the app only reads.
    static let scope = "repo"
}
