-- WhatsApp: Claude answers customers by itself. Applied with wa.config.answer_mode = 'off'.
-- A customer message makes one job. The Edge Function whatsapp-answer claims it, writes the answer, and hands it back here.
-- The function cannot choose who it writes to: the phone number always comes from the job.
set local lock_timeout = '3s';
alter table wa.config
  add column answer_mode text not null default 'off' check (answer_mode in ('off','test','live')),
  add column answer_daily_limit int not null default 200, add column answer_phone_limit int not null default 25;
alter table wa.outbox drop constraint outbox_event_check;
alter table wa.outbox add constraint outbox_event_check check (event in
  ('order_confirmed','order_packed','order_ready','order_on_the_way','order_arrived','auto_reply','stop_reply','staff_reply','ai_reply'));

create table wa.answers (
  id uuid primary key default gen_random_uuid(), phone text, wamid text,
  status text not null default 'waiting' check (status in ('waiting','working','sent','replaced','staff','failed','off')),
  needs_staff boolean not null default false, note text, reply text,
  practice jsonb,                                    -- made-up conversation for testing; never sent to anyone
  created_at timestamptz not null default now(), done_at timestamptz, cleared_at timestamptz, cleared_by text);
create index wa_answers_phone on wa.answers(phone, created_at);
create index wa_answers_open on wa.answers(created_at) where status in ('waiting','working');
create table wa.ai_paused (phone text primary key, paused_at timestamptz not null default now(), paused_by text);
alter table wa.answers enable row level security; alter table wa.ai_paused enable row level security;
revoke all on wa.answers, wa.ai_paused from public, anon, authenticated;

-- May the AI answer this customer now?
create function wa.ai_may_answer(p_phone text) returns boolean
language sql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
  select (c.answer_mode = 'live' or (c.answer_mode = 'test' and p_phone = c.test_phone))
    and not exists (select 1 from wa.blocked b where b.phone = p_phone)
    and not exists (select 1 from wa.ai_paused b where b.phone = p_phone)
    and not exists (select 1 from wa.outbox o where o.phone = p_phone and o.event = 'staff_reply' and o.created_at > now() - interval '1 hour')
    and (select count(*) from wa.answers a where a.practice is null and a.status in ('working','sent')
         and a.created_at >= date_trunc('day', now() at time zone 'Africa/Nairobi') at time zone 'Africa/Nairobi') < c.answer_daily_limit
    and (select count(*) from wa.answers a where a.phone = p_phone and a.status in ('working','sent') and a.created_at > now() - interval '24 hours') < c.answer_phone_limit
  from wa.config c
$$;

-- The plain "we have received your message" reply, used when the AI does not answer.
create function wa.queue_ack(p_phone text) returns void
language sql security definer set search_path to 'pg_catalog','pg_temp' as $$
  insert into wa.outbox(event, phone, body)
  select 'auto_reply', p_phone, 'Asante! MombasaFish has received your message and our team will reply here as soon as we can. If it is urgent, call 0787 668 888.'
  where not exists (select 1 from wa.outbox where phone = p_phone and event in ('auto_reply','staff_reply','ai_reply')
    and status not in ('dry_run','skipped','failed') and created_at > now() - interval '24 hours')
$$;

create function wa.start_answer(p_phone text, p_wamid text) returns void
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v uuid;
begin
  insert into wa.answers(phone, wamid) values (p_phone, p_wamid) returning id into v;
  perform net.http_post(url := 'https://tcpqbrchpxpshmqprbkv.supabase.co/functions/v1/whatsapp-answer',
    body := jsonb_build_object('job', v), headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 10000);
end $$;

