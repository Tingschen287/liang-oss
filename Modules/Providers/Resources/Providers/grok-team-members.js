// The team's weekly included usage: each member's share as the Members page
// receives it (Next.js server data, not a JSON API — read by its field names,
// so a page change shows as a parse failure, never a made-up share). The team
// figure is the members' mean; every seat has the same budget.
function read(response) {
    const text = typeof response.text === 'string' ? response.text : '';
    const shares = [...text.matchAll(/"includedPercentUsed":([0-9.]+)/g)].map(m => Number(m[1])).filter(Number.isFinite);
    if (!shares.length) return {error: {parseFailed: 'The Members page held no member usage'}};
    const mean = shares.reduce((a, b) => a + b, 0) / shares.length;
    const reset = text.match(/"includedUsageResetsAt":(\d+)/);
    const busiest = Math.max(...shares);
    const quota = {type: 'weekly', windowSeconds: 604800, percentRemaining: Math.max(0, Math.min(100, 100 - mean)),
                   resetText: shares.length + ' 人 · 最高 ' + Math.round(busiest) + '%'};
    if (reset) quota.resetsAt = Number(reset[1]) / 1000;
    return {quotas: [quota]};
}
