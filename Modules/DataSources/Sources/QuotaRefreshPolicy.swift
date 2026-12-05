import Foundation

/// Shared pacing for quota services that rate-limit their usage endpoint.
public enum QuotaRefreshPolicy {
    public static let automaticInterval: TimeInterval = 15 * 60
    public static let sources: Set<String> = ["opencode-go"]
}
