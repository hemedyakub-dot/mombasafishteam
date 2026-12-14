-- WhatsApp inbox for staff (whatsapp.html). Shop database, project tcpqbrchpxpshmqprbkv.
-- Adds: message text (kept 30 days), staff replies from 0113 286 336, read marks.
-- Staff replies have their own switch, wa.config.reply_mode (off | test | live), which starts OFF.
-- Automatic order messages keep using wa.config.mode and are not changed here.

alter table wa.config add column reply_mode text not null default 'off' check (reply_mode in ('off','test','live'));
alter table wa.inbound add column body text, add column profile_name text;
alter table wa.outbox add column sent_by uuid, add column sent_by_name text, add column client_id uuid;
create unique index wa_outbox_client_id on wa.outbox (client_id) where client_id is not null;
create index wa_outbox_phone on wa.outbox (phone, created_at);
alter table wa.outbox drop constraint outbox_event_check;
alter table wa.outbox add constraint outbox_event_check
  check (event in ('order_confirmed','order_on_the_way','auto_reply','stop_reply','staff_reply'));
create table wa.read_marks (phone text primary key, read_at timestamptz not null, read_by text);
alter table wa.read_marks enable row level security;
revoke all on wa.read_marks from public, anon, authenticated;

-- Patch the two existing functions in place; stop if the expected text is not there.
do $patch$
declare d text; n text;
begin
  d := pg_get_functiondef('wa.send_due(integer)'::regprocedure);
  n := replace(d, 'r.event <> ''stop_reply''', 'r.event not in (''stop_reply'',''staff_reply'')');
  if n = d then raise exception 'patch 1 did not apply'; end if; d := n;
  n := replace(d, 'coalesce(c.mode = ''live'' or (c.mode = ''test'' and v_phone = c.test_phone), false)',
    'coalesce((case when r.event = ''staff_reply'' then c.reply_mode else c.mode end) = ''live'' or ((case when r.event = ''staff_reply'' then c.reply_mode else c.mode end) = ''test'' and v_phone = c.test_phone), false)');
  if n = d then raise exception 'patch 2 did not apply'; end if; d := n;
  n := replace(d, 'r.event in (''auto_reply'',''stop_reply'')', 'r.event in (''auto_reply'',''stop_reply'',''staff_reply'')');
  if n = d then raise exception 'patch 3 did not apply'; end if;
  execute n;

  d := pg_get_functiondef('public.wa_webhook(jsonb)'::regprocedure);
  n := replace(d, 'insert into wa.inbound(wamid, phone, kind, is_stop) values (m->>''id'', v_phone, m->>''type'', v_stop) on conflict do nothing;',
    'insert into wa.inbound(wamid, phone, kind, is_stop, body, profile_name) values (m->>''id'', v_phone, m->>''type'', v_stop,
        left(coalesce(m #>> ''{text,body}'', m #>> ''{button,text}'', m #>> ''{interactive,button_reply,title}'', m #>> ''{interactive,list_reply,title}'', m #>> array[m->>''type'',''caption'']), 4096),
        left(v #>> ''{contacts,0,profile,name}'', 100)) on conflict do nothing;');
  if n = d then raise exception 'patch 4 did not apply'; end if; d := n;
  n := replace(d, '''Asante! This MombasaFish number sends automatic updates only, and nobody reads replies here. Please message us on WhatsApp at 0787 668 888 and we will help you.''',
    'case when (select reply_mode from wa.config) = ''live''
            then ''Asante! MombasaFish has received your message and our team will reply here as soon as we can. If it is urgent, WhatsApp 0787 668 888.''
            else ''Asante! This MombasaFish number sends automatic updates only, and nobody reads replies here. Please message us on WhatsApp at 0787 668 888 and we will help you.'' end');
  if n = d then raise exception 'patch 5 did not apply'; end if;
  execute n;
end $patch$;

-- Words of a sent message, for showing to staff.
create function wa.message_text(p_event text, p_body text, p jsonb) returns text
language sql immutable set search_path to 'pg_catalog' as $$
  select case p_event
    when 'order_on_the_way' then format(E'Hello %s, your MombasaFish order %s is on its way.\n\nExpected arrival: %s', p->>0, p->>1, p->>2)
    when 'order_confirmed' then format(E'Hello %s, your MombasaFish order %s is confirmed.\n\nPayment received: KES %s', p->>0, p->>1, p->>2)
    else p_body end
$$;
revoke all on function wa.message_text(text, text, jsonb) from public, anon, authenticated;

-- Conversation list, newest first. Sign-in code required, like the other staff pages.
create function public.mfm_wa_threads() returns jsonb
language plpgsql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
begin
  perform public.mfm_honey_require_staff();
  return jsonb_build_object(
    'reply_mode', (select reply_mode from wa.config), 'auto_mode', (select mode from wa.config),
    'threads', coalesce((
      with m as (
        select phone, received_at at, 'in' dir, coalesce(body, '['||coalesce(kind,'message')||']') txt from wa.inbound
        union all
        select phone, created_at, 'out', wa.message_text(event, body, params) from wa.outbox
        where phone is not null and status not in ('skipped','dry_run')),
      t as (select phone, max(at) last_at, max(at) filter (where dir='in') last_in from m group by phone)
      select jsonb_agg(jsonb_build_object(
        'phone', t.phone, 'last_at', t.last_at, 'last_in', t.last_in,
        'last_dir', l.dir, 'last_text', left(l.txt, 120),
        'unread', (select count(*) from wa.inbound i where i.phone=t.phone and i.received_at > coalesce(r.read_at,'-infinity')),
        'name', coalesce(o.customer_name, (select profile_name from wa.inbound i where i.phone=t.phone and profile_name is not null order by received_at desc limit 1)),
        'order', o.order_number, 'order_status', o.status,
        'stopped', exists (select 1 from wa.blocked b where b.phone=t.phone)) order by t.last_at desc)
      from (select * from t order by last_at desc limit 300) t
      left join wa.read_marks r on r.phone = t.phone
      cross join lateral (select dir, txt from m where m.phone=t.phone order by at desc limit 1) l
      left join lateral (select customer_name, order_number, status from public.mfm_orders x
                         where growth.phone_key(x.contact)=t.phone and x.merged_into is null order by x.created_at desc limit 1) o on true
    ), '[]'::jsonb));
end $$;

create function public.mfm_wa_messages(p_phone text) returns jsonb
language plpgsql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
begin
  perform public.mfm_honey_require_staff();
  return jsonb_build_object(
    'messages', coalesce((select jsonb_agg(to_jsonb(x) order by x.at) from (
      select * from (
        select 'i'||wamid id, received_at at, 'in' dir, kind, body txt, null::text status, null::text who, null::text ord, null::text reason from wa.inbound where phone=p_phone
        union all
        select 'o'||id, created_at, 'out', event, wa.message_text(event, body, params), status, sent_by_name, order_number, case when status in ('failed','held','unknown') then reason end
        from wa.outbox where phone=p_phone and status not in ('skipped','dry_run')) u
      order by at desc limit 200) x), '[]'::jsonb),
    'orders', coalesce((select jsonb_agg(to_jsonb(y)) from (
      select order_number, status, items, destination, created_at from public.mfm_orders
      where growth.phone_key(contact)=p_phone and merged_into is null order by created_at desc limit 3) y), '[]'::jsonb));
end $$;

create function public.mfm_wa_mark_read(p_phone text, p_upto timestamptz) returns void
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v text := public.mfm_honey_require_staff();
begin
  if not exists (select 1 from wa.inbound where phone=p_phone) then return; end if;
  insert into wa.read_marks(phone, read_at, read_by) values (p_phone, least(p_upto, now()), v)
  on conflict (phone) do update set read_at = greatest(wa.read_marks.read_at, excluded.read_at), read_by = v;
end $$;

create function public.mfm_wa_unread() returns integer
language plpgsql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
begin
  perform public.mfm_honey_require_staff();
  return (select count(distinct i.phone) from wa.inbound i left join wa.read_marks r on r.phone=i.phone
          where i.received_at > coalesce(r.read_at,'-infinity'));
end $$;

-- Reply from 0113 286 336. WhatsApp only allows this within 24 hours of the customer's last message.
-- p_client_id makes a double tap or a retry send once.
create function public.mfm_wa_reply(p_phone text, p_text text, p_client_id uuid) returns jsonb
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v_staff text := public.mfm_honey_require_staff(); v_text text := btrim(coalesce(p_text,''), E' \n\r\t'); c wa.config; v_last timestamptz; v_id bigint;
begin
  if p_client_id is null then raise exception 'Reload the page and try again.' using errcode='P0001'; end if;
  if v_text = '' then raise exception 'Write a message first.' using errcode='P0001'; end if;
  if length(v_text) > 2000 then raise exception 'That message is too long. Keep it under 2,000 characters.' using errcode='P0001'; end if;
  select * into c from wa.config;
  if c.reply_mode = 'off' then raise exception 'Replies from this page are not switched on yet. Reply from 0787 668 888.' using errcode='P0001'; end if;
  if c.reply_mode = 'test' and p_phone is distinct from c.test_phone then raise exception 'Test mode: only the test phone can be replied to.' using errcode='P0001'; end if;
  select max(received_at) into v_last from wa.inbound where phone=p_phone;
  if v_last is null or v_last < now() - interval '24 hours' then
    raise exception 'More than 24 hours since their last message, so WhatsApp will not allow a reply here. Message them from 0787 668 888.' using errcode='P0001'; end if;
  if (select count(*) from wa.outbox where event='staff_reply' and phone=p_phone and created_at > now()-interval '1 minute') >= 10 then
    raise exception 'Too many messages in a minute. Wait a moment.' using errcode='P0001'; end if;
  insert into wa.outbox(event, phone, body, sent_by, sent_by_name, client_id) values ('staff_reply', p_phone, v_text, auth.uid(), v_staff, p_client_id)
  on conflict (client_id) where client_id is not null do nothing returning id into v_id;
  if v_id is not null then perform wa.tick(); end if;   -- send now instead of waiting for the next minute
  return jsonb_build_object('ok', true, 'duplicate', v_id is null);
end $$;

revoke all on function public.mfm_wa_threads(), public.mfm_wa_messages(text), public.mfm_wa_mark_read(text, timestamptz),
  public.mfm_wa_unread(), public.mfm_wa_reply(text, text, uuid) from public, anon;
grant execute on function public.mfm_wa_threads(), public.mfm_wa_messages(text), public.mfm_wa_mark_read(text, timestamptz),
  public.mfm_wa_unread(), public.mfm_wa_reply(text, text, uuid) to authenticated;

-- Conversations are deleted after 30 days. Automatic order messages keep their delivery record.
create function wa.purge() returns void language sql security definer set search_path to 'pg_catalog','pg_temp' as $$
  delete from wa.inbound where received_at < now() - interval '30 days';
  delete from wa.outbox where event in ('staff_reply','auto_reply','stop_reply') and created_at < now() - interval '30 days';
  delete from wa.read_marks r where not exists (select 1 from wa.inbound i where i.phone = r.phone);
$$;
revoke all on function wa.purge() from public, anon, authenticated;
select cron.schedule('mfm-wa-purge', '17 1 * * *', 'select wa.purge();');
