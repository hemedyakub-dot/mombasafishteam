-- WhatsApp: tell staff when a chat needs them. A phone notification at once, and an email if nobody has acted after 10 minutes.
set local lock_timeout = '3s';
create table wa.push_devices (
  endpoint text primary key, p256dh text not null, auth text not null,
  user_id uuid not null, staff_name text, created_at timestamptz not null default now());
create table wa.push_jobs (
  id uuid primary key default gen_random_uuid(), title text not null, body text not null, phone text, silent boolean not null default false,
  endpoint text,                                     -- one device only; empty means every device
  created_at timestamptz not null default now(), taken_at timestamptz);
alter table wa.push_devices enable row level security; alter table wa.push_jobs enable row level security;
revoke all on wa.push_devices, wa.push_jobs from public, anon, authenticated;
alter table wa.answers add column alerted_at timestamptz, add column emailed_at timestamptz;

-- Is this customer already waiting for staff? (flagged, not marked done, no staff reply since)
create function wa.is_open(a wa.answers) returns boolean
language sql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
  select a.needs_staff and a.cleared_at is null and a.practice is null
    and not exists (select 1 from wa.outbox s where s.phone = a.phone and s.event = 'staff_reply' and s.created_at >= a.created_at)
$$;
create function wa.push(p_title text, p_body text, p_phone text, p_endpoint text default null) returns void
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v uuid; h int := extract(hour from now() at time zone 'Africa/Nairobi');
begin
  if not exists (select 1 from wa.push_devices where p_endpoint is null or endpoint = p_endpoint) then return; end if;
  insert into wa.push_jobs(title, body, phone, silent, endpoint)
  values (left(p_title, 80), left(regexp_replace(p_body, '\+?\d([\s-]?\d){8,}', '[number]', 'g'), 300), p_phone, h >= 21 or h < 6, p_endpoint) returning id into v;
  perform net.http_post(url := 'https://tcpqbrchpxpshmqprbkv.supabase.co/functions/v1/whatsapp-alert',
    body := jsonb_build_object('job', v), headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 10000);
end $$;
create function wa.customer_name(p_phone text) returns text
language sql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
  select coalesce((select nullif(btrim(customer_name), '') from public.mfm_orders where growth.phone_key(contact) = p_phone and merged_into is null order by created_at desc limit 1),
                  (select nullif(btrim(profile_name), '') from wa.inbound where phone = p_phone and profile_name is not null order by received_at desc limit 1), 'A customer')
$$;
-- One notification per waiting chat, not one per message. A failure here never stops the answer itself.
create function wa.on_flag() returns trigger
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
begin
  begin
    if wa.is_open(new) and not exists (select 1 from wa.answers a where a.phone = new.phone and a.id <> new.id and a.alerted_at > now() - interval '6 hours' and wa.is_open(a)) then
      new.alerted_at := now();
      perform wa.push('Needs you: ' || wa.customer_name(new.phone), coalesce(new.note, 'Please check this conversation.'), new.phone);
    end if;
  exception when others then raise warning 'wa.on_flag: %', sqlerrm; end;
  return new;
end $$;
create trigger wa_answers_flag before insert or update on wa.answers for each row
  when (new.needs_staff and new.alerted_at is null and new.practice is null and new.cleared_at is null) execute function wa.on_flag();

-- A message the AI is not answering (paused, switched off, STOP, or staff are already in the chat) also needs staff.
create function wa.flag_staff(p_phone text, p_wamid text) returns void
language sql security definer set search_path to 'pg_catalog','pg_temp' as $$
  insert into wa.answers(phone, wamid, status, needs_staff, note, done_at)
  select p_phone, p_wamid, 'staff', true, 'New message. The AI is leaving this chat to your team.', now()
  where not exists (select 1 from wa.answers a where a.phone = p_phone and a.created_at > now() - interval '6 hours' and wa.is_open(a))
