// This internal endpoint may change. Never invent missing windows or money.
function read(response, context) {
    const usage = response.json && response.json.usage;
    const failed = () => ({error:{parseFailed:"OpenCode Go usage could not be read"}});
    if (!usage || typeof usage !== "object" || Array.isArray(usage)) return failed();
    const quotas = [];
    for (const [key, name] of [["rolling", "滚动"], ["weekly", "本周"], ["monthly", "本月"]]) {
        const entry = usage[key];
        if (!entry || entry.status !== "ok") return failed();
        if (!["number", "string"].includes(typeof entry.percent)
            || (typeof entry.percent === "string" && !entry.percent.trim())) return failed();
        const used = Number(entry.percent);
        const reset = typeof entry.resetsAt === "string" ? Date.parse(entry.resetsAt) : NaN;
        if (!Number.isFinite(used) || used < 0 || used > 100 || !Number.isFinite(reset)) return failed();
        quotas.push({type:"time", name:name, percentRemaining:100-used, resetsAt:reset/1000});
    }
    return {quotas:quotas};
}
