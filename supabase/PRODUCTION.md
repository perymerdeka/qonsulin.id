# Production database

## Bootstrap completed December 7, 2026

The production database already contained the CMS and one Auth account.
It was upgraded without resetting the database or copying staging data.
The existing CMS tables, articles, companions, administrator, and Auth account
were preserved. An existing-account member profile was backfilled.

The one-time bootstrap lives in `scripts/bootstrap-production.mjs`. It reads
`.env.prod` in memory and never prints connection values. Its default mode is a
transactional dry run; `--apply` commits only after its checks pass. It refuses
to run against a different API/database project or a database that already has
member tables or migration history. Do not rerun it on this production database.

The bootstrap adopted the existing CMS baseline instead of replaying
`20261105050650_baseline_cms_local.sql`, which contains content inserts and
companion updates. It applied the subsequent schema migrations with these
deliberate adaptations:

- Seed only `member_free` and `member_premium`, not legacy consultation packages.
- Seed the three existing letter templates; do not import letters or orders.
- Skip obsolete template-four deletion on the initially empty letter tables.
- Keep the repository's immediate membership-policy behavior.
- Record all 14 migration versions, including the adopted CMS baseline, in
  `supabase_migrations.schema_migrations` so a future migration push does not
  replay the legacy content inserts. This history records reconciled state,
  not a verbatim replay of the baseline seed statements.

Initial catalog configuration:

| Package | Price | Duration | Public letters/month | Special letters/month |
| --- | --- | --- | --- | --- |
| Free | IDR 0 | No expiry | 3 | 1 |
| Premium | IDR 19,000 | 30 days | Unlimited | 3 |

The Premium price follows the existing repository default, without an invented
discount/original price. Admins can edit these settings. Special-letter quota
does not guarantee a professional response or include a consultation session.

## Security

`20261207000000_secure_cms_access.sql` replaces generic authenticated-write
policies on the eight content tables with an active-administrator check against
`admin_users` and `auth.users`. Public read policies remain unchanged. Member JWTs
cannot modify CMS content or list administrators; the existing administrator
retains access. The admin API continues to use its server-side service-role key.

The bootstrap runs SQL checks inside a savepoint, including a temporary signup
and quota edits. It rolls back that savepoint before committing the schema; no
test accounts, test letters, test orders, or test configuration persist.

## Subsequent releases

1. Keep `.env.prod` ignored and local. Never commit it or paste its contents.
2. Inspect remote migration history and take a database backup before applying
   future migrations. Do not use database reset on production.
3. Apply only reviewed pending migrations. Do not run `supabase/seed.sql`,
   `scripts/seed-avatar-showcase.mjs`, or live-content sync on production.
4. Confirm the production Worker uses the same Supabase project and server-side
   service-role key, then promote the application code to `main` separately.
5. Check signup, catalog reads, moderation, quotas, and admin CMS access after
   deployment. Database verification does not establish Worker deployment.

The staging database had a separately reported migration-history gap. Do not
assume production history reconciliation also repaired staging.
