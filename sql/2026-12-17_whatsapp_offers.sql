-- WhatsApp offers: one approved marketing message per campaign, only to customers who agreed to WhatsApp offers. Off until offer_mode is changed.
set local lock_timeout = '3s';
alter table wa.config add column offer_mode text not null default 'off' check (offer_mode in ('off','test','live'));
alter table wa.outbox add column campaign text, add column template text;
create unique index wa_outbox_offer_once on wa.outbox(campaign, phone) where event = 'offer' and campaign is not null;
alter table wa.outbox drop constraint outbox_event_check;
alter table wa.outbox add constraint outbox_event_check check (event = any (array['order_confirmed','order_packed','order_ready','order_on_the_way','order_arrived','auto_reply','stop_reply','staff_reply','ai_reply','reopen_chat','offer']));

-- Agreed, has not said no since, and has not replied STOP.
create function wa.may_offer(p_phone text) returns boolean
language sql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
  select exists (select 1 from growth.consent c where c.customer_key = p_phone and c.whatsapp and c.opted_out_at is null)
    and not exists (select 1 from wa.blocked b where b.phone = p_phone)
$$;
create function wa.first_name(p_phone text) returns text
language sql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
  select coalesce((select case when n = upper(n) then initcap(n) else n end from (
    select nullif(split_part(wa.clean(public.mfm_greeting_name(customer_name)), ' ', 1), '') n from public.mfm_orders
    where growth.phone_key(contact) = p_phone and merged_into is null and nullif(btrim(customer_name), '') is not null order by created_at desc limit 1) x), 'there')
$$;
-- p_text must be the approved wording, with {{1}} for the first name. Returns how many were queued; calling it again adds nobody twice.
-- Customers with a conversation waiting for staff are left out.
create function wa.queue_offer(p_campaign text, p_template text, p_text text) returns int
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare m text; n int;
begin
  select offer_mode into m from wa.config;
  if m = 'off' then raise exception 'Offers are switched off.'; end if;
  if coalesce(p_campaign,'') = '' or coalesce(p_template,'') = '' or p_text not like '%{{1}}%' then raise exception 'Campaign, template and text with {{1}} are needed.'; end if;
  if extract(hour from now() at time zone 'Africa/Nairobi') not between 8 and 19 then raise exception 'Offers go out between 8 am and 8 pm only.'; end if;
  insert into wa.outbox(event, phone, body, params, campaign, template)
  select 'offer', p.phone, replace(p_text, '{{1}}', p.nm), jsonb_build_array(p.nm), p_campaign, p_template
  from (select k.phone, wa.first_name(k.phone) nm from (
      select customer_key phone from growth.consent where m = 'live'
      union select test_phone from wa.config where m = 'test') k
    where k.phone ~ '^[0-9]{9,15}$' and (m = 'test' or wa.may_offer(k.phone))
      and not exists (select 1 from wa.answers a where a.phone = k.phone and wa.is_open(a))) p
  on conflict (campaign, phone) where event = 'offer' and campaign is not null do nothing;
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function wa.may_offer(text), wa.first_name(text), wa.queue_offer(text, text, text) from public, anon, authenticated;

create function pg_temp.swap(d text, a text, b text) returns text language plpgsql as $f$
begin
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'expected one match for: %', left(a, 80); end if;
  return replace(d, a, b);
end $f$;
do $patch$
declare d text;
begin
  d := pg_get_functiondef('wa.send_due(integer)'::regprocedure);
  d := pg_temp.swap(d, '      if r.event = ''reopen_chat'' then', '      if r.event = ''offer'' then      -- asked again at the moment of sending
        v_tpl := r.template; v_params := r.params;
        if c.offer_mode = ''live'' and not wa.may_offer(v_phone) then v_skip := coalesce(v_skip, ''has not agreed to offers''); end if;
      end if;
      if r.event = ''reopen_chat'' then');
  d := pg_temp.swap(d, 'v_mode := case ', 'v_mode := case when r.event = ''offer'' then c.offer_mode ');
  execute pg_temp.swap(d, 'r.event = ''reopen_chat'') and v_tpl is null', 'r.event in (''reopen_chat'',''offer'')) and v_tpl is null');
  d := pg_get_functiondef('wa.purge()'::regprocedure);
  execute pg_temp.swap(d, '''ai_reply'',''reopen_chat'')', '''ai_reply'',''reopen_chat'',''offer'')');
end $patch$;
drop function pg_temp.swap(text, text, text);
