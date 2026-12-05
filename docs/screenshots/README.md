# Screenshots

Both the English and Chinese READMEs use the same three screenshots, rendered by the public Mac app with
`LIANG_RENDER_SYNTHETIC` and `LIANG_PROMO` enabled. The app draws its native views using the
sample rows in `Sources/LiangUI/Preview/SyntheticRows.swift`. The original mockups and social
preview are also listed below.

- Numbers, rings and the Claude card match the deterministic fake data used by
  `LIANG_RENDER_SYNTHETIC` / `SyntheticQuotaModel`.
- No local paths, credentials, team IDs or intranet hosts appear in the images.
- Provider marks come from `Sources/LiangUI/Resources/Logos/` (already in this tree).

| File | Use |
|---|---|
| `quota-rings.png` | Native horizontal floating strip with quota rings |
| `codex-detail.png` | Native Codex detail card with limits and hourly model usage |
| `usage-dashboard.png` | Native dashboard with usage history and model rankings |
| `capsule-light.png` | Floating capsule with personal source rings |
| `card-claude-light.png` | Claude detail card |
| `social-preview.png` | 1280×650 image for GitHub Social preview / Open Graph |