create function public.wa_answer_claim(p_job uuid) returns jsonb
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare a wa.answers; v_ctx jsonb;
begin
  select * into a from wa.answers where id = p_job and status = 'waiting' and created_at > now() - interval '5 minutes' for update;
  if not found then return null; end if;
  if a.practice is null then
    if a.wamid is distinct from (select wamid from wa.inbound where phone = a.phone order by received_at desc, wamid desc limit 1) then
      update wa.answers set status = 'replaced', done_at = now() where id = a.id; return null;      -- a newer message will be answered instead
    end if;
    if not wa.ai_may_answer(a.phone) then
      update wa.answers set status = 'staff', done_at = now() where id = a.id; perform wa.queue_ack(a.phone); return null;
    end if;
    v_ctx := jsonb_build_object(
      'name', (select split_part(btrim(coalesce(
                 (select customer_name from public.mfm_orders where growth.phone_key(contact) = a.phone and merged_into is null order by created_at desc limit 1),
                 (select profile_name from wa.inbound where phone = a.phone and profile_name is not null order by received_at desc limit 1))), ' ', 1)),
      'first', not exists (select 1 from wa.outbox where phone = a.phone and event = 'ai_reply' and created_at > now() - interval '24 hours'),
      'messages', (select jsonb_agg(jsonb_build_object('dir', dir, 'kind', kind, 'txt', left(txt, 1000)) order by at) from (
        select * from (
          select received_at at, 'in' dir, kind, body txt from wa.inbound where phone = a.phone and received_at > now() - interval '7 days'
          union all
          select created_at, 'out', event, wa.message_text(event, body, params) from wa.outbox
          where phone = a.phone and event <> 'auto_reply' and status not in ('skipped','dry_run','failed') and created_at > now() - interval '7 days') u
        order by at desc limit 16) x),
      'orders', coalesce((select jsonb_agg(to_jsonb(y)) from (
        select o.order_number, o.status, left(o.items, 400) items, o.destination, o.delivery_type, nullif(btrim(o.eta_note), '') eta, o.courier,
               o.tracking_code, o.date_ordered ordered, o.stage_changed_at::date since,
               (select max(d.due_at)::date from public.mfm_order_refunds d where d.order_number = o.order_number and d.voided_at is null and d.paid_at is null) refund_due
        from public.mfm_orders o where growth.phone_key(o.contact) = a.phone and o.merged_into is null and o.created_at > now() - interval '120 days'
        order by o.created_at desc limit 3) y), '[]'::jsonb));
  else v_ctx := a.practice; end if;
  update wa.answers set status = 'working' where id = a.id;
  return v_ctx || jsonb_build_object(
    'rates', coalesce((select jsonb_agg(jsonb_build_object('county', coalesce(county,'any other county'), 'courier', courier, 'kes', charge_kes) order by county)
      from public.mfm_delivery_rates where active and charge_kes > 0), '[]'::jsonb),
    'honey', coalesce((select jsonb_agg(jsonb_build_object('name', p.name, 'sw', p.swahili_name, 'retail', p.retail_kes_per_kg, 'wholesale', p.wholesale_kes_per_kg,
      'from_kg', g.wholesale_min_kg, 'min_kg', p.min_qty_kg) order by p.sort_order)
      from public.mfm_honey_products p left join public.mfm_honey_price_groups g on g.code = p.pricing_group where p.active), '[]'::jsonb));
end $$;

create function public.wa_answer_finish(p_job uuid, p_reply text, p_needs_staff boolean, p_note text) returns text
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare a wa.answers; v text := left(btrim(coalesce(p_reply, '')), 3000);
begin
  select * into a from wa.answers where id = p_job and status = 'working' for update;
  if not found then return 'gone'; end if;
  if a.practice is not null then
    update wa.answers set status = case when v = '' then 'failed' else 'sent' end, reply = v, needs_staff = p_needs_staff, note = left(p_note, 300), done_at = now() where id = a.id;
    return 'practice';
  end if;
  if a.wamid is distinct from (select wamid from wa.inbound where phone = a.phone order by received_at desc, wamid desc limit 1) then
    update wa.answers set status = 'replaced', done_at = now() where id = a.id; return 'replaced';   -- they wrote again meanwhile; that message has its own job
  end if;
  if not exists (select 1 from wa.config c where c.answer_mode = 'live' or (c.answer_mode = 'test' and a.phone = c.test_phone))
     or exists (select 1 from wa.ai_paused where phone = a.phone)
     or exists (select 1 from wa.outbox where phone = a.phone and event = 'staff_reply' and created_at > a.created_at) then
    update wa.answers set status = 'staff', done_at = now() where id = a.id; return 'staff';
  end if;
  if v = '' then
    update wa.answers set status = 'failed', needs_staff = true, note = coalesce(nullif(left(p_note, 300), ''), 'The AI could not answer this. Please reply.'), done_at = now() where id = a.id;
    perform wa.queue_ack(a.phone);
  else
    insert into wa.outbox(event, phone, body) values ('ai_reply', a.phone, v);
    update wa.answers set status = 'sent', needs_staff = p_needs_staff, note = nullif(left(btrim(coalesce(p_note, '')), 300), ''), done_at = now() where id = a.id;
  end if;
  perform wa.tick();
  return 'ok';
end $$;
revoke all on function public.wa_answer_claim(uuid), public.wa_answer_finish(uuid, text, boolean, text) from public, anon, authenticated;
grant execute on function public.wa_answer_claim(uuid), public.wa_answer_finish(uuid, text, boolean, text) to service_role;
revoke all on function wa.ai_may_answer(text), wa.queue_ack(text), wa.start_answer(text, text) from public, anon, authenticated;

-- Staff controls: the switch for everyone, the pause for one customer, and "done" for a flag.
create function public.mfm_wa_ai_switch(p_on boolean) returns void
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
begin
  perform public.mfm_honey_require_staff();
  update wa.config set answer_mode = case when p_on then 'live' else 'off' end, updated_at = now() where id is not null;
