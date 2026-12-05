// The Grok Dashboard's usage status for the signed-in member (USD cents):
// the seat's weekly included usage, then what went beyond it this month.
function read(response) {
    const object = x => x && typeof x === 'object' && !Array.isArray(x);
    const data = object(response.json) ? response.json : null;
    if (!data) return {error: {parseFailed: 'Invalid usage status'}};
    const seconds = text => { const t = Date.parse(text || ''); return Number.isFinite(t) ? t / 1000 : null; };
    const quotas = [];
    const weekly = object(data.weeklyIncludedUsage) ? data.weeklyIncludedUsage : null;
    if (weekly && Number(weekly.budgetCents) > 0) {
        const used = Number(weekly.usedCents) || 0, budget = Number(weekly.budgetCents);
        quotas.push({type: 'weekly', windowSeconds: 604800, percentRemaining: Math.max(0, Math.min(100, (1 - used / budget) * 100)),
                     resetsAt: seconds(weekly.resetsAt)});
    }
    const monthly = object(data.monthlyUsage) ? data.monthlyUsage : null;
    if (monthly && Number(monthly.usedCents) > 0) {
        const limit = Number(monthly.limitCents);
        quotas.push(limit > 0
            ? {type: 'time', name: '本月超额', percentRemaining: Math.max(0, (1 - monthly.usedCents / limit) * 100), resetsAt: seconds(monthly.resetsAt)}
            : {type: 'model', name: '本月超额', left: {money: (monthly.usedCents / 100).toFixed(2), currency: 'USD'}, resetText: '超出每周包含用量的部分'});
    }
    if (!quotas.length) return {error: {parseFailed: 'Usage status held no weekly budget'}};
    return {quotas};
}
