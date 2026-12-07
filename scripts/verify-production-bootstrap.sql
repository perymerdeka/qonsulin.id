do $$
begin
  if (select count(*) from public.membership_policy_versions where effective_at > now()) <> 0 then
    raise exception 'No future-dated initial membership policy is expected.';
  end if;
  if not exists (
    select 1 from public.membership_policy_versions
    where tier = 'free' and letter_quota = 3 and screening_quota = 1 and effective_at <= now()
  ) or not exists (
    select 1 from public.membership_policy_versions
    where tier = 'premium' and letter_quota = -1 and screening_quota = 3 and effective_at <= now()
  ) then
    raise exception 'Initial membership policy does not match the catalog.';
  end if;
end;
$$;
\echo CHECK=membership_policy_matches_catalog

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
do $$
declare
  cms_table text;
  changed_rows bigint;
begin
  if public.is_cms_admin() then raise exception 'Ordinary members cannot be CMS admins.'; end if;
  if exists (select 1 from public.admin_users) then raise exception 'Admin directory exposed to members.'; end if;
  foreach cms_table in array array[
    'blog_posts', 'activities', 'testimonials', 'lead_magnets',
    'gallery_events', 'gallery_media', 'streaming_videos', 'companions'
  ] loop
    execute format('update public.%I set id = id', cms_table);
    get diagnostics changed_rows = row_count;
    if changed_rows <> 0 then raise exception 'CMS writes are exposed to members.'; end if;
  end loop;
end;
$$;
reset role;
\echo CHECK=member_cannot_modify_cms

select set_config('request.jwt.claims', jsonb_build_object('sub', account.id, 'role', 'authenticated')::text, true)
from auth.users account
where exists (select 1 from public.admin_users admin
              where lower(admin.email) = lower(account.email) and admin.is_active)
limit 1;
set local role authenticated;
do $$
begin
  if not public.is_cms_admin() then raise exception 'Existing administrator lost CMS access.'; end if;
end;
$$;
reset role;
\echo CHECK=existing_admin_access_preserved

insert into auth.users (id, email, raw_user_meta_data)
values ('00000000-0000-4000-8000-000000000002', 'bootstrap-check@invalid.example', '{"alias":"BootstrapCheck"}');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
do $$
declare
  entitlement jsonb;
begin
  entitlement := public.get_member_letter_quota(auth.uid());
  if entitlement->>'tier' <> 'free' or (entitlement->>'limit')::int <> 3
     or (entitlement->>'special_letter_limit')::int <> 1 then
    raise exception 'Free member quota enforcement does not match the catalog.';
  end if;
end;
$$;
reset role;
\echo CHECK=signup_profile_and_free_quota

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
update public.consultation_packages set letter_quota = 5, screening_quota = 2 where code = 'member_free';
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
do $$
declare
  entitlement jsonb;
begin
  entitlement := public.get_member_letter_quota(auth.uid());
  if (entitlement->>'limit')::int <> 5 or (entitlement->>'special_letter_limit')::int <> 2 then
    raise exception 'Admin quota changes do not reach the member RPC.';
  end if;
end;
$$;
reset role;
\echo CHECK=dynamic_quota_integration

set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
do $$
begin
  if public.is_cms_admin() then raise exception 'Anonymous access cannot be administrative.'; end if;
  if (select count(*) from public.consultation_packages where is_active) <> 2 then
    raise exception 'Anonymous package catalog is inaccessible.';
  end if;
  if (select count(*) from public.letter_templates where is_active) <> 3 then
    raise exception 'Anonymous template catalog is inaccessible.';
  end if;
end;
$$;
reset role;
\echo CHECK=public_catalog_access
