import DataSources
import Foundation
import Observation
import Quotas

/// *TODAY'S USAGE* — what one login used, day by day, read from its tool's
/// own logs on this Mac. Not a meter: nothing is left or judged, and the
/// monitor never refreshes it; it is read when the popover opens. The login
/// owns it, as `account.usageHistory` (CANONICAL §2.1); how the days are
/// extracted is its provider's `usageHistory`, run as a `UsageLog`.
@MainActor
@Observable
public final class UsageHistory {
    /// Today's and yesterday's usage, once read and when either holds any.
    public private(set) var report: DailyUsageReport?
    /// *DAILY USAGE — LAST 30 DAYS*: the thirty days ending today, oldest
    /// first, once read and when any of them holds usage.
    public private(set) var lastThirtyDays: Quotas.Days?
    /// *USAGE INSIGHTS*: the last year ending today, oldest first, once read
    /// and when any of them holds usage — the heatmap's range and the mix's.
    /// `nil` until `readYear()`, which only a shown year section asks for.
    public private(set) var lastYear: Quotas.Days?
    /// Today by the hour from midnight, oldest first, by model — empty until read.
    public private(set) var todayHours: [HourlyUsage] = []

    /// Whether a day's cost means anything; without it only tokens do.
    public var knowsCost: Bool { log.knowsCost }

    /// Why the last log read failed. A failed query is not an empty history.
    public var readError: String? { log.readError }

    /// Whether cost is worth a card: the last thirty days hold one
    /// (`Days.hasCost`), so an idle day or two keeps a priced login's Cost
    /// card, and a log that prices everything at zero never shows `$0.00`.
    public var hasCost: Bool { lastThirtyDays?.hasCost ?? false }

    /// The app this history counts, when it isn't the login's own tool —
    /// another app on this Mac that uses the same plan.
    public let label: String?
    /// Other apps on this Mac that use the same plan, each its own history:
    /// shown under its own name, never added to this one's days.
    public let otherApps: [UsageHistory]
    /// The other apps used today or yesterday — the ones with a card.
    public var usedOtherApps: [UsageHistory] { otherApps.filter { $0.report != nil } }
    /// Whether there is anything to show — this login's days or another app's.
    public var hasUsage: Bool { report != nil || !usedOtherApps.isEmpty }

    private let log: UsageLog
    private let ledger: DayLedger?

    /// - Parameter ledger: where closed days are kept; without one every
    ///   read goes to the logs.
    public init(log: UsageLog, ledger: DayLedger? = nil, label: String? = nil, otherApps: [UsageHistory] = []) {
        self.log = log
        self.ledger = ledger
        self.label = label
        self.otherApps = otherApps
    }

    /// A login's history as its definition says, with one history per other
    /// app — each its own log and, under `ledger("<login>/<label>")`, its own
    /// kept days.
    public convenience init(_ definition: UsageLog.Definition, login: String,
                            log makeLog: (UsageLog.Definition) -> UsageLog,
                            ledger: (String) -> DayLedger? = { _ in nil }) {
        self.init(log: makeLog(definition), ledger: ledger(login), otherApps: (definition.otherApps ?? []).map { app in
            UsageHistory(log: makeLog(app.definition), ledger: ledger("\(login)/\(app.label)"), label: app.label)
        })
    }

    /// One range of dates, every date present. Closed days come from the
    /// ledger; the logs are read only from the first day the ledger doesn't
    /// hold. A log that carries rows over from before it named a model is
    /// summed from its store every time instead: a file gone and back changes
    /// a day already closed, so no day of it is settled. Its store still keeps
    /// an unchanged file from being read again.
    public func days(in range: DateRange) async -> Quotas.Days {
        let knowsCost = log.knowsCost
        if let legacy = log.legacyFingerprint {
            // Only the old log's days can be settled. A rewritten snapshot can
            // add to, or move usage out of, any previously closed day.
            let page = ledger?.days(readAs: legacy) ?? [:]
            let archived = range.days(in: log.calendar).reduce(into: [Date: DailyUsageStat]()) { days, date in
                days[date] = page[DayLedger.name(of: date, calendar: log.calendar)]
            }
            return Quotas.Days(await log.days(in: range, legacyDays: archived), knowsCost: knowsCost)
        }
        guard let ledger, !log.carriesOverEarlierRead else {
            return Quotas.Days(await log.days(in: range), knowsCost: knowsCost)
        }
        let calendar = log.calendar
        let now = log.currentTime
        let kept = ledger.days(readAs: log.fingerprint)
        let dates = range.days(in: calendar)
        guard let firstMissing = dates.first(where: { day in
            !DayLedger.isClosed(day, at: now, calendar: calendar) || kept[DayLedger.name(of: day, calendar: calendar)] == nil
        }) else {
            return Quotas.Days(dates.compactMap { kept[DayLedger.name(of: $0, calendar: calendar)] }, knowsCost: knowsCost)
        }

        let read = await log.days(in: DateRange(first: firstMissing, last: range.last, calendar: calendar))
        let before = dates.prefix { $0 < firstMissing }.compactMap { kept[DayLedger.name(of: $0, calendar: calendar)] }
        // A failed query answers no rows. Keeping those days would store the
        // gap as a real empty day and show it as ordinary usage.
        if log.readError != nil {
            return Quotas.Days(Array(before), knowsCost: knowsCost)
        }
        var closed: [String: DailyUsageStat] = [:]
        for day in read where DayLedger.isClosed(day.date, at: now, calendar: calendar) {
            closed[DayLedger.name(of: day.date, calendar: calendar)] = day
        }
        ledger.keep(closed, readAs: log.fingerprint)

        return Quotas.Days(before + read, knowsCost: knowsCost)
    }

    /// Reads the logs again: today against yesterday first, for the cards,
    /// then the last thirty days, for the chart and whether cost is worth a
    /// card. The year is its own read (`readYear`), so a long history never
    /// holds these back. Closed days come from the ledger; a range with
    /// nothing in it is kept as none.
    public func read() async {
        for app in otherApps { await app.read() }
        let days = await days(in: .last(2, endingOn: log.currentTime, calendar: log.calendar))
        guard days.stats.count == 2 else { return }
        let report = DailyUsageReport(today: days.stats[1], previous: days.stats[0])
        self.report = log.hasUsage(on: report.today) || log.hasUsage(on: report.previous) ? report : nil

        let month = await self.days(in: .last(30, endingOn: log.currentTime, calendar: log.calendar))
        lastThirtyDays = month.stats.contains(where: log.hasUsage(on:)) ? month : nil
        todayHours = await log.hoursOfToday()
    }

    /// Imports log files kept elsewhere (a backup, another machine's copy) into
    /// this history's store. Grok applies import deltas to its v1 ledger;
    /// other histories invalidate their kept days after the import.
    public func importHistory(glob: String) async -> (read: Int, unchanged: Int)? {
        let result = await log.importHistory(glob: glob)
        if result != nil, log.legacyFingerprint == nil { ledger?.forget() }
        return result
    }

    /// Reads the last year, for the insights — asked for only while the
    /// *Last year* or *Model mix* section is shown, since a first read of a
    /// long history goes through every log of the year.
    public func readYear() async {
        let year = await days(in: .last(365, endingOn: log.currentTime, calendar: log.calendar))
        guard log.readError == nil else { return }
        lastYear = year.stats.contains(where: log.hasUsage(on:)) ? year : nil
    }
}
