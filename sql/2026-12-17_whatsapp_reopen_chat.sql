-- WhatsApp: "Reopen chat". After 24 hours WhatsApp only allows an approved message; staff can send one, and the chat opens when the customer answers.
set local lock_timeout = '3s';
alter table wa.config add column reopen_template text;      -- empty = button waits for Meta's approval
alter table wa.outbox drop constraint outbox_event_check;
alter table wa.outbox add constraint outbox_event_check check (event = any (array['order_confirmed','order_packed','order_ready','order_on_the_way','order_arrived','auto_reply','stop_reply','staff_reply','ai_reply','reopen_chat']));

-- When did staff ask this customer to continue, with no answer since?
create function wa.reopen_asked(p_phone text) returns timestamptz
language sql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
  select max(o.created_at) from wa.outbox o where o.phone = p_phone and o.event = 'reopen_chat' and o.status not in ('failed','skipped','dry_run')
    and o.created_at > coalesce((select max(i.received_at) from wa.inbound i where i.phone = p_phone), '-infinity')
$$;
revoke all on function wa.reopen_asked(text) from public, anon, authenticated;

create function public.mfm_wa_reopen(p_phone text, p_client_id uuid) returns jsonb
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v_staff text := public.mfm_honey_require_staff(); c wa.config; v_last timestamptz; v_id bigint; v_name text;
begin
  if p_client_id is null then raise exception 'Reload the page and try again.' using errcode='P0001'; end if;
  perform pg_advisory_xact_lock(hashtext('wa_reopen:' || coalesce(p_phone, '')));
  if exists (select 1 from wa.outbox where client_id = p_client_id) then return jsonb_build_object('ok', true, 'duplicate', true); end if;
  select * into c from wa.config;
  if c.reopen_template is null then raise exception 'Meta has not approved this message yet.' using errcode='P0001'; end if;
  if c.reply_mode = 'off' then raise exception 'Replies from this page are switched off.' using errcode='P0001'; end if;
  if c.reply_mode = 'test' and p_phone is distinct from c.test_phone then raise exception 'Test mode: only the test phone can be messaged.' using errcode='P0001'; end if;
  select max(received_at) into v_last from wa.inbound where phone = p_phone;
  if v_last is null then raise exception 'This customer has not messaged 0113 286 336.' using errcode='P0001'; end if;
  if v_last >= now() - interval '24 hours' then raise exception 'This chat is open. You can reply normally.' using errcode='P0001'; end if;
  if exists (select 1 from wa.blocked where phone = p_phone) then raise exception 'This customer replied STOP, so we cannot message them.' using errcode='P0001'; end if;
  if wa.reopen_asked(p_phone) is not null then raise exception 'We already asked this customer to continue. Wait for their reply.' using errcode='P0001'; end if;
  select wa.clean(public.mfm_greeting_name(customer_name)) into v_name from public.mfm_orders
    where growth.phone_key(contact) = p_phone and merged_into is null and nullif(btrim(customer_name), '') is not null order by created_at desc limit 1;
  insert into wa.outbox(event, phone, params, sent_by, sent_by_name, client_id)
  values ('reopen_chat', p_phone, jsonb_build_array(coalesce(nullif(v_name, ''), 'there')), auth.uid(), v_staff, p_client_id) returning id into v_id;
  perform wa.tick();
  return jsonb_build_object('ok', true, 'duplicate', false);
end $$;
revoke all on function public.mfm_wa_reopen(text, uuid) from public, anon;
grant execute on function public.mfm_wa_reopen(text, uuid) to authenticated;

create function pg_temp.swap(d text, a text, b text) returns text language plpgsql as $f$
begin
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'expected one match for: %', left(a, 80); end if;
  return replace(d, a, b);
end $f$;
do $patch$
declare d text;
begin
  d := pg_get_functiondef('wa.message_text(text,text,jsonb)'::regprocedure);
  execute pg_temp.swap(d, '    else p_body end', '    when ''reopen_chat'' then format(''Hello %s, this is MombasaFish. We are following up on the message you sent us on WhatsApp. Please reply here and our team will continue helping you.'', p->>0)
    else p_body end');
  d := pg_get_functiondef('wa.send_due(integer)'::regprocedure);
  d := pg_temp.swap(d, '      if v_skip is null and (v_phone is null', '      if r.event = ''reopen_chat'' then v_tpl := c.reopen_template; v_params := r.params; end if;

      if v_skip is null and (v_phone is null');
  d := pg_temp.swap(d, 'case when r.event = ''staff_reply'' then c.reply_mode', 'case when r.event in (''staff_reply'',''reopen_chat'') then c.reply_mode');
  execute pg_temp.swap(d, 'if r.event like ''order\_%'' and v_tpl is null then', 'if (r.event like ''order\_%'' or r.event = ''reopen_chat'') and v_tpl is null then');
  d := pg_get_functiondef('public.mfm_wa_threads()'::regprocedure);
  d := pg_temp.swap(d, '''answers'', (select answer_mode from wa.config),', '''answers'', (select answer_mode from wa.config), ''reopen'', (select reopen_template is not null from wa.config),');
  d := pg_temp.swap(d, '''paused'', exists', '''asked'', wa.reopen_asked(t.phone), ''paused'', exists');
  execute pg_temp.swap(d, 's.phone=t.phone and s.event=''staff_reply'')', 's.phone=t.phone and (s.event=''staff_reply'' or (s.event=''reopen_chat'' and s.status not in (''failed'',''skipped'',''dry_run''))))');
  d := pg_get_functiondef('wa.is_open(wa.answers)'::regprocedure);
  execute pg_temp.swap(d, 's.event = ''staff_reply'' and', '(s.event = ''staff_reply'' or (s.event = ''reopen_chat'' and s.status not in (''failed'',''skipped'',''dry_run''))) and');
  -- Staff asked the customer to continue, so the answer goes to staff, not the AI, until staff have replied.
  d := pg_get_functiondef('wa.ai_may_answer(text)'::regprocedure);
  execute pg_temp.swap(d, '    and (select count(*) from wa.answers a where a.practice is null', '    and not exists (select 1 from wa.outbox o where o.phone = p_phone and o.event = ''reopen_chat'' and o.status not in (''failed'',''skipped'',''dry_run'') and o.created_at > now() - interval ''7 days''
         and not exists (select 1 from wa.outbox s where s.phone = p_phone and s.event = ''staff_reply'' and s.created_at > o.created_at))
    and (select count(*) from wa.answers a where a.practice is null');
  d := pg_get_functiondef('wa.purge()'::regprocedure);
  execute pg_temp.swap(d, '''stop_reply'',''ai_reply'')', '''stop_reply'',''ai_reply'',''reopen_chat'')');
end $patch$;
drop function pg_temp.swap(text, text, text);
