---
name: engageflow-ui-ux
description: Refine EngageFlow's Next.js SaaS interface while preserving its existing routes, server actions, API behavior, and automation safeguards.
---

# EngageFlow UI/UX

Use this skill for visual, usability, responsive-layout, or accessibility work in EngageFlow. It is not for changing automation rules, authentication, Supabase schema, API contracts, or Meta integration behavior.

## Product direction

EngageFlow is a calm, trustworthy Instagram-automation control plane. Favor an operations-first SaaS interface: a quiet workspace, clear hierarchy, deliberate indigo accents, readable status states, and purposeful empty states. Avoid decorative gradients, novelty effects, or generic "AI" visual tropes.

Keep the existing semantic token system in `src/app/globals.css`. Extend those tokens before introducing hard-coded colors or a parallel theme. Use the existing Lucide icon set; do not use emoji as UI icons.

## Working in this repository

- Read the relevant guide under `node_modules/next/dist/docs/` before editing Next.js code. Pages and layouts are Server Components by default; put state, event handlers, and browser APIs in focused Client Components only.
- Preserve current routes, `Link` destinations, form actions, button handlers, API calls, loading/error states, and disabled states. A visual redesign must not make a control look enabled when the underlying workflow is intentionally unavailable.
- Prefer semantic colors (`background`, `card`, `muted`, `primary`, `destructive`, `border`, `ring`) and the established Tailwind v4 utilities.
- Use `next/link` for in-app navigation. Do not replace working links with click handlers.

## Interface standards

- Make the primary action obvious, with one visual emphasis per decision area. Secondary actions should remain legible but quieter.
- Preserve visible `focus-visible` rings and native button/link semantics. Clickable controls need a pointer cursor and a clear hover/active state; disabled controls need an explanatory state where appropriate.
- Ensure cards, tables, forms, badges, alerts, and long account names reflow at 375px, 768px, 1024px, and 1440px. Never rely on color alone for a status.
- Use compact but generous spacing: page headers are distinct from content panels; tables preserve a usable horizontal-scroll fallback on small screens.
- Respect `prefers-reduced-motion`; decorative motion should be subtle and never communicate required state.

## Verification

After visual changes, run `npm run lint` and `npm run build` when the environment permits. Inspect every changed interactive surface for retained `href`, `action`, `onClick`, `type`, and `disabled` behavior. Report intentionally disabled controls rather than enabling unsupported product behavior.
