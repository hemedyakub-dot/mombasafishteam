-- WhatsApp: a separate switch for automatic replies, and order messages for Packed, Ready to collect and Arrived.
-- Order messages stay off (wa.config.mode) and each new template stays null until Meta approves it.
set local lock_timeout = '3s';
alter table wa.config
  add column auto_reply_mode text not null default 'off' check (auto_reply_mode in ('off','test','live')),
  add column packed_template text, add column ready_template text, add column arrived_template text;
alter table wa.outbox drop constraint outbox_event_check;
alter table wa.outbox add constraint outbox_event_check check (event in
  ('order_confirmed','order_packed','order_ready','order_on_the_way','order_arrived','auto_reply','stop_reply','staff_reply'));

create or replace function wa.message_text(p_event text, p_body text, p jsonb) returns text
language sql immutable set search_path to 'pg_catalog' as $$
  select case p_event
    when 'order_on_the_way' then format(E'Hello %s, your MombasaFish order %s is on its way.\n\nExpected arrival: %s', p->>0, p->>1, p->>2)
    when 'order_confirmed' then format(E'Hello %s, your MombasaFish order %s is confirmed.\n\nPayment received: KES %s', p->>0, p->>1, p->>2)
    when 'order_packed' then format('Hello %s, your MombasaFish order %s is packed and will be on its way soon.', p->>0, p->>1)
    when 'order_ready' then format('Hello %s, your MombasaFish order %s is packed and ready to collect from our shop in Mombasa.', p->>0, p->>1)
    when 'order_arrived' then format('Hello %s, your MombasaFish order %s has been delivered. If anything is not right, reply here with a photo within 24 hours.', p->>0, p->>1)
    else p_body end
$$;

-- Swaps one piece of text, and stops the whole migration unless it is found exactly once.
create function pg_temp.swap(d text, a text, b text) returns text language plpgsql as $f$
begin
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'expected one match for: %', left(a, 80); end if;
  return replace(d, a, b);
end $f$;

do $patch$
declare d text;
begin
  -- which stage queues which message; a customer confirming receipt themselves is not messaged about it
  d := pg_get_functiondef('wa.queue_order_event()'::regprocedure);
  d := pg_temp.swap(d, 'then v_event := ''order_on_the_way'';', 'then v_event := ''order_on_the_way'';
      elsif new.status = ''Packed'' and old.status in (''Pending Payment'',''Prepaid'') then
        v_event := case when new.delivery_type = ''pickup'' then ''order_ready'' else ''order_packed'' end;
      elsif new.status = ''Delivered'' and old.status in (''Prepaid'',''Packed'',''In Transit'')
        and new.delivery_type is distinct from ''pickup'' and new.confirmed_by is distinct from ''customer'' then v_event := ''order_arrived'';');
  execute d;

  d := pg_get_functiondef('wa.send_due(integer)'::regprocedure);
  d := pg_temp.swap(d, 'v_req bigint; n int := 0;', 'v_req bigint; v_mode text; n int := 0;');
  d := pg_temp.swap(d, 'if r.event in (''order_confirmed'',''order_on_the_way'') then', 'if r.event like ''order\_%'' then');
  d := pg_temp.swap(d, 'if r.event in (''order_confirmed'',''order_on_the_way'') and v_tpl is null then', 'if r.event like ''order\_%'' and v_tpl is null then');
  d := pg_temp.swap(d, '          else
            if o.status <> ''In Transit''', '          elsif r.event in (''order_packed'',''order_ready'') then
            if o.status <> ''Packed'' then v_skip := ''no longer packed''; end if;
            if (r.event = ''order_ready'') <> (o.delivery_type = ''pickup'') then v_skip := ''delivery type changed''; end if;
            v_tpl := case r.event when ''order_ready'' then c.ready_template else c.packed_template end;
            v_params := jsonb_build_array(wa.clean(public.mfm_greeting_name(o.customer_name)), wa.clean(o.order_number));
          elsif r.event = ''order_arrived'' then
            if o.status <> ''Delivered'' then v_skip := ''no longer delivered'';
            elsif o.delivery_type = ''pickup'' then v_skip := ''customer collects''; end if;
            v_tpl := c.arrived_template;
            v_params := jsonb_build_array(wa.clean(public.mfm_greeting_name(o.customer_name)), wa.clean(o.order_number));
          else
            if o.status <> ''In Transit''');
  -- the gate: staff replies, automatic replies and order messages each have their own switch
  d := pg_temp.swap(d, 'if not coalesce((case when r.event = ''staff_reply'' then c.reply_mode else c.mode end) = ''live'' or ((case when r.event = ''staff_reply'' then c.reply_mode else c.mode end) = ''test'' and v_phone = c.test_phone), false) then',
    'v_mode := case when r.event = ''staff_reply'' then c.reply_mode when r.event in (''auto_reply'',''stop_reply'') then c.auto_reply_mode else c.mode end;
      if not coalesce(v_mode = ''live'' or (v_mode = ''test'' and v_phone = c.test_phone), false) then');
  d := pg_temp.swap(d, 'reason=''sending is ''||c.mode', 'reason=''sending is ''||coalesce(v_mode,''off'')');
  execute d;

  d := pg_get_functiondef('public.wa_webhook(jsonb)'::regprocedure);
  d := pg_temp.swap(d, 'For help with an order, message us on WhatsApp at 0787 668 888.', 'For help with an order, message us here or call 0787 668 888.');
  d := pg_temp.swap(d, 'If it is urgent, WhatsApp 0787 668 888.', 'If it is urgent, call 0787 668 888.');
  -- at most one a day, none while staff are already talking to them, and unsent practice rows do not count
  d := pg_temp.swap(d, 'where phone = v_phone and event = ''auto_reply'' and created_at > now() - interval ''24 hours'')',
    'where phone = v_phone and event in (''auto_reply'',''staff_reply'') and status not in (''dry_run'',''skipped'',''failed'') and created_at > now() - interval ''24 hours'')');
  execute d;

  -- keep the customer's own words in the conversation list, and leave the automatic reply out of what the AI reads
  d := pg_get_functiondef('public.mfm_wa_threads()'::regprocedure);
  d := pg_temp.swap(d, 'where phone is not null and status not in (''skipped'',''dry_run'')', 'where phone is not null and event <> ''auto_reply'' and status not in (''skipped'',''dry_run'')');
  execute d;
  d := pg_get_functiondef('public.mfm_wa_suggest_context(text)'::regprocedure);
  d := pg_temp.swap(d, 'where phone=p_phone and status not in (''skipped'',''dry_run'',''failed'')', 'where phone=p_phone and event <> ''auto_reply'' and status not in (''skipped'',''dry_run'',''failed'')');
  execute d;
end $patch$;

drop function pg_temp.swap(text, text, text);
