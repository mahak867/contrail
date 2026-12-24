import Foundation

/// The developer's own web pages and contact address, shown in Settings, the privacy policy and the flight feed.
///
/// Before a release, update these to the real pages and address: App Store Connect asks for the same privacy policy
/// and support URLs, and App Review checks that they open.
enum AppLinks {
    /// The online copy of the privacy policy (docs/PRIVACY.md with its placeholders filled in).
    static let privacyPolicy: URL = URL(string: "https://mahakf.xyz/contrail/privacy")!
    /// The support page: contact details and the feed server's address.
    static let support: URL = URL(string: "https://mahakf.xyz/contrail/support")!
    /// Apple's standard licence agreement, the terms the Premium subscription is sold under.
    static let standardTerms: URL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    /// Where questions, deletion requests and feed problems go.
    static let contactEmail = "contrail@mahakf.xyz"

    /// A new mail to `contactEmail` with `subject` filled in, for the system mail app.
    static func mail(subject: String, to address: String = AppLinks.contactEmail) -> URL? {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = address
        if !subject.isEmpty { c.queryItems = [URLQueryItem(name: "subject", value: subject)] }
        return c.url
    }
}
