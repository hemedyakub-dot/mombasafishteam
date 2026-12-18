-- WhatsApp: staff tell the AI an update ("paid 1,500, packing now", "still pending, delivery 350").
-- The AI writes the message for the customer into the reply box (staff read it and press Send),
-- and the note stays with the customer for 14 days so the AI's own answers know it too.
set local lock_timeout = '3s';

create table wa.staff_notes (
  id bigint generated always as identity primary key,
  phone text not null check (phone ~ '^[0-9]{8,15}$'),
  note text not null check (length(btrim(note)) between 1 and 500),
  by_name text, by_user uuid default auth.uid(),
  created_at timestamptz not null default now());
create index staff_notes_phone on wa.staff_notes(phone, created_at desc);
alter table wa.staff_notes enable row level security;
revoke all on wa.staff_notes from public, anon, authenticated;

-- Swaps one piece of text, and stops the whole migration unless it is found exactly once.
create function pg_temp.swap(d text, a text, b text) returns text language plpgsql as $f$
begin
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'expected one match for: %', left(a, 80); end if;
  return replace(d, a, b);
end $f$;

-- The suggestion context takes an optional update. A non-empty one is saved as a note first.
do $patch$
declare d text; g text;
begin
  select string_agg(format('grant execute on function public.mfm_wa_suggest_context(text, text) to %I;', r.rolname), ' ')
    into g from pg_roles r where r.rolname in ('authenticated','service_role')
    and has_function_privilege(r.oid, 'public.mfm_wa_suggest_context(text)', 'execute');
  d := pg_get_functiondef('public.mfm_wa_suggest_context(text)'::regprocedure);
  d := pg_temp.swap(d, 'mfm_wa_suggest_context(p_phone text)', 'mfm_wa_suggest_context(p_phone text, p_note text DEFAULT NULL::text)');
  d := pg_temp.swap(d, '  insert into wa.ai_usage(staff) values (v_staff);', '  insert into wa.ai_usage(staff) values (v_staff);
  if btrim(coalesce(p_note, '''')) <> '''' then
    if length(btrim(p_note)) > 500 then raise exception ''Keep the note under 500 characters.'' using errcode=''P0001''; end if;
    insert into wa.staff_notes(phone, note, by_name) values (p_phone, btrim(p_note), v_staff);
  end if;');
  d := pg_temp.swap(d, '    ''rates'', coalesce(', '    ''update'', nullif(btrim(coalesce(p_note, '''')), ''''),
    ''notes'', wa.notes_for(p_phone),
    ''rates'', coalesce(');
  drop function public.mfm_wa_suggest_context(text);
  -- notes, oldest first, for one customer
  execute $f$create function wa.notes_for(p_phone text) returns jsonb language sql stable set search_path to 'pg_catalog' as $b$
    select coalesce(jsonb_agg(jsonb_build_object('at', to_char(created_at at time zone 'Africa/Nairobi', 'Dy DD Mon HH24:MI'), 'by', by_name, 'note', note) order by created_at), '[]'::jsonb)
    from (select * from wa.staff_notes where phone = p_phone and created_at > now() - interval '14 days' order by created_at desc limit 8) x $b$$f$;
  execute 'revoke all on function wa.notes_for(text) from public, anon, authenticated';
  execute d;
  execute 'revoke all on function public.mfm_wa_suggest_context(text, text) from public, anon';
  execute coalesce(g, 'grant execute on function public.mfm_wa_suggest_context(text, text) to authenticated;');

  -- the AI's own answers see the notes too
  d := pg_get_functiondef('public.wa_answer_claim(uuid)'::regprocedure);
  d := pg_temp.swap(d, '    v_ctx := jsonb_build_object(
      ''name'',', '    v_ctx := jsonb_build_object(
      ''staff_notes'', wa.notes_for(a.phone),
      ''name'',');
  execute d;
end $patch$;