$$;

-- The backup email, through the existing notify_outbox: one email per waiting chat.
create function wa.email_waiting() returns int
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v_to text[]; r record; n int := 0;
begin
  select array_agg(address) into v_to from public.notify_recipients where active and channel = 'email';
  if v_to is null then return 0; end if;
  for r in select a.phone, min(a.created_at) since, (array_agg(a.note order by a.created_at desc))[1] note, array_agg(a.id) ids
           from wa.answers a where a.needs_staff and a.created_at > now() - interval '24 hours' and wa.is_open(a)
           group by a.phone having min(a.created_at) < now() - interval '10 minutes' and bool_and(a.emailed_at is null) loop
    insert into public.notify_outbox(recipients, subject, body_text, event_type)
    values (v_to, 'WhatsApp needs you: ' || left(regexp_replace(wa.customer_name(r.phone), '\s+', ' ', 'g'), 60),
      format(E'%s is waiting for a reply on WhatsApp since %s.\n\n%s\n\nOpen the inbox: https://mombasafishteam.netlify.app/whatsapp.html\n\nYou get this email when nobody has replied or pressed Done for 10 minutes.',
        wa.customer_name(r.phone), to_char(r.since at time zone 'Africa/Nairobi', 'HH24:MI'), coalesce(r.note, 'Please check this conversation.')), 'wa_needs_staff');
    update wa.answers set emailed_at = now() where id = any(r.ids); n := n + 1;
  end loop;
  return n;
end $$;

-- For the Edge Function whatsapp-alert only. The signing keys are made by it once and kept in Vault.
create function public.wa_push_keys_init(p_keys jsonb) returns boolean
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
begin
  perform pg_advisory_xact_lock(hashtext('wa_push_keys'));
  if exists (select 1 from vault.secrets where name = 'wa_push_keys') then return false; end if;
  if coalesce(p_keys->>'publicKey','') = '' or coalesce(p_keys->>'privateKey','') = '' then raise exception 'keys missing'; end if;
  perform vault.create_secret(p_keys::text, 'wa_push_keys', 'Signs staff phone notifications'); return true;
end $$;
create function public.wa_push_claim(p_job uuid) returns jsonb
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare j wa.push_jobs;
begin
  update wa.push_jobs set taken_at = now() where id = p_job and taken_at is null and created_at > now() - interval '10 minutes' returning * into j;
  if not found then return null; end if;
  return jsonb_build_object('keys', (select decrypted_secret::jsonb from vault.decrypted_secrets where name = 'wa_push_keys'),
    'message', jsonb_build_object('title', j.title, 'body', j.body, 'chat', j.phone, 'silent', j.silent),
    'devices', coalesce((select jsonb_agg(jsonb_build_object('endpoint', d.endpoint, 'keys', jsonb_build_object('p256dh', d.p256dh, 'auth', d.auth)))
      from wa.push_devices d join public.mfm_staff s on s.user_id = d.user_id and s.active where j.endpoint is null or d.endpoint = j.endpoint), '[]'::jsonb));
end $$;
create function public.wa_push_gone(p_endpoint text) returns void
language sql security definer set search_path to 'pg_catalog','pg_temp' as $$ delete from wa.push_devices where endpoint = p_endpoint $$;
revoke all on function public.wa_push_keys_init(jsonb), public.wa_push_claim(uuid), public.wa_push_gone(text) from public, anon, authenticated;
grant execute on function public.wa_push_keys_init(jsonb), public.wa_push_claim(uuid), public.wa_push_gone(text) to service_role;
revoke all on function wa.is_open(wa.answers), wa.push(text, text, text, text), wa.customer_name(text), wa.on_flag(), wa.flag_staff(text, text), wa.email_waiting() from public, anon, authenticated;

