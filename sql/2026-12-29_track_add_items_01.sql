-- track_add_items_01 (29 Dec 2026, asked by Hemed): while an order is awaiting payment, the customer can add
-- items from the mombasafish.com catalogue on their tracking link, and Dispatch can add them on Awaiting payment.
-- Prices for customers come from a copy of mombasafish.com/catalogue.html that the database refreshes every 5 minutes.
-- Old orders (before 25 Dec 2026) are included too (Hemed, 29 Dec: "make this feature available also for previous orders").

create schema if not exists mfm_internal;   -- helpers only; no app login can use this schema

-- 1. who added a line after the order was placed
alter table public.mfm_order_items add column if not exists added_via text;
comment on column public.mfm_order_items.added_via is
  'Line added after the order was placed: customer (on the tracking link) or dispatch (Awaiting payment). Null for the order''s own lines.';

-- 2. copy of the mombasafish.com catalogue
create table if not exists public.mfm_site_catalogue (
  name       text primary key,
  price_kes  integer not null check (price_kes > 0),
  unit       text not null check (unit in ('kg', 'pc')),
  cooler_kg  numeric,          -- data-box: an EPS cooler of this size
  weight_kg  numeric,          -- data-weight: kg in one pack or box
  batch_kg   numeric,          -- data-batch: sold only in whole batches (prawns: 2 kg)
  sort_order integer not null default 0,
  active     boolean not null default true,
  seen_at    timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
comment on table public.mfm_site_catalogue is
  'Copy of the cards on https://mombasafish.com/catalogue.html, refreshed every 5 minutes (cron mfm-site-catalogue). Customers adding items on their tracking link pay these prices.';
alter table public.mfm_site_catalogue enable row level security;

create table if not exists public.mfm_site_catalogue_sync (
  id            integer primary key default 1 check (id = 1),
  request_id    bigint,
  requested_at  timestamptz,
  last_ok_at    timestamptz,
  last_count    integer,
  last_error    text,
  last_error_at timestamptz
);
alter table public.mfm_site_catalogue_sync enable row level security;
insert into public.mfm_site_catalogue_sync(id) values (1) on conflict (id) do nothing;

-- 3. the switch (owner turns it on or off on Dispatch, Awaiting payment)
insert into public.app_settings(key, value, note)
values ('track_add_items', 'on', 'on/off: customers can add catalogue items on their tracking link while the order awaits payment (Hemed, 29 Dec 2026).')
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------------------------
create or replace function mfm_internal.html_unescape(t text)
returns text language sql immutable set search_path = pg_catalog as $$
  select replace(replace(replace(replace(replace(replace(replace(coalesce(t, ''),
           '&quot;', '"'), '&#39;', ''''), '&#x27;', ''''), '&lt;', '<'), '&gt;', '>'), '&nbsp;', ' '), '&amp;', '&')
$$;

-- the cards of catalogue.html, read the same way as Dispatch reads them (.card[data-name][data-price])
create or replace function mfm_internal.site_catalogue_parse(p_html text)
returns table(name text, price_kes integer, unit text, cooler_kg numeric, weight_kg numeric, batch_kg numeric, sort_order integer)
language plpgsql immutable set search_path = pg_catalog as $$
declare t text; n int := 0; v_name text; v_price numeric; v_seen text[] := '{}';
begin
  for t in select m[1] from regexp_matches(coalesce(p_html, ''), '(<[A-Za-z][A-Za-z0-9]*(?:\s[^>]*)?\sdata-name="[^"]*"[^>]*>)', 'g') as m loop
    if t !~ '\sclass="(?:[^"]*\s)?card(?:\s[^"]*)?"' then continue; end if;
    v_name := btrim(mfm_internal.html_unescape((regexp_match(t, '\sdata-name="([^"]*)"'))[1]));
    v_price := round(nullif((regexp_match(t, '\sdata-price="([0-9]+(?:\.[0-9]+)?)"'))[1], '')::numeric);
    if v_name = '' or length(v_name) > 120 or v_name ~ '[;|\r\n]' or v_price is null or v_price <= 0 or v_price > 200000 then continue; end if;
    if v_name = any(v_seen) then continue; end if;
    v_seen := v_seen || v_name;
    n := n + 1;
    name := v_name;
    price_kes := v_price::int;
    unit := case when (regexp_match(t, '\sdata-unit="([^"]*)"'))[1] = 'kg' then 'kg' else 'pc' end;
    cooler_kg := nullif((regexp_match(t, '\sdata-box="([0-9]+(?:\.[0-9]+)?)"'))[1], '')::numeric;
    weight_kg := nullif(nullif((regexp_match(t, '\sdata-weight="([0-9]+(?:\.[0-9]+)?)"'))[1], '')::numeric, 0);
    batch_kg := nullif(nullif((regexp_match(t, '\sdata-batch="([0-9]+(?:\.[0-9]+)?)"'))[1], '')::numeric, 0);
    sort_order := n;
    return next;
  end loop;
end $$;

-- every 5 minutes: read the page asked for last time, then ask again
create or replace function mfm_internal.site_catalogue_tick()
returns text language plpgsql security definer set search_path = public, pg_temp as $$
declare s public.mfm_site_catalogue_sync%rowtype; r record; n int; v_id bigint; v_msg text := '';
begin
  select * into s from public.mfm_site_catalogue_sync where id = 1 for update;
  if not found then
    insert into public.mfm_site_catalogue_sync(id) values (1) returning * into s;
  end if;
  if s.request_id is not null then
    select status_code, content, error_msg, timed_out into r from net._http_response where id = s.request_id;
    if found then
      if r.status_code = 200 and r.content is not null then
        select count(*) into n from mfm_internal.site_catalogue_parse(r.content);
        if n >= 10 then
          insert into public.mfm_site_catalogue as c (name, price_kes, unit, cooler_kg, weight_kg, batch_kg, sort_order, active, seen_at, updated_at)
          select p.name, p.price_kes, p.unit, p.cooler_kg, p.weight_kg, p.batch_kg, p.sort_order, true, now(), now()
            from mfm_internal.site_catalogue_parse(r.content) p
          on conflict (name) do update set
            price_kes = excluded.price_kes, unit = excluded.unit, cooler_kg = excluded.cooler_kg,
            weight_kg = excluded.weight_kg, batch_kg = excluded.batch_kg, sort_order = excluded.sort_order,
            active = true, seen_at = now(),
            updated_at = case when (c.price_kes, c.unit, c.cooler_kg, c.weight_kg, c.batch_kg, c.active)
                                   is distinct from (excluded.price_kes, excluded.unit, excluded.cooler_kg, excluded.weight_kg, excluded.batch_kg, true)
                              then now() else c.updated_at end;
          update public.mfm_site_catalogue set active = false, updated_at = now() where active and seen_at < now();
          update public.mfm_site_catalogue_sync set last_ok_at = now(), last_count = n, last_error = null, last_error_at = null where id = 1;
          v_msg := n || ' items';
        else
          update public.mfm_site_catalogue_sync set last_error = 'only ' || n || ' items found on the page', last_error_at = now() where id = 1;
          v_msg := 'only ' || n || ' items';
        end if;
      else
        update public.mfm_site_catalogue_sync
           set last_error = 'HTTP ' || coalesce(r.status_code::text, '?') || coalesce(' ' || r.error_msg, '') || case when r.timed_out then ' (timed out)' else '' end,
               last_error_at = now()
         where id = 1;
        v_msg := 'page error';
      end if;
      update public.mfm_site_catalogue_sync set request_id = null where id = 1;
    elsif s.requested_at > now() - interval '20 minutes' then
      return 'waiting for the page';
    end if;
  end if;
  v_id := net.http_get(url := 'https://mombasafish.com/catalogue.html?sync=' || extract(epoch from now())::bigint, timeout_milliseconds := 15000);
  update public.mfm_site_catalogue_sync set request_id = v_id, requested_at = now() where id = 1;
  return v_msg || case when v_msg = '' then '' else ' · ' end || 'asked again';
exception when others then
  return 'catalogue tick error: ' || left(sqlerrm, 200);
end $$;

-- order + tracking code, with the same attempt limit as track_order. Not found: null (the failed attempt is kept).
create or replace function mfm_internal.track_find(p_order text, p_code text, p_lock boolean)
returns public.mfm_orders language plpgsql security definer set search_path = public, pg_temp as $$
declare v_ip text := public.mfm_client_ip(); v_fails int; o public.mfm_orders%rowtype;
begin
  if length(coalesce(p_order, '')) = 0 or length(coalesce(p_code, '')) = 0 then
    raise exception 'Order number and tracking code are both required' using errcode = 'P0001';
  end if;
  select count(*) into v_fails from public.mfm_track_attempts
   where ip = v_ip and not ok and attempted_at > now() - interval '15 minutes';
  if v_fails >= 10 then
    raise exception 'Too many tracking attempts. Please wait 15 minutes, or message us on WhatsApp 0113 286 336 and we will look it up for you.'
      using errcode = 'P0001';
  end if;
  if p_lock then
    select * into o from public.mfm_orders x
     where public.mfm_norm(x.order_number) = public.mfm_norm(p_order) and public.mfm_norm(x.tracking_code) = public.mfm_norm(p_code)
     limit 1 for update;
  else
    select * into o from public.mfm_orders x
     where public.mfm_norm(x.order_number) = public.mfm_norm(p_order) and public.mfm_norm(x.tracking_code) = public.mfm_norm(p_code)
     limit 1;
  end if;
  if not found then
    insert into public.mfm_track_attempts(ip, ok) values (v_ip, false);
    perform pg_sleep(0.4);
    return null;
  end if;
  return o;
end $$;

-- the items total as Dispatch shows it: the lines when every line has a price, else "Items total" in the order text
create or replace function mfm_internal.items_total_now(p_order text, p_items text)
returns numeric language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(public.mfm_items_total(p_order), public.mfm_items_total_kes(p_items))
$$;

-- why a customer cannot add items to this order now (null = they can)
create or replace function mfm_internal.track_add_block(o public.mfm_orders)
returns text language plpgsql stable security definer set search_path = public, pg_temp as $$
begin
  if o.order_number is null or o.stage = -1 then return 'closed'; end if;
  if coalesce(o.payment_status, 'pending') <> 'pending' or o.status in ('Prepaid', 'Paid')
     or exists (select 1 from public.mfm_order_payments p where p.order_number = o.order_number and p.voided_at is null) then return 'paid'; end if;
  if o.stage is distinct from 1 or o.status is distinct from 'Pending Payment' then return 'closed'; end if;
  if exists (select 1 from public.mfm_checkpoints c where c.retail_order_id = o.id and c.voided_at is null and c.checked_out_at is not null) then return 'closed'; end if;
  if coalesce((select value from public.app_settings where key = 'track_add_items'), 'on') <> 'on' then return 'off'; end if;
  if not exists (select 1 from public.mfm_order_items i where i.order_number = o.order_number) then return 'no_lines'; end if;
  if mfm_internal.items_total_now(o.order_number, o.items) is null then return 'no_total'; end if;
  if not exists (select 1 from public.mfm_site_catalogue_sync s where s.last_ok_at > now() - interval '3 days') then return 'catalogue'; end if;
  return null;
end $$;

create or replace function mfm_internal.track_block_msg(p_why text)
returns text language sql immutable set search_path = pg_catalog as $$
  select case p_why
    when 'paid'   then 'This order is already paid, so it can no longer be changed here. Message us on WhatsApp 0113 286 336 to add more.'
    when 'closed' then 'This order can no longer be changed here. Message us on WhatsApp 0113 286 336.'
    when 'old'    then 'This order can no longer be changed here. Message us on WhatsApp 0113 286 336.'
    when 'off'    then 'Adding items here is switched off right now. Message us on WhatsApp 0113 286 336 and we will add them for you.'
    else 'Items cannot be added to this order here. Message us on WhatsApp 0113 286 336 and we will add them for you.'
  end
$$;

-- add one catalogue line to an order: line, order text and items total, event
create or replace function mfm_internal.order_add_line(p_order text, p_name text, p_unit text, p_qty numeric, p_unit_price integer,
  p_via text, p_source text, p_actor_uid uuid, p_actor_name text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.mfm_orders%rowtype; v_qty text; v_total numeric; v_line text; v_items text; v_pos int;
  v_before numeric; v_after numeric; v_id bigint; v_sort int;
begin
  if p_via not in ('customer', 'dispatch') then raise exception 'Unknown way of adding.' using errcode = 'P0001'; end if;
  select * into o from public.mfm_orders where order_number = p_order for update;
  if not found then raise exception 'Order % not found. Refresh and try again.', p_order using errcode = 'P0001'; end if;

  v_qty := trim_scale(p_qty)::text;
  v_total := round(p_qty * p_unit_price);
  v_line := p_name || ' — ' || v_qty || ' ' || p_unit || ' — KES ' || to_char(v_total, 'FM999,999,990');
  v_before := mfm_internal.items_total_now(o.order_number, o.items);
  v_after := case when v_before is not null then v_before + v_total end;

  if exists (select 1 from public.mfm_order_items where order_number = o.order_number) then
    select coalesce(max(sort_order), -1) + 1 into v_sort from public.mfm_order_items where order_number = o.order_number;
    insert into public.mfm_order_items(order_number, item_name, qty, unit_price, state, sort_order, added_at, added_via)
    values (o.order_number, v_line, v_qty, p_unit_price, 0, least(v_sort, 32000)::smallint, now(), p_via)
    returning id into v_id;
  end if;

  -- the order text: the new line goes before "| Items total", like the website writes it
  v_items := coalesce(o.items, '');
  v_pos := position(' | Items total: KES' in v_items);
  if v_pos > 0 then
    v_items := left(v_items, v_pos - 1) || '; ' || v_line || substr(v_items, v_pos);
  elsif btrim(v_items) = '' then
    v_items := v_line;
  else
    v_items := v_items || ' | Added: ' || v_line;
  end if;
  if v_after is not null and v_items ~ 'Items total: KES [0-9,]+' then
    v_items := regexp_replace(v_items, 'Items total: KES [0-9,]+', 'Items total: KES ' || to_char(v_after, 'FM999,999,990'));
  end if;
  update public.mfm_orders set items = v_items where order_number = o.order_number;

  insert into public.mfm_order_events(order_number, event_type, from_value, to_value, actor_uid, actor_name, source, detail)
  values (o.order_number, 'item_added', null, v_line, p_actor_uid, p_actor_name, p_source,
    jsonb_build_object('item_id', v_id, 'name', p_name, 'qty', p_qty, 'unit', p_unit, 'unit_price', p_unit_price,
      'line_kes', v_total, 'via', p_via, 'awaiting_payment', o.status = 'Pending Payment',
      'items_total_before', v_before, 'items_total_after', v_after));

  return jsonb_build_object('order', o.order_number, 'item_id', v_id, 'line', v_line, 'line_kes', v_total,
    'items_total_before', v_before, 'items_total', v_after);
end $$;

-- take an added line off again: line (kept in full in the event), order text and items total
create or replace function mfm_internal.order_remove_line(p_item bigint, p_source text, p_actor_uid uuid, p_actor_name text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare it public.mfm_order_items%rowtype; o public.mfm_orders%rowtype; v_ev bigint; v_items text; v_parts text[]; v_list text[];
  v_kes numeric; v_before numeric; v_after numeric; v_done boolean := false; i int;
begin
  select * into it from public.mfm_order_items where id = p_item for update;
  if not found then raise exception 'That item is no longer on the order. Refresh and try again.' using errcode = 'P0001'; end if;
  select * into o from public.mfm_orders where order_number = it.order_number for update;

  v_kes := coalesce(it.line_kes, nullif(replace((regexp_match(it.item_name, 'KES\s*([0-9][0-9,]*)', 'i'))[1], ',', ''), '')::numeric);
  v_before := mfm_internal.items_total_now(o.order_number, o.items);
  v_after := case when v_before is not null and v_kes is not null then v_before - v_kes end;
  select e.id into v_ev from public.mfm_order_events e
   where e.event_type = 'item_added' and e.order_number = it.order_number and e.detail->>'item_id' = it.id::text
   order by e.id desc limit 1;

  delete from public.mfm_order_items where id = it.id;   -- the full row is kept in the item_add_undone event below

  -- the order text: take out the last copy of this exact line ("a; b; LINE | Items total…" or "… | Added: LINE")
  v_items := coalesce(o.items, '');
  if v_items <> '' then
    v_parts := string_to_array(v_items, ' | ');
    v_list := string_to_array(v_parts[1], '; ');
    if array_length(v_list, 1) > 1 then
      for i in reverse array_length(v_list, 1)..2 loop
        if v_list[i] = it.item_name then v_list := v_list[1:i - 1] || v_list[i + 1:]; v_done := true; exit; end if;
      end loop;
    end if;
    if v_done then
      v_parts[1] := array_to_string(v_list, '; ');
    elsif array_length(v_parts, 1) > 1 then
      for i in reverse array_length(v_parts, 1)..2 loop
        if v_parts[i] = 'Added: ' || it.item_name then v_parts := v_parts[1:i - 1] || v_parts[i + 1:]; v_done := true; exit; end if;
      end loop;
    end if;
    if v_done then
      v_items := array_to_string(v_parts, ' | ');
    elsif v_items = it.item_name then
      v_items := '';
    end if;
  end if;
  if v_after is not null and v_items ~ 'Items total: KES [0-9,]+' then
    v_items := regexp_replace(v_items, 'Items total: KES [0-9,]+', 'Items total: KES ' || to_char(v_after, 'FM999,999,990'));
  end if;
  update public.mfm_orders set items = v_items where order_number = o.order_number;

  insert into public.mfm_order_events(order_number, event_type, from_value, to_value, actor_uid, actor_name, source, detail)
  values (o.order_number, 'item_add_undone', it.item_name, null, p_actor_uid, p_actor_name, p_source,
    jsonb_build_object('item_id', it.id, 'undoes_event', v_ev, 'row', to_jsonb(it), 'via', it.added_via,
      'line_kes', v_kes, 'items_total_before', v_before, 'items_total_after', v_after, 'text_updated', v_done or v_items = ''));

  return jsonb_build_object('order', o.order_number, 'removed', it.item_name, 'line_kes', v_kes, 'items_total', v_after);
end $$;

-- e-mail to the owner when a customer changes the order on the tracking link (one e-mail per order while it waits to be sent)
create or replace function mfm_internal.notify_customer_items(p_order text)
returns void language plpgsql security definer set search_path = public, pg_temp as $$
declare v_to text[]; o public.mfm_orders%rowtype; v_out public.notify_outbox%rowtype; v_since timestamptz;
  v_lines text; v_html text; v_total numeric; v_first text; v_subj text; v_body text; v_bhtml text; v_track text;
begin
  select array_agg(address) into v_to from public.notify_recipients where active and new_order and channel = 'email';
  if v_to is null or array_length(v_to, 1) is null then return; end if;
  select * into o from public.mfm_orders where order_number = p_order;
  select * into v_out from public.notify_outbox
   where order_number = p_order and event_type = 'customer_items' and status = 'queued'
   order by id desc limit 1 for update;
  if found then v_since := v_out.queued_at; else v_since := now(); end if;

  select string_agg(to_char(e.occurred_at at time zone 'Africa/Nairobi', 'HH24:MI') || '  '
           || case when e.event_type = 'item_added' then '+ ' || e.to_value else '- removed: ' || e.from_value end, E'\n' order by e.id),
         string_agg('<li>' || to_char(e.occurred_at at time zone 'Africa/Nairobi', 'HH24:MI') || ' &middot; '
           || case when e.event_type = 'item_added' then '<b>+</b> ' || replace(replace(replace(e.to_value, '&', '&amp;'), '<', '&lt;'), '>', '&gt;')
                   else 'removed: ' || replace(replace(replace(e.from_value, '&', '&amp;'), '<', '&lt;'), '>', '&gt;') end || '</li>', '' order by e.id)
    into v_lines, v_html
    from public.mfm_order_events e
   where e.order_number = p_order and e.source = 'tracking' and e.event_type in ('item_added', 'item_add_undone') and e.occurred_at >= v_since;
  if v_lines is null then return; end if;

  v_total := mfm_internal.items_total_now(o.order_number, o.items);
  v_first := nullif(split_part(btrim(coalesce(o.customer_name, '')), ' ', 1), '');
  v_track := format('https://mombasafishteam.netlify.app/?order=%s&code=%s', replace(o.order_number, ' ', '%20'), o.tracking_code);
  v_subj := format('%s - %s changed the order on the tracking link', o.order_number, coalesce(v_first, 'the customer'));
  v_body := format(E'%s - the customer changed the order on the tracking link (still awaiting payment)\n\nCustomer: %s, %s\n\n%s\n\nItems total now: %s\n\nCheck the cooler box and delivery, then send the payment message from Dispatch (Awaiting payment).\nDispatch: https://mombasafishteam.netlify.app/staff.html\nTrack: %s\n',
    o.order_number, coalesce(o.customer_name, '-'), coalesce(o.contact, '-'), v_lines,
    coalesce('KES ' || to_char(v_total, 'FM999,999,990'), 'unknown'), v_track);
  v_bhtml := format('<div style="font-family:system-ui,sans-serif;max-width:600px"><h2 style="margin:0 0 4px">%s changed on the tracking link</h2>'
    || '<p style="color:#555;margin:0 0 12px">%s &middot; %s &middot; still awaiting payment</p><ul style="font-size:14px;padding-left:18px">%s</ul>'
    || '<p style="font-size:15px"><b>Items total now: %s</b></p>'
    || '<p style="background:#fff3cd;padding:10px;border-radius:6px;font-size:14px">Check the cooler box and delivery, then send the payment message from Dispatch (Awaiting payment).</p>'
    || '<p style="font-size:14px"><a href="https://mombasafishteam.netlify.app/staff.html">Open Dispatch</a> &middot; <a href="%s">Tracking page</a></p></div>',
    o.order_number, replace(replace(replace(coalesce(o.customer_name, '-'), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'),
    replace(replace(replace(coalesce(o.contact, '-'), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), v_html,
    coalesce('KES ' || to_char(v_total, 'FM999,999,990'), 'unknown'), v_track);

  if v_out.id is not null then
    update public.notify_outbox set subject = v_subj, body_text = v_body, body_html = v_bhtml, recipients = v_to where id = v_out.id;
  else
    insert into public.notify_outbox(channel, recipients, subject, body_text, body_html, event_type, order_number)
    values ('email', v_to, v_subj, v_body, v_bhtml, 'customer_items', p_order);
  end if;
exception when others then
  null;   -- never block the customer because the e-mail failed
end $$;

-- ---------------------------------------------------------------------------------------------
-- For the tracking link (no login): order number + tracking code are the proof, as on track_order.

create or replace function public.mfm_track_catalogue(p_order text, p_code text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.mfm_orders%rowtype; v_why text;
begin
  o := mfm_internal.track_find(p_order, p_code, false);
  if o.order_number is null then return jsonb_build_object('found', false); end if;
  v_why := mfm_internal.track_add_block(o);
  return jsonb_build_object('found', true, 'open', v_why is null, 'why', v_why,
    'max_kg', 50, 'max_pc', 100,
    'lines_left', greatest(0, 15 - (select count(*) from public.mfm_order_items i where i.order_number = o.order_number and i.added_via = 'customer')),
    'items', case when v_why is null then
      (select coalesce(jsonb_agg(jsonb_build_object('name', c.name, 'price', c.price_kes, 'unit', c.unit,
                 'cooler', c.cooler_kg is not null, 'weight', c.weight_kg, 'batch', c.batch_kg) order by c.sort_order), '[]'::jsonb)
         from public.mfm_site_catalogue c where c.active) end);
end $$;

create or replace function public.mfm_track_add_item(p_order text, p_code text, p_name text, p_qty numeric)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.mfm_orders%rowtype; v_why text; c public.mfm_site_catalogue%rowtype; v_n int; r jsonb;
begin
  o := mfm_internal.track_find(p_order, p_code, true);
  if o.order_number is null then return jsonb_build_object('ok', false, 'found', false); end if;
  v_why := mfm_internal.track_add_block(o);
  if v_why is not null then raise exception '%', mfm_internal.track_block_msg(v_why) using errcode = 'P0001'; end if;

  select * into c from public.mfm_site_catalogue where name = btrim(coalesce(p_name, '')) and active;
  if not found then raise exception 'That item is not in the catalogue any more. Refresh the page and choose again.' using errcode = 'P0001'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Choose how much you want.' using errcode = 'P0001'; end if;
  if c.unit = 'pc' then
    if p_qty <> trunc(p_qty) then raise exception 'Choose whole pieces.' using errcode = 'P0001'; end if;
    if p_qty > 100 then raise exception 'For more than 100 pieces, message us on WhatsApp 0113 286 336.' using errcode = 'P0001'; end if;
  else
    if coalesce(c.batch_kg, 0) > 0 then
      if mod(p_qty, c.batch_kg) <> 0 then
        raise exception '% is sold in % kg batches: %, %, % kg…', c.name, trim_scale(c.batch_kg), trim_scale(c.batch_kg), trim_scale(c.batch_kg * 2), trim_scale(c.batch_kg * 3)
          using errcode = 'P0001';
      end if;
    elsif mod(p_qty, 0.5) <> 0 then
      raise exception 'Choose the weight in half kilos: 0.5, 1, 1.5 kg…' using errcode = 'P0001';
    end if;
    if p_qty > 50 then raise exception 'For more than 50 kg, message us on WhatsApp 0113 286 336.' using errcode = 'P0001'; end if;
  end if;
  select count(*) into v_n from public.mfm_order_items where order_number = o.order_number and added_via = 'customer';
  if v_n >= 15 then raise exception 'You have added 15 items here already. Message us on WhatsApp 0113 286 336 for more.' using errcode = 'P0001'; end if;
  select count(*) into v_n from public.mfm_order_events where order_number = o.order_number and source = 'tracking' and occurred_at > now() - interval '1 hour';
  if v_n >= 30 then raise exception 'Too many changes in a short time. Please wait a little, or message us on WhatsApp 0113 286 336.' using errcode = 'P0001'; end if;

  r := mfm_internal.order_add_line(o.order_number, c.name, c.unit, p_qty, c.price_kes, 'customer', 'tracking', null, 'Customer (tracking link)');
  perform mfm_internal.notify_customer_items(o.order_number);
  return jsonb_build_object('ok', true, 'found', true, 'item_id', r->'item_id', 'line', r->>'line', 'line_kes', r->'line_kes', 'items_total', r->'items_total');
end $$;

create or replace function public.mfm_track_remove_item(p_order text, p_code text, p_item bigint)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.mfm_orders%rowtype; v_why text; it public.mfm_order_items%rowtype; v_n int; r jsonb;
begin
  o := mfm_internal.track_find(p_order, p_code, true);
  if o.order_number is null then return jsonb_build_object('ok', false, 'found', false); end if;
  v_why := mfm_internal.track_add_block(o);
  if v_why in ('paid', 'closed', 'old') then raise exception '%', mfm_internal.track_block_msg(v_why) using errcode = 'P0001'; end if;
  select * into it from public.mfm_order_items where id = p_item and order_number = o.order_number;
  if not found or it.added_via is distinct from 'customer' then
    raise exception 'You can only remove items you added on this page.' using errcode = 'P0001';
  end if;
  select count(*) into v_n from public.mfm_order_events where order_number = o.order_number and source = 'tracking' and occurred_at > now() - interval '1 hour';
  if v_n >= 30 then raise exception 'Too many changes in a short time. Please wait a little, or message us on WhatsApp 0113 286 336.' using errcode = 'P0001'; end if;

  r := mfm_internal.order_remove_line(it.id, 'tracking', null, 'Customer (tracking link)');
  perform mfm_internal.notify_customer_items(o.order_number);
  return jsonb_build_object('ok', true, 'found', true, 'removed', r->>'removed', 'items_total', r->'items_total');
end $$;

-- ---------------------------------------------------------------------------------------------
-- For Dispatch (staff login): Awaiting payment orders

create or replace function public.mfm_unpaid_add_item(p_order text, p_name text, p_unit text, p_qty numeric, p_unit_price integer)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare o public.mfm_orders%rowtype; v_name text := btrim(coalesce(p_name, '')); v_actor text;
begin
  if auth.uid() is not null and not public.mfm_staff_code_ok() then
    raise exception 'Enter the 6-digit sign-in code from your email first.' using errcode = '42501';
  end if;
  if not public.mfm_is_staff() then raise exception 'not staff' using errcode = '42501'; end if;
  select * into o from public.mfm_orders where order_number = p_order for update;
  if not found then raise exception 'Order % not found. Refresh and try again.', p_order using errcode = 'P0001'; end if;
  if not (o.status = 'Pending Payment' and o.stage = 1) then
    raise exception 'This order is no longer awaiting payment. Use "Add fish — customer paid more" under To dispatch.' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.mfm_order_payments p where p.order_number = o.order_number and p.voided_at is null) then
    raise exception 'A payment is already recorded on this order. Use "Add fish — customer paid more" under To dispatch.' using errcode = 'P0001';
  end if;
  if length(v_name) < 2 or length(v_name) > 120 or v_name ~ '[;|\r\n]' then raise exception 'Pick an item from the catalogue.' using errcode = 'P0001'; end if;
  if p_unit is null or p_unit not in ('kg', 'pc') then raise exception 'Unit must be kg or pc.' using errcode = 'P0001'; end if;
  if p_qty is null or p_qty <= 0 or p_qty > 500 or (p_unit = 'pc' and p_qty <> trunc(p_qty)) then
    raise exception 'Enter a quantity between 0 and 500%.', case when p_unit = 'pc' then ' (whole pieces)' else ' kg' end using errcode = 'P0001';
  end if;
  if p_unit_price is null or p_unit_price < 1 or p_unit_price > 200000 then raise exception 'The catalogue price is missing.' using errcode = 'P0001'; end if;
  select full_name into v_actor from public.mfm_staff where user_id = auth.uid();
  return mfm_internal.order_add_line(o.order_number, v_name, p_unit, p_qty, p_unit_price, 'dispatch', 'dispatch', auth.uid(), coalesce(v_actor, 'staff'));
end $$;

create or replace function public.mfm_unpaid_remove_item(p_item bigint)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare it public.mfm_order_items%rowtype; o public.mfm_orders%rowtype; v_actor text;
begin
  if auth.uid() is not null and not public.mfm_staff_code_ok() then
    raise exception 'Enter the 6-digit sign-in code from your email first.' using errcode = '42501';
  end if;
  if not public.mfm_is_staff() then raise exception 'not staff' using errcode = '42501'; end if;
  select * into it from public.mfm_order_items where id = p_item;
  if not found then raise exception 'That item is no longer on the order. Refresh and try again.' using errcode = 'P0001'; end if;
  if it.added_via is null then raise exception 'Only items added after the order was placed can be removed here.' using errcode = 'P0001'; end if;
  select * into o from public.mfm_orders where order_number = it.order_number for update;
  if not (o.status = 'Pending Payment' and o.stage = 1) then
    raise exception 'This order is no longer awaiting payment, so it is changed under To dispatch.' using errcode = 'P0001';
  end if;
  select full_name into v_actor from public.mfm_staff where user_id = auth.uid();
  return mfm_internal.order_remove_line(it.id, 'dispatch', auth.uid(), coalesce(v_actor, 'staff'));
end $$;

create or replace function public.mfm_track_add_items_state()
returns jsonb language sql stable security definer set search_path = public, pg_temp as $$
  select case when public.mfm_is_staff() then jsonb_build_object(
    'on', coalesce((select value from public.app_settings where key = 'track_add_items'), 'on') = 'on',
    'can_switch', public.mfm_is_owner(),
    'catalogue_items', (select count(*) from public.mfm_site_catalogue where active),
    'catalogue_ok_at', (select last_ok_at from public.mfm_site_catalogue_sync where id = 1),
    'catalogue_error', (select last_error from public.mfm_site_catalogue_sync where id = 1)) end
$$;

create or replace function public.mfm_set_track_add_items(p_on boolean)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if auth.uid() is not null and not public.mfm_staff_code_ok() then
    raise exception 'Enter the 6-digit sign-in code from your email first.' using errcode = '42501';
  end if;
  if not public.mfm_is_owner() then raise exception 'Only the owner can switch this.' using errcode = '42501'; end if;
  if p_on is null then raise exception 'Choose on or off.' using errcode = 'P0001'; end if;
  insert into public.app_settings(key, value, note, updated_at, updated_by)
  values ('track_add_items', case when p_on then 'on' else 'off' end,
          'on/off: customers can add catalogue items on their tracking link while the order awaits payment (Hemed, 29 Dec 2026).', now(), auth.uid())
  on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = auth.uid();
  return public.mfm_track_add_items_state();
end $$;

-- ---------------------------------------------------------------------------------------------
-- The tracking page: items now carry their id and who added them, and awaiting-payment orders get "shop":
-- what to pay now and whether the customer can still add items.
create or replace function public.track_order_bundle(p_order text, p_code text)
 returns jsonb language plpgsql security definer set search_path to 'public', 'pg_temp'
as $function$
declare v_order jsonb; v_items jsonb; v_route jsonb; v_loy jsonb; v_refund jsonb; v_pay jsonb; v_no text; v_shop jsonb;
begin
  select to_jsonb(t) into v_order from public.track_order(p_order, p_code) t limit 1;
  if v_order is null then return jsonb_build_object('found', false); end if;
  v_no := v_order->>'order_number';
  select coalesce(jsonb_agg(jsonb_build_object('id', i.id, 'item_name', i.item_name, 'qty', i.qty, 'state', i.state,
                                               'updated_at', i.updated_at, 'added_via', i.added_via) order by i.sort_order, i.id), '[]'::jsonb)
    into v_items from public.mfm_order_items i where i.order_number = v_no;
  begin
    v_route := public.track_order_route(p_order, p_code);
  exception when others then v_route := null;   -- the map is a bonus; never fail the tracker on it
  end;
  begin
    select to_jsonb(x) into v_loy from public.order_loyalty(p_order, p_code) x limit 1;
  exception when others then v_loy := null;
  end;
  begin   -- refund owed on a cancelled order: the customer sees the 2-week countdown
    select jsonb_build_object('amount_kes', r.amount_kes, 'initiated_at', r.initiated_at, 'due_at', r.due_at, 'paid_at', r.paid_at, 'now', now())
      into v_refund
      from public.mfm_order_refunds r
     where r.order_number = v_no and r.voided_at is null;
  exception when others then v_refund := null;
  end;
  begin   -- deposit / paid so far
    select case when o.payment_status in ('partial', 'paid') and o.stage <> -1 then
             jsonb_build_object('status', o.payment_status, 'total_kes', public.mfm_order_total_due(v_no),
               'paid_kes', coalesce((select sum(p.amount_kes) from public.mfm_order_payments p where p.order_number = v_no and p.voided_at is null),
                                    (select round(v.paid_kes) from public.mfm_order_values v where v.order_number = v_no)),
               'payments', coalesce((select jsonb_agg(jsonb_build_object('kes', p.amount_kes, 'kind', p.kind, 'at', p.received_at) order by p.received_at)
                                       from public.mfm_order_payments p where p.order_number = v_no and p.voided_at is null and p.kind <> 'legacy'), '[]'::jsonb))
           end
      into v_pay from public.mfm_orders o where o.order_number = v_no;
  exception when others then v_pay := null;
  end;
  begin   -- awaiting payment: the total to pay now, and whether items can still be added here (track_add_items_01)
    select case when o.status = 'Pending Payment' and o.stage = 1 then
             jsonb_build_object('open', b.why is null, 'why', b.why,
               'items_kes', t.kes, 'delivery_kes', d.charge_kes, 'courier', d.courier, 'discount_kes', x.kes,
               'total_kes', case when t.kes is not null then t.kes + coalesce(d.charge_kes, 0) - coalesce(x.kes, 0) end)
           end
      into v_shop
      from public.mfm_orders o
      cross join lateral (select mfm_internal.track_add_block(o) as why) b
      cross join lateral (select mfm_internal.items_total_now(o.order_number, o.items) as kes) t
      left join lateral (select dd.charge_kes, dd.courier from public.mfm_order_delivery dd where dd.order_number = o.order_number limit 1) d on true
      left join lateral (select sum(z.amount_kes) as kes from public.mfm_order_discounts z where z.order_number = o.order_number and z.voided_at is null) x on true
     where o.order_number = v_no;
  exception when others then v_shop := null;
  end;
  return jsonb_build_object('found', true, 'order', v_order, 'items', v_items, 'route', v_route, 'loyalty', v_loy,
                            'refund', v_refund, 'payment', v_pay, 'shop', v_shop);
end $function$;

-- ---------------------------------------------------------------------------------------------
select cron.schedule('mfm-site-catalogue', '*/5 * * * *', 'select mfm_internal.site_catalogue_tick()');
select mfm_internal.site_catalogue_tick();   -- first copy of the page now
