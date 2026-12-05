import Quotas
import Foundation

/// A data source's failure, naming the step that failed — *Couldn't read your
/// key* · *Couldn't connect* · *Couldn't find the numbers* — because each sends
/// the person somewhere different. `reason` is today's `UsageError`, so
/// everything that already reads a `UsageError` keeps reading one.
///
/// Never carries a secret or a response body.
public struct DataSourceError: Error, Sendable, Equatable, LocalizedError {
    public enum Step: String, Sendable, Equatable {
        case lookup
        case fetch
        case mapping
    }

    public let step: Step
    public let reason: UsageError
    /// Safe diagnostic facts only; no URL, response body, credential or raw exception.
    public let httpStatus: Int?
    public let networkCode: Int?

    public init(_ step: Step, _ reason: UsageError, httpStatus: Int? = nil, networkCode: Int? = nil) {
        self.step = step
        self.reason = reason
        self.httpStatus = httpStatus
        self.networkCode = networkCode
    }

    /// Fixed, secret-free output for command-line probes.
    public var probeDescription: String {
        if let httpStatus { return "HTTP 状态码：\(httpStatus)" }
        if let networkCode { return "网络或 DNS 失败（代码 \(networkCode)）" }
        switch step {
        case .lookup:
            if case .authenticationRequired = reason { return "未配置" }
            return "凭据读取失败"
        case .mapping: return "解析失败"
        case .fetch:
            if case .rateLimited = reason { return "HTTP 状态码：429（等待窗口内）" }
            if case .timeout = reason { return "网络或 DNS 失败（超时）" }
            return "读取失败（取数阶段）"
        }
    }

    public var errorDescription: String? {
        reason.errorDescription
    }

    /// Wraps any error thrown inside a step, keeping a `UsageError` as it is.
    static func wrap(_ error: Error, as step: Step) -> DataSourceError {
        if let error = error as? DataSourceError { return error }
        if let reason = error as? UsageError { return DataSourceError(step, reason) }
        return DataSourceError(step, .executionFailed(error.localizedDescription))
    }
}