-- For staff: turn notifications on or off on this device.
create function public.mfm_wa_push_key() returns text
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
begin
  perform public.mfm_honey_require_staff();
  return (select decrypted_secret::jsonb->>'publicKey' from vault.decrypted_secrets where name = 'wa_push_keys');
end $$;
create function public.mfm_wa_push_on(p_sub jsonb) returns boolean
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v text := public.mfm_honey_require_staff(); e text := p_sub->>'endpoint'; v_new boolean;
begin
  -- only the real notification services of Google, Apple, Mozilla and Microsoft
  if e is null or length(e) > 1000 or e !~ '^https://(fcm\.googleapis\.com|[a-z0-9-]+\.push\.apple\.com|updates\.push\.services\.mozilla\.com|[a-z0-9.-]+\.notify\.windows\.com)/'
     or coalesce(p_sub #>> '{keys,p256dh}', '') !~ '^[A-Za-z0-9_-]{80,100}=*$' or coalesce(p_sub #>> '{keys,auth}', '') !~ '^[A-Za-z0-9_-]{16,40}=*$' then
    raise exception 'This browser is not supported.' using errcode = '22023'; end if;
  v_new := not exists (select 1 from wa.push_devices where endpoint = e and user_id = auth.uid());
  insert into wa.push_devices(endpoint, p256dh, auth, user_id, staff_name) values (e, p_sub #>> '{keys,p256dh}', p_sub #>> '{keys,auth}', auth.uid(), v)
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth, user_id = excluded.user_id, staff_name = excluded.staff_name;
  if v_new then perform wa.push('Alerts are on', 'You will see a message like this when a WhatsApp chat needs you.', null, e); end if;
  return v_new;
end $$;
create function public.mfm_wa_push_off(p_endpoint text) returns void
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
begin
  perform public.mfm_honey_require_staff();
  delete from wa.push_devices where endpoint = p_endpoint and user_id = auth.uid();
end $$;
revoke all on function public.mfm_wa_push_key(), public.mfm_wa_push_on(jsonb), public.mfm_wa_push_off(text) from public, anon;
grant execute on function public.mfm_wa_push_key(), public.mfm_wa_push_on(jsonb), public.mfm_wa_push_off(text) to authenticated;

create function pg_temp.swap(d text, a text, b text) returns text language plpgsql as $f$
begin
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'expected one match for: %', left(a, 80); end if;
  return replace(d, a, b);
end $f$;
do $patch$
declare d text;
begin
  d := pg_get_functiondef('public.wa_webhook(jsonb)'::regprocedure);
  execute pg_temp.swap(d, 'else perform wa.queue_ack(v_phone);', 'else perform wa.queue_ack(v_phone); perform wa.flag_staff(v_phone, m->>''id'');');
  d := pg_get_functiondef('public.wa_answer_claim(uuid)'::regprocedure);
  execute pg_temp.swap(d, 'set status = ''staff'', done_at = now() where id = a.id; perform', 'set status = ''staff'', needs_staff = true, note = ''New message. The AI is leaving this chat to your team.'', done_at = now() where id = a.id; perform');
  d := pg_get_functiondef('public.wa_answer_finish(uuid,text,boolean,text)'::regprocedure);
  execute pg_temp.swap(d, 'set status = ''staff'', done_at = now()', 'set status = ''staff'', needs_staff = true, note = ''New message. The AI is leaving this chat to your team.'', done_at = now()');
  d := pg_get_functiondef('wa.tick()'::regprocedure);
  execute pg_temp.swap(d, 'a := wa.reconcile();', 'begin perform wa.email_waiting(); exception when others then raise warning ''wa.email_waiting: %'', sqlerrm; end;
  a := wa.reconcile();');
  d := pg_get_functiondef('wa.purge()'::regprocedure);
  execute pg_temp.swap(d, '  delete from wa.answers', '  delete from wa.push_jobs where created_at < now() - interval ''7 days'';
  delete from wa.answers');
end $patch$;
drop function pg_temp.swap(text, text, text);
