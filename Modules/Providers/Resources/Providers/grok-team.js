// The team's xAI bill this month (Management API, USD cents). Grok Build —
// the CLI — Chat and Imagine are all invoice lines; the team plan's credits
// cover them, so what was used is the lines' sum, not what is payable.
function read(response) {
    const object = x => x && typeof x === 'object' && !Array.isArray(x);
    const data = object(response.json) ? response.json : {};
    const cents = x => {
        const v = object(x) ? x.val : x;
        const n = typeof v === 'string' ? Number(v) : v;
        return typeof n === 'number' && Number.isFinite(n) ? n : null;
    };
    const dollars = c => (c / 100).toFixed(2);
    const invoice = object(data.invoice) ? data.invoice : null;
    if (!invoice || !object(invoice.coreInvoice)) return {error: {parseFailed: 'The team billing answered no invoice'}};
    const core = invoice.coreInvoice;
    const lines = Array.isArray(core.lines) ? core.lines : [];
    const used = lines.reduce((sum, line) => sum + (cents(line.amount) ?? 0), 0);
    const payable = cents(core.amountAfterVat) ?? 0;

    // What each product used: "Grok Build OAuth grok-4.7-build" → Build.
    const products = {};
    for (const line of lines) {
        const name = String(line.description || '').split(' ')[1] || 'Other';
        products[name] = (products[name] || 0) + (cents(line.amount) ?? 0);
    }
    const parts = Object.entries(products).filter(([, c]) => c >= 100).sort((a, b) => b[1] - a[1])
        .map(([name, c]) => name + ' $' + Math.round(c / 100));
    parts.push(payable > 0 ? '实付 $' + dollars(payable) : '套餐抵扣，实付 $0');

    const now = new Date();
    const quotas = [];
    const limit = cents(invoice.effectiveSpendingLimit);
    if (limit && limit > 0) {
        quotas.push({type: 'time', name: '本月', percentRemaining: Math.max(0, Math.min(100, (1 - payable / limit) * 100)),
                     resetsAt: Date.UTC(now.getUTCFullYear(), now.getUTCMonth() + 1, 1) / 1000});
    }
    quotas.push({type: 'model', name: '本月用量', left: {money: dollars(used), currency: 'USD'}, resetText: parts.join(' · ')});
    const balance = object(data.balance) ? cents(data.balance.total) : null;
    if (balance) quotas.push({type: 'model', name: '预付余额', left: {money: dollars(balance), currency: 'USD'}});
    return {quotas};
}
