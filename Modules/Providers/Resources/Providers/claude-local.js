// Claude's limits from what Claude Code keeps on this Mac — never a Claude API
// (see claude.json). Two copies, the newer wins for the session and the week:
//   file  ~/.claude.json's cachedUsageUtilization, written only when Claude
//         Code fetches its usage screen, so it can be days old;
//   live  liang-rate-limits.json, which the statusline writes from the
//         rate_limits Claude Code hands it with every render.
// The per-model weeks and extra usage are only in the cache. A window whose
// reset has passed has started over: it reads as full, not as it last was.
function read(response, context) {
    const files = response.json || {};
    const config = files.file || {};
    const live = files.live;
    const cache = config.cachedUsageUtilization || {};
    const usage = cache.utilization || {};
    const now = Date.now() / 1000;

    const epoch = iso => {
        const t = Date.parse(iso);
        return Number.isFinite(t) ? t / 1000 : null;
    };
    const cachedAt = typeof cache.fetchedAtMs === "number" ? cache.fetchedAtMs / 1000 : null;
    const liveAt = live && typeof live.capturedAtMs === "number" ? live.capturedAtMs / 1000 : null;
    const useLive = liveAt != null && (cachedAt == null || liveAt >= cachedAt);

    /// One window: what is left of it, or all of it once its reset has passed.
    const windowed = (type, name, used, resetsAt, seconds) => {
        if (typeof used !== "number") return null;
        const over = resetsAt != null && resetsAt <= now;
        return {type: type, name: name, percentRemaining: over ? 100 : Math.max(0, 100 - used),
                resetsAt: over ? null : resetsAt, resetText: over ? "已重置" : null, windowSeconds: seconds};
    };
    const fromLive = (type, key, seconds) => {
        const w = live[key] || {};
        return windowed(type, null, w.used_percentage, typeof w.resets_at === "number" ? w.resets_at : null, seconds);
    };
    const fromCache = (type, name, w, seconds) => w ? windowed(type, name, w.utilization, epoch(w.resets_at), seconds) : null;

    const hours5 = 5 * 3600, days7 = 7 * 86400;
    const quotas = useLive
        ? [fromLive("session", "five_hour", hours5), fromLive("weekly", "seven_day", days7)]
        : [fromCache("session", null, usage.five_hour, hours5), fromCache("weekly", null, usage.seven_day, days7)];
    quotas.push(fromCache("model", "sonnet", usage.seven_day_sonnet, days7),
                fromCache("model", "opus", usage.seven_day_opus, days7));
    const named = new Set(["sonnet", "opus"].filter((_, i) => quotas[2 + i]));
    for (const limit of usage.limits || []) {
        if (!limit || limit.kind !== "weekly_scoped") continue;
        const display = (((limit.scope || {}).model || {}).display_name || "").trim();
        const name = display.split(" ")[0].toLowerCase();
        if (!name || named.has(name)) continue;
        named.add(name);
        quotas.push(windowed("model", name, limit.percent, epoch(limit.resets_at), days7));
    }
    const kept = quotas.filter(q => q);
    if (kept.length === 0)
        return {error: {parseFailed: "Claude Code hasn't kept its limits on this Mac yet"}};

    const tiers = {default_claude_max_5x: "claudeMax", default_claude_max_20x: "claudeMax", default_claude_pro: "claudePro"};
    const tier = tiers[(config.oauthAccount || {}).organizationRateLimitTier];

    const result = {quotas: kept, asOf: useLive ? liveAt : cachedAt};
    if (tier) result.plan = tier;
    const cost = extraUsage(usage);
    if (cost) result.cost = cost;
    return result;
}

/// Money spent past the plan, when it is turned on — the newer `spend`, else `extra_usage`.
function extraUsage(usage) {
    const amount = (value, decimals) => typeof value === "number" ? (value / Math.pow(10, decimals)).toFixed(decimals) : null;
    const spend = usage.spend;
    if (spend && spend.enabled === true && spend.used) {
        const exp = typeof spend.used.exponent === "number" ? spend.used.exponent : 2;
        const used = amount(spend.used.amount_minor, exp);
        const limit = spend.limit ? amount(spend.limit.amount_minor, typeof spend.limit.exponent === "number" ? spend.limit.exponent : exp) : null;
        if (used != null) return limit != null ? {kind: "extraUsage", used: used, limit: limit} : {kind: "extraUsage", used: used};
    }
    const extra = usage.extra_usage;
    if (extra && extra.is_enabled === true) {
        const decimals = typeof extra.decimal_places === "number" ? extra.decimal_places : 2;
        const used = amount(extra.used_credits, decimals);
        const limit = amount(extra.monthly_limit, decimals);
        if (used != null) return limit != null ? {kind: "extraUsage", used: used, limit: limit} : {kind: "extraUsage", used: used};
    }
    return null;
}
