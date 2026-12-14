-- "Suggest a reply" in the WhatsApp inbox. Off until wa.config.ai_enabled is true. Nothing here sends a message.
alter table wa.config add column ai_enabled boolean not null default false, add column ai_daily_limit integer not null default 100;
create table wa.ai_usage (id bigint generated always as identity primary key, at timestamptz not null default now(), staff text);
create index wa_ai_usage_at on wa.ai_usage (at);
alter table wa.ai_usage enable row level security;
revoke all on wa.ai_usage from public, anon, authenticated;

-- What the AI may see for one conversation: the words, a first name, and that phone's own recent orders. No phone number, address or prices paid.
create function public.mfm_wa_suggest_context(p_phone text) returns jsonb
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v_staff text := public.mfm_honey_require_staff(); c wa.config; v_last timestamptz;
begin
  select * into c from wa.config;
  if not c.ai_enabled then raise exception 'Suggestions are not switched on yet.' using errcode='P0001'; end if;
  select max(received_at) into v_last from wa.inbound where phone=p_phone;
  if v_last is null or v_last < now() - interval '24 hours' then
    raise exception 'More than 24 hours since their last message, so there is nothing to suggest.' using errcode='P0001'; end if;
  perform pg_advisory_xact_lock(hashtext('wa.ai_usage'));
  if (select count(*) from wa.ai_usage where at >= date_trunc('day', now() at time zone 'Africa/Nairobi') at time zone 'Africa/Nairobi') >= c.ai_daily_limit then
    raise exception 'Today''s limit for suggestions is used up. Please write this reply yourself.' using errcode='P0001'; end if;
  insert into wa.ai_usage(staff) values (v_staff);
  return jsonb_build_object(
    'name', (select split_part(btrim(customer_name),' ',1) from public.mfm_orders where growth.phone_key(contact)=p_phone and merged_into is null order by created_at desc limit 1),
    'messages', (select jsonb_agg(jsonb_build_object('dir',dir,'kind',kind,'txt',left(txt,1000)) order by at) from (
      select * from (
        select received_at at, 'in' dir, kind, body txt from wa.inbound where phone=p_phone
        union all
        select created_at, 'out', event, wa.message_text(event, body, params) from wa.outbox where phone=p_phone and status not in ('skipped','dry_run','failed')) u
      order by at desc limit 12) x),
    'orders', coalesce((select jsonb_agg(to_jsonb(y)) from (
      select order_number, status, items, created_at::date as ordered from public.mfm_orders
      where growth.phone_key(contact)=p_phone and merged_into is null order by created_at desc limit 3) y), '[]'::jsonb),
    'rates', coalesce((select jsonb_agg(jsonb_build_object('county',coalesce(county,'any other county'),'courier',courier,'kes',charge_kes) order by county)
      from public.mfm_delivery_rates where active and charge_kes > 0), '[]'::jsonb));
end $$;
revoke all on function public.mfm_wa_suggest_context(text) from public, anon;
grant execute on function public.mfm_wa_suggest_context(text) to authenticated;

-- The page shows the button only when suggestions are on; old usage rows go with the daily clean-up.
do $patch$
declare d text; n text;
begin
  d := pg_get_functiondef('public.mfm_wa_threads()'::regprocedure);
  n := replace(d, '''auto_mode'', (select mode from wa.config),', '''auto_mode'', (select mode from wa.config), ''ai'', (select ai_enabled from wa.config),');
  if n = d then raise exception 'patch 1 did not apply'; end if; execute n;
  d := pg_get_functiondef('wa.purge()'::regprocedure);
  n := replace(d, 'delete from wa.read_marks r', 'delete from wa.ai_usage where at < now() - interval ''90 days''; delete from wa.read_marks r');
  if n = d then raise exception 'patch 2 did not apply'; end if; execute n;
end $patch$;
