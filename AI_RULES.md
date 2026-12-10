# AI_RULES.md

## Tech Stack

- **Framework**: Next.js 16 (App Router, React Server Components) with TypeScript
- **UI**: React 19 + Tailwind CSS v4 for all styling
- **Component primitives**: shadcn/ui components (button, card, input, label, badge, separator, toast) in `src/components/ui/`
- **Icons**: lucide-react
- **Styling utilities**: class-variance-authority (CVA), clsx, tailwind-merge, and the `cn` helper in `src/lib/utils.ts`
- **Auth & database**: Supabase (Google OAuth, Postgres, server-side service-role client)
- **Instagram/Meta integration**: Meta Graph API via Facebook Login for Business / Unified Login, encrypted System User tokens, webhook signature validation
- **Routing & API**: Next.js App Router file-based routes (`src/app/`) and Route Handlers (`route.ts`); no React Router
- **Testing**: Node.js built-in test runner (`node --test`) with experimental type stripping
- **Deployment**: Vercel

## Library Usage Rules

- **Next.js App Router**: Keep all pages, layouts, and API routes under `src/app/`. Use `layout.tsx`, `page.tsx`, and `route.ts` conventions. Do not add React Router or `react-router-dom`.
- **shadcn/ui**: Import prebuilt components from `@/components/ui/*`. Do not edit shadcn/ui files; create new components in `src/components/` if customization is needed.
- **Tailwind CSS**: Use Tailwind classes for all layout, spacing, colors, and design. Do not write custom CSS except `src/app/globals.css`.
- **lucide-react**: Use for all icons. Do not add other icon libraries.
- **Supabase**: Use `@supabase/ssr` for browser clients and `@supabase/supabase-js` for server-side clients. Service-role keys and tokens are server-only; never expose them to browser code.
- **class-variance-authority + tailwind-merge + clsx**: Use the `cn` utility in `src/lib/utils.ts` for conditional class merging. Use CVA for component variant APIs.
- **Meta/Instagram API**: All Meta API calls, token exchange/encryption, and webhook HMAC validation must happen on the server (Route Handlers or Server Actions). Never send tokens, secrets, or raw Meta credentials to the browser.
- **TypeScript**: All source files must be `.ts` or `.tsx`. Run `tsc --noEmit` before committing.
- **State management**: Use React Server Components, Server Actions, and URL/search params. Do not add Redux, Zustand, or similar client state libraries unless explicitly requested.
- **No new dependencies**: Do not install additional npm packages without an explicit user request. Prefer existing libraries in `package.json`.
