import { readFileSync, readdirSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { join } from "node:path";

const apply = process.argv.includes("--apply");
const config = {};
for (const line of readFileSync(".env.prod", "utf8").split(/\r?\n/)) {
  const match = line.match(/^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
  if (match) config[match[1]] = match[2].replace(/^['"]|['"]$/g, "");
}

const database = new URL(config.DATABASE_SUPABASE_URL || config.DATABASE_URL);
const api = new URL(config.NEXT_PUBLIC_SUPABASE_URL || config.SUPABASE_URL);
const project = api.hostname.split(".")[0];
if (
  !["postgres:", "postgresql:"].includes(database.protocol) ||
  !(database.hostname === `db.${project}.supabase.co` ||
    (database.hostname.endsWith(".pooler.supabase.com") &&
      decodeURIComponent(database.username) === `postgres.${project}`))
) {
  throw new Error("Production API and database targets must match.");
}

const childEnv = {
  ...process.env,
  PGHOST: database.hostname,
  PGPORT: database.port || "5432",
  PGUSER: decodeURIComponent(database.username),
  PGPASSWORD: decodeURIComponent(database.password),
  PGDATABASE: decodeURIComponent(database.pathname.slice(1)) || "postgres",
  PGSSLMODE: "require",
  PGCONNECT_TIMEOUT: "15",
  PGAPPNAME: "qonsulin-production-bootstrap"
};
const psql = process.env.QONSULIN_PSQL_PATH || "psql.exe";
const migrationDir = join("supabase", "migrations");
const files = readdirSync(migrationDir).filter((name) => /^\d{14}_.*\.sql$/.test(name)).sort();
const expectedLast = "20261207000000_secure_cms_access.sql";
if (files.at(-1) !== expectedLast) {
  throw new Error("Review newer migrations before running this one-time bootstrap.");
}

const catalog = `
insert into public.consultation_packages
  (code, name, category, price, original_price, duration_days, letter_quota,
   description, badge, features, is_active, sort_order)
values
  ('member_free', 'Member Free', 'membership', 0, null, null, 3,
   'Keanggotaan gratis untuk membaca, menulis, dan berbalas surat anonim.',
   'Gratis', '["Baca Kolam Surat", "Balas surat komunitas", "Pilihan avatar"]'::jsonb, true, 1),
  ('member_premium', 'Member Premium', 'membership', 19000, null, 30, -1,
   'Keanggotaan 30 hari dengan kuota surat lebih luas dan seluruh template surat.',
   'Premium', '["Baca Kolam Surat", "Balas surat komunitas", "Seluruh template surat", "Pilihan avatar"]'::jsonb, true, 2);
`;

const cmsTables = [
  "admin_users", "blog_posts", "activities", "testimonials", "lead_magnets",
  "gallery_events", "gallery_media", "streaming_videos", "companions"
];
const preservedTables = [...cmsTables.map((name) => `public.${name}`), "auth.users"];
const snapshot = preservedTables.map((name) => `
insert into bootstrap_snapshot
select '${name}', count(*), md5(coalesce(string_agg(to_jsonb(snapshot_source_row)::text, '' order by id), ''))
from ${name} snapshot_source_row;
`).join("\n");
const verifySnapshot = preservedTables.map((name) => `
if (select (count(*), md5(coalesce(string_agg(to_jsonb(snapshot_source_row)::text, '' order by id), '')))
    from ${name} snapshot_source_row)
    is distinct from (select (snapshot.row_count, snapshot.fingerprint)
                      from bootstrap_snapshot snapshot where snapshot.table_name = '${name}') then
  raise exception 'Existing production data changed: ${name}';
end if;
`).join("\n");

const blocks = files.filter((name) => !name.includes("baseline_cms_local")).map((name) => {
  let source = readFileSync(join(migrationDir, name), "utf8");
  if (name === "20261106030000_packages_and_tiering.sql") {
    const marker = "-- Seed default initial packages";
    if (source.indexOf(marker) < 0) throw new Error("Package migration seed boundary changed.");
    source = source.slice(0, source.indexOf(marker)) + catalog;
  }
  if (name === "20261118000000_template_three_green_envelope.sql") {
    source = source.slice(0, source.indexOf("delete from public.letter_threads"));
  }
  return `\\echo MIGRATION=${name}\n${source}`;
});
const history = files.map((name) => {
  const version = name.slice(0, 14);
  const label = name.slice(15, -4);
  return `insert into supabase_migrations.schema_migrations (version, name, statements) values ('${version}', '${label}', array[]::text[]);`;
}).join("\n");

const sql = `
\\set ON_ERROR_STOP on
\\set VERBOSITY default
begin;
set local lock_timeout = '10s';
set local statement_timeout = '60s';
select pg_advisory_xact_lock(hashtext('qonsulin-production-bootstrap'));
do $$
begin
  if to_regclass('public.member_profiles') is not null
     or to_regclass('supabase_migrations.schema_migrations') is not null then
    raise exception 'Bootstrap requires the audited CMS-only production database.';
  end if;
  if not exists (select 1 from public.admin_users where is_active = true) then
    raise exception 'An existing active CMS administrator is required.';
  end if;
end;
$$;
lock table ${preservedTables.join(", ")} in share mode;
create temporary table bootstrap_snapshot (table_name text, row_count bigint, fingerprint text) on commit drop;
${snapshot}
${blocks.join("\n")}
update public.consultation_packages
set screening_quota = case membership_tier when 'premium' then 3 else 1 end
where category = 'membership';

insert into public.member_profiles (id, alias, role, avatar_config, accepted_terms_at)
select account.id, 'Teman_' || replace(account.id::text, '-', ''),
       case when exists (select 1 from public.admin_users admin
                        where lower(admin.email) = lower(account.email) and admin.is_active)
            then 'admin' else 'member' end,
       coalesce(account.raw_user_meta_data->'avatar_config', '{"mood":"smile","glasses":false,"bg":"sky"}'::jsonb),
       now()
from auth.users account
on conflict (id) do nothing;

create schema supabase_migrations;
create table supabase_migrations.schema_migrations (
  version text primary key,
  statements text[],
  name text
);
revoke all on schema supabase_migrations from public, anon, authenticated;
revoke all on table supabase_migrations.schema_migrations from public, anon, authenticated;
${history}

do $$
begin
  ${verifySnapshot}
  if (select count(*) from public.consultation_packages) <> 2
     or exists (select 1 from public.consultation_packages where category <> 'membership') then
    raise exception 'Only two membership packages may be bootstrapped.';
  end if;
  if (select count(*) from public.letter_templates where is_active) <> 3 then
    raise exception 'Exactly three active templates are required.';
  end if;
  if exists (select 1 from public.letters) or exists (select 1 from public.package_orders) then
    raise exception 'Bootstrap must not create letters or orders.';
  end if;
end;
$$;
\\echo DATA_PRESERVATION=passed
\\echo CATALOG=two_memberships_three_templates

savepoint bootstrap_validation;
${readFileSync(join("scripts", "verify-production-bootstrap.sql"), "utf8")}
rollback to savepoint bootstrap_validation;
notify pgrst, 'reload schema';
${apply ? "commit;" : "rollback;"}
\\echo RESULT=${apply ? "applied" : "dry_run_rolled_back"}
`;

console.log(`MODE=${apply ? "apply" : "dry_run"}`);
const result = spawnSync(psql, ["-X", "-qAt", "-v", "ON_ERROR_STOP=1"], {
  input: sql,
  env: childEnv,
  encoding: "utf8",
  timeout: 180000,
  maxBuffer: 4 * 1024 * 1024,
  windowsHide: true
});
for (const line of (result.stdout || "").split(/\r?\n/)) {
  if (/^(MIGRATION=|DATA_PRESERVATION=|CATALOG=|CHECK=|RESULT=)/.test(line)) console.log(line);
}
if (result.error || result.status !== 0) {
  const codes = [...(result.stderr || "").matchAll(/(?:ERROR|FATAL):\s+([A-Z0-9]{5})/g)].map((match) => match[1]);
  console.error(`BOOTSTRAP_FAILED=${codes.join(",") || "connection_or_command_error"}`);
  const details = (result.stderr || "").replaceAll(config.DATABASE_SUPABASE_URL || config.DATABASE_URL, "[redacted]")
    .replaceAll(database.password, "[redacted]").split(/\r?\n/)
    .filter((line) => /^(psql:|ERROR:|FATAL:|HINT:)/.test(line));
  for (const line of details.slice(0, 2)) console.error(`DIAGNOSTIC=${line.slice(0, 180)}`);
  process.exitCode = 1;
}
