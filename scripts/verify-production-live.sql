\set ON_ERROR_STOP on
begin;
set local statement_timeout = '20s';
savepoint verification;
insert into auth.users (id, email, raw_user_meta_data)
values ('00000000-0000-4000-8000-000000000002', 'bootstrap-check@invalid.example', '{"alias":"BootstrapCheck"}');
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
do $$
declare
  order_result jsonb;
begin
  order_result := public.create_package_order('member_premium');
  if order_result->>'status' <> 'pending' then
    raise exception 'Premium checkout is unavailable.';
  end if;
  if (public.create_package_order('psikolog_klinis'))->>'ok' <> 'false' then
    raise exception 'Legacy consultation checkout is still available.';
  end if;
end;
$$;
reset role;
\echo CHECK=manual_premium_checkout_only

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
do $$
declare
  order_id uuid;
  activation jsonb;
begin
  select id into order_id from public.package_orders
  where user_id = '00000000-0000-4000-8000-000000000002' and status = 'pending';
  activation := public.activate_package_order(order_id);
  if activation->>'ok' <> 'true' then raise exception 'Premium activation failed.'; end if;
end;
$$;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
do $$
declare
  entitlement jsonb;
  special jsonb;
  target_thread_id uuid;
begin
  entitlement := public.get_member_letter_quota(auth.uid());
  if entitlement->>'tier' <> 'premium' or (entitlement->>'limit')::int <> -1
     or (entitlement->>'special_letter_limit')::int <> 3 then
    raise exception 'Premium order does not unlock configured quota.';
  end if;
  special := public.send_special_letter('mentor', '', 'Isi surat khusus untuk pengujian rollback.', 'vintage_parchment');
  if special->>'ok' <> 'true' then raise exception 'Special letter submission failed.'; end if;
  target_thread_id := (special->>'thread_id')::uuid;
  if (public.send_special_letter('counselor', '', 'Surat kedua yang harus tertahan.', 'vintage_parchment'))->>'ok' <> 'false' then
    raise exception 'Open special-letter gate is bypassed.';
  end if;
  perform set_config('qonsulin.verify_thread', target_thread_id::text, true);
end;
$$;
reset role;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
set local role anon;
do $$
declare
  target_thread_id uuid := current_setting('qonsulin.verify_thread')::uuid;
begin
  if exists (select 1 from public.letter_threads where id = target_thread_id)
     or exists (select 1 from public.letters where thread_id = target_thread_id) then
    raise exception 'Special letter leaked to public feed.';
  end if;
end;
$$;
reset role;
\echo CHECK=premium_entitlement_and_private_special_letter
rollback to savepoint verification;
rollback;
\echo RESULT=production_checks_rolled_back
