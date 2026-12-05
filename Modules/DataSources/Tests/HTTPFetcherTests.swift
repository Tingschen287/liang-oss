import Quotas
import Foundation
import Mockable
import Testing
@testable import DataSources
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite
struct HTTPFetcherTests {

    private static let now = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - Retry-After

    @Test
    func `should wait the seconds the server asks before trying again`() {
        #expect(HTTPFetcher.retryAfter("120", now: Self.now) == 120)
        #expect(HTTPFetcher.retryAfter("1", now: Self.now) == 1)
    }

    @Test
    func `should not trust a server asking to wait zero seconds (anthropics/claude-code#30930)`() {
        // /api/oauth/usage has been observed returning Retry-After: 0 while
        // still 429ing (anthropics/claude-code#30930). Treat 0 as no usable
        // value so the caller applies its fallback window instead.
        #expect(HTTPFetcher.retryAfter("0", now: Self.now) == nil)
    }

    @Test
    func `should wait until the future date the server gives before trying again`() {
        // 2023-11-14 22:13:20 UTC + 60s = 2023-11-14 22:14:20 UTC
        #expect(HTTPFetcher.retryAfter("Tue, 14 Nov 2023 22:14:20 GMT", now: Self.now) == 60)
    }

    @Test
    func `should not trust a try-again date in the past`() {
        #expect(HTTPFetcher.retryAfter("Tue, 14 Nov 2023 22:00:00 GMT", now: Self.now) == nil)
    }

    @Test
    func `should not trust a try-again time that is missing, blank, negative or not a number`() {
        #expect(HTTPFetcher.retryAfter(nil, now: Self.now) == nil)
        #expect(HTTPFetcher.retryAfter("", now: Self.now) == nil)
        #expect(HTTPFetcher.retryAfter("   ", now: Self.now) == nil)
        #expect(HTTPFetcher.retryAfter("not a number", now: Self.now) == nil)
        #expect(HTTPFetcher.retryAfter("-5", now: Self.now) == nil)
    }

    @Test
    func `should not trust a try-again time that is not a finite wait`() {
        // inf / -inf / nan 不能变成期限：转成整秒时会 trap，也没有可等的时刻。
        #expect(HTTPFetcher.retryAfter("inf", now: Self.now) == nil)
        #expect(HTTPFetcher.retryAfter("-inf", now: Self.now) == nil)
        #expect(HTTPFetcher.retryAfter("nan", now: Self.now) == nil)
        #expect(HTTPFetcher.retryAfter("-1", now: Self.now) == nil)
        #expect(HTTPFetcher.retryAfter("", now: Self.now) == nil)
    }

    @Test
    func `should keep a huge but finite try-again time`() {
        // 超长但有限的等待由调用方封顶；解析阶段只保证它是有限正数。
        #expect(HTTPFetcher.retryAfter("18446744073709551615", now: Self.now)?.isFinite == true)
        #expect(HTTPFetcher.retryAfter("1e308", now: Self.now)?.isFinite == true)
        #expect(HTTPFetcher.retryAfter("3600", now: Self.now) == 3600)
    }

    // MARK: - 429

    private func fetch429(_ headers: [String: String]) async -> Error? {
        let network = MockNetworkClient()
        let response = HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 429, httpVersion: nil, headerFields: headers)!
        given(network).request(.any).willReturn((Data(), response))
        let fetcher = HTTPFetcher(request: HTTPRequest(url: "https://example.com"), network: network, zone: Zones.seoul,
                                  now: { Self.now })
        do {
            _ = try await fetcher.fetch(with: nil)
            return nil
        } catch {
            return error
        }
    }

    @Test
    func `should be rate limited for as long as the server says when it answers 429`() async {
        let error = await fetch429(["Retry-After": "120"]) as? HTTPStatusError

        #expect(error?.status == 429)
        #expect(error?.reason == .rateLimited(retryAt: Self.now.addingTimeInterval(120)))
    }

    @Test
    func `should wait five minutes when the server answers 429 without a usable try-again time`() async {
        let missing = await fetch429([:]) as? HTTPStatusError
        let zero = await fetch429(["Retry-After": "0"]) as? HTTPStatusError

        #expect(missing?.reason == .rateLimited(retryAt: Self.now.addingTimeInterval(300)))
        #expect(zero?.reason == .rateLimited(retryAt: Self.now.addingTimeInterval(300)))
    }

    // MARK: - Filling a URL

    @Test
    func `should send a value with spaces and ampersands in a URL intact`() async throws {
        let network = MockNetworkClient()
        let seen = URLBox()
        given(network).request(.any).willProduce { request in
            seen.url = request.url
            return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let fetcher = HTTPFetcher(request: HTTPRequest(url: "https://acme.test/usage?org={{org}}"), network: network,
                                  zone: Zones.seoul, now: { Self.now })

        _ = try await fetcher.fetch(with: Credential(["org": "team & org"]))

        let items = URLComponents(url: try #require(seen.url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(items == [URLQueryItem(name: "org", value: "team & org")])
    }
}

private final class URLBox: @unchecked Sendable {
    var url: URL?
}
