function read(response) {
    const failure = message => ({error: {parseFailed: message}});
    const object = x => x && typeof x === 'object' && !Array.isArray(x);
    const data = response.json;
    if (!object(data)) return failure('Failed to decode Kimi Code usages: no usages');

    const number = x => typeof x === 'number' ? x : (typeof x === 'string' && x.trim() !== '' ? Number(x) : NaN);
    const date = x => typeof x === 'string' ? Date.parse(x) : NaN;
    const sameReset = (a, b) => Math.abs(a - b) <= 1000;
    const only = matches => matches.length === 1 ? matches[0] : null;
    const count = detail => {
        if (!object(detail)) return null;
        const limit = number(detail.limit);
        if (!Number.isFinite(limit) || limit <= 0) return null;
        const used = number(detail.used);
        const remaining = Number.isFinite(used) && used >= 0 ? Math.max(0, limit - used) : number(detail.remaining);
        if (!Number.isFinite(remaining) || remaining < 0 || remaining > limit) return null;
        return {left: remaining / limit, reset: date(detail.resetTime)};
    };

    const summaries = object(data.usages) ? data.usages : {};
    const windows = [
        [summaries.limit_5h, {type: 'session', windowSeconds: 18000}],
        [summaries.limit_7d, {type: 'weekly', windowSeconds: 604800}],
        [summaries.limit_month_total, {type: 'time', name: '本月'}],
    ].map(([entry, fields]) => ({entry, fields, reset: date(entry?.reset_time)}));

    // The summary can report zero used even for an exhausted bucket. Match the
    // unlabelled usage by reset time, allowing the summary's whole-second precision.
    const usage = count(data.usage);
    const usageWindow = usage && only(windows.filter(window => sameReset(window.reset, usage.reset)));
    const fiveHourBuckets = (Array.isArray(data.limits) ? data.limits : [])
        .filter(bucket => bucket?.window?.timeUnit === 'TIME_UNIT_MINUTE' && number(bucket.window.duration) === 300)
        .map(bucket => count(bucket.detail)).filter(Boolean);
    const soleFiveHourBucket = only(fiveHourBuckets);

    const quotas = windows.map(window => {
        const {entry, fields, reset} = window;
        // A sole explicit bucket can fill in when either reset is unknown.
        const fallback = Number.isFinite(reset) && Number.isFinite(soleFiveHourBucket?.reset) ? null : soleFiveHourBucket;
        const session = fields.type === 'session'
            ? only(fiveHourBuckets.filter(bucket => sameReset(reset, bucket.reset))) ?? fallback
            : null;
        const bucket = session ?? (window === usageWindow ? usage : null);
        const used = number(entry?.used_ratio);
        const left = bucket?.left ?? (Number.isFinite(used) && used >= 0 ? Math.max(0, 1 - used) : NaN);
        if (!Number.isFinite(left)) return null;
        const q = Object.assign({percentRemaining: left * 100}, fields);
        const resetAt = Number.isFinite(bucket?.reset) ? bucket.reset : reset;
        if (Number.isFinite(resetAt)) q.resetsAt = resetAt / 1000;
        return q;
    }).filter(Boolean);
    if (!quotas.length) return failure(object(data.usages)
        ? 'Kimi Code usages held no window' : 'Failed to decode Kimi Code usages: no usages');
    const result = {quotas};
    if (object(data.membership) && typeof data.membership.level === 'string') result.plan = data.membership.level;
    return result;
}