end $$;
create function public.mfm_wa_ai_pause(p_phone text, p_on boolean) returns void
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v text := public.mfm_honey_require_staff();
begin
  if p_on then insert into wa.ai_paused(phone, paused_by) select p_phone, v where exists (select 1 from wa.inbound where phone = p_phone) on conflict do nothing;
  else delete from wa.ai_paused where phone = p_phone; end if;
end $$;
create function public.mfm_wa_flag_done(p_phone text) returns void
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v text := public.mfm_honey_require_staff();
begin
  update wa.answers set cleared_at = now(), cleared_by = v where phone = p_phone and needs_staff and cleared_at is null;
end $$;
revoke all on function public.mfm_wa_ai_switch(boolean), public.mfm_wa_ai_pause(text, boolean), public.mfm_wa_flag_done(text) from public, anon;
grant execute on function public.mfm_wa_ai_switch(boolean), public.mfm_wa_ai_pause(text, boolean), public.mfm_wa_flag_done(text) to authenticated;

-- Swaps one piece of text, and stops the whole migration unless it is found exactly once.
create function pg_temp.swap(d text, a text, b text) returns text language plpgsql as $f$
begin
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'expected one match for: %', left(a, 80); end if;
  return replace(d, a, b);
end $f$;
do $patch$
declare d text; a int; b int;
begin
  d := pg_get_functiondef('public.wa_webhook(jsonb)'::regprocedure);
  a := position('      elsif not exists (select 1 from wa.outbox where phone = v_phone and event in (''auto_reply''' in d);
  b := position('      end if;' || chr(10) || '    end loop;' in d);
  if a = 0 or b < a then raise exception 'webhook text not found'; end if;
  d := left(d, a - 1) || '      elsif wa.ai_may_answer(v_phone) then perform wa.start_answer(v_phone, m->>''id'');
      else perform wa.queue_ack(v_phone);
' || substr(d, b);
  execute d;

  d := pg_get_functiondef('wa.send_due(integer)'::regprocedure);
  d := pg_temp.swap(d, 'when r.event in (''auto_reply'',''stop_reply'') then c.auto_reply_mode', 'when r.event = ''ai_reply'' then c.answer_mode when r.event in (''auto_reply'',''stop_reply'') then c.auto_reply_mode');
  d := pg_temp.swap(d, 'if r.event in (''auto_reply'',''stop_reply'',''staff_reply'') then', 'if r.event in (''auto_reply'',''stop_reply'',''staff_reply'',''ai_reply'') then');
  execute d;

  -- backstop: if the answering service never came back, the customer still gets the plain reply and staff get a flag
  d := pg_get_functiondef('wa.tick()'::regprocedure);
  d := pg_temp.swap(d, 'declare a int; b int;', 'declare a int; b int; x record;');
  d := pg_temp.swap(d, 'a := wa.reconcile();', 'for x in update wa.answers set status = ''failed'', needs_staff = true, note = ''The AI did not answer in time. Please reply.'', done_at = now()
    where status in (''waiting'',''working'') and created_at < now() - interval ''2 minutes'' returning phone, practice loop
    if x.practice is null then perform wa.queue_ack(x.phone); end if;
  end loop;
  a := wa.reconcile();');
  execute d;

  d := pg_get_functiondef('wa.purge()'::regprocedure);
  d := pg_temp.swap(d, '(''staff_reply'',''auto_reply'',''stop_reply'')', '(''staff_reply'',''auto_reply'',''stop_reply'',''ai_reply'')');
  d := pg_temp.swap(d, '  delete from wa.ai_usage', '  delete from wa.answers where created_at < now() - interval ''30 days'';
  delete from wa.ai_usage');
  execute d;

  d := pg_get_functiondef('public.mfm_wa_threads()'::regprocedure);
  d := pg_temp.swap(d, 'select phone, created_at, ''out'', wa.message_text', 'select phone, created_at, case when event = ''ai_reply'' then ''ai'' else ''out'' end, wa.message_text');
  d := pg_temp.swap(d, '''ai'', (select ai_enabled from wa.config),', '''ai'', (select ai_enabled from wa.config), ''answers'', (select answer_mode from wa.config),');
  d := pg_temp.swap(d, '''stopped'', exists', '''paused'', exists (select 1 from wa.ai_paused b where b.phone=t.phone),
        ''flag'', (select coalesce(a.note, ''Please check this conversation.'') from wa.answers a where a.phone=t.phone and a.needs_staff and a.cleared_at is null
          and a.created_at > coalesce((select max(s.created_at) from wa.outbox s where s.phone=t.phone and s.event=''staff_reply''), ''-infinity'') order by a.created_at desc limit 1),
        ''stopped'', exists');
  execute d;
end $patch$;
drop function pg_temp.swap(text, text, text);
