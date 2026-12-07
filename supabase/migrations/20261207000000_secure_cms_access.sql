create or replace function public.is_cms_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.admin_users admin
    join auth.users account on lower(account.email) = lower(admin.email)
    where account.id = auth.uid() and admin.is_active = true
  );
$$;

revoke all on function public.is_cms_admin() from public;
grant execute on function public.is_cms_admin() to anon, authenticated, service_role;

do $$
declare
  cms_table text;
  legacy_policy record;
begin
  foreach cms_table in array array[
    'blog_posts', 'activities', 'testimonials', 'lead_magnets',
    'gallery_events', 'gallery_media', 'streaming_videos', 'companions'
  ] loop
    execute format('alter table public.%I enable row level security', cms_table);
    for legacy_policy in
      select policyname from pg_policies
      where schemaname = 'public' and tablename = cms_table
        and cmd in ('ALL', 'INSERT', 'UPDATE', 'DELETE')
    loop
      execute format('drop policy %I on public.%I', legacy_policy.policyname, cms_table);
    end loop;
    execute format(
      'create policy "CMS administrators manage content" on public.%I for all to authenticated using (public.is_cms_admin()) with check (public.is_cms_admin())',
      cms_table
    );
  end loop;
end;
$$;

alter table public.admin_users enable row level security;
drop policy if exists "Admins can read admin users" on public.admin_users;
drop policy if exists "CMS administrators read admin users" on public.admin_users;
create policy "CMS administrators read admin users"
  on public.admin_users for select to authenticated
  using (public.is_cms_admin());
revoke insert, update, delete, truncate, references, trigger
  on public.admin_users from anon, authenticated;

notify pgrst, 'reload schema';
