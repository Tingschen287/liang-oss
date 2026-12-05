#if os(macOS)
import Foundation

/// Liang never reads the person's browser cookies: sign-ins happen in Liang's own
/// login window instead. Upstream read every browser's store with SweetCookieKit.
public struct SystemBrowserCookies: BrowserCookieReading {
    public init() {}

    public func stores(domains: [String], names: [String]) -> [[BrowserCookie]] { [] }
}
#endif
