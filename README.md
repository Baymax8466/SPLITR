# SPLITR

A responsive expense-sharing application with local browser storage and an optional Supabase account/cloud mode. The browser app uses the signed-in user's Supabase session and RLS-visible groups, trips, expenses, splits and settlements when the reviewed schema has been applied.

## Run locally

Requires Node.js 20.9 or newer. From this folder:

```sh
npm install
npm run dev
```

Open <http://localhost:3000>. If port 3000 is occupied, use `npm run dev -- --port 3001` and open <http://localhost:3001>.

## Supabase setup

Copy `.env.example` to `.env.local` and set `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` (the public anon key is accepted as a fallback). Never put a service-role key in a browser environment variable.

In Supabase Auth, configure the Site URL and allowed redirect URLs for local and production domains. Configure email confirmation/password recovery as desired. The app does not apply SQL migrations on startup.

Apply the migration files once, in this exact order, through the Supabase SQL Editor or a separately authenticated Supabase CLI:

1. `supabase/migrations/0001_initial.sql`
2. `supabase/migrations/0002_multi_user_trips_invites.sql`
3. `supabase/migrations/0003_accounts_and_secure_invites.sql`
4. `supabase/migrations/0004_cloud_transactions_and_profiles.sql`
5. `supabase/migrations/0005_financial_actor_authorization.sql`
6. `supabase/migrations/0006_profile_realtime.sql`
7. `supabase/migrations/0007_expense_tags.sql`

Review the scripts against the target database before applying. Run them on a clean/staging database first and verify Table Editor, RLS policies, RPC permissions and Realtime publication membership. Do not rerun a migration that has already succeeded. Do not apply the chain to existing tables without an explicit schema/data reconciliation plan.

The browser app supports email signup/login, persistent sessions, password recovery, secure group/trip invitation links, expense/split RPC writes, settlement recording and recipient confirmation, and RLS-filtered Realtime refreshes. Invitation acceptance requires an authenticated account. Group and trip membership cannot be added directly from the client; accounts join through invitations. A member with ledger history cannot be removed, so existing balances remain attributable.

Migration `0005` is a new additive hardening patch: cloud expense changes require the payer or a workspace admin, and only the payer can create a settlement that the recipient then confirms. Existing installations that already applied `0001`–`0004` must apply only `0005`, once, after review. It has not been run against the live project from this workspace.

Migration `0006` adds the existing `profiles` table to Supabase Realtime (when the publication exists) so a changed display name/avatar refreshes for shared members. It does not change profile RLS. Existing installations should review and apply `0005` then `0006`, once each; neither has been run here.

Migration `0007` adds an optional, bounded `tags` array to expenses and updates the authorized expense-save RPC to persist it. Existing rows receive an empty tag list. It is additive and should be applied after `0005` and `0006` on this already-migrated project.

## Existing local data

Existing browser data remains in localStorage and is backed up per account when a user signs in. The app offers a JSON backup download. Local participant names are not automatically imported into Supabase because a free-text name cannot safely identify a real account. A verified account-matching/import workflow remains necessary before historical local records can become shared cloud records. Keep the backup until a separate import has been checked.

## Verification

```sh
npx tsc --noEmit
npm run test
npm run lint
npm run build
```

Cloud workflows require the migrations to be applied and the Auth/Realtime project settings configured. Local unit tests do not verify remote RLS, multi-account collaboration, or cross-device Realtime behavior.

## PWA install and offline behavior

SPLITR is a web app that can be installed from supported browsers; it does not require a native Android or iOS build. The manifest provides SPLITR icons and standalone display settings. The production service worker caches only immutable same-origin `/_next/static/` assets. It never caches HTML, Supabase requests, authentication state, local financial records, or API responses. The page itself requires a network connection for fresh data and cloud synchronization.

On iPhone/iPad, open the deployed HTTPS site in Safari, tap Share, then **Add to Home Screen**. On Android Chrome or supported desktop browsers, open the site and choose **Install app** from the browser menu or address-bar install control when offered. Browser installation prompts vary by browser and device.

## Deploy to Vercel

1. Push this project to a private or public GitHub repository. `.env.local` is ignored by Git; keep it local and never commit credentials.
2. Import the repository into Vercel and use the default Next.js build settings (`npm run build`).
3. Add `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY` to Vercel for Production (and Preview only if the preview domain is allow-listed in Supabase). These are the only app variables required. Use the public publishable/anon key, never a service-role key.
4. Deploy and copy the assigned production HTTPS domain. In Supabase Authentication URL Configuration, set **Site URL** to that domain and add it to **Redirect URLs**. Keep `http://localhost:3000/**` there for local password reset flows if needed. Do not add a broad wildcard for unrelated domains.
5. Redeploy after changing Vercel environment variables. Verify login, signup email confirmation, password reset, group invitations, and Realtime with two authorized test accounts before inviting friends.

Vercel credentials are not stored in this project, so no remote deployment has been performed here. The app uses the current browser origin for password-reset redirects and invitation links; Vercel preview/custom domains must be added to Supabase's allowed Redirect URLs before those flows can complete.

## PWA verification

Run `npm run pwa:check` to validate manifest metadata, required icon dimensions, and the service worker's static-only cache rule.
