#if os(macOS)
import Foundation

/// Liang never reads the person's browser local storage (see `SystemBrowserCookies`).
public struct SystemBrowserStorage: BrowserStorageReading {
    public init() {}

    public func stores(origin: String) -> [[String: String]] { [] }
}
#endif
