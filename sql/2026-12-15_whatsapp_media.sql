-- Photos, voice notes, videos, documents and location pins in the WhatsApp inbox (whatsapp.html).
-- Only Meta's reference to a file is kept, never the file. Opened through the Edge Function whatsapp-media.
set local lock_timeout = '3s';
alter table wa.inbound add column media_id text, add column media_type text, add column media_name text, add column pin text;

do $patch$
declare d text; n text;
begin
  d := pg_get_functiondef('public.wa_webhook(jsonb)'::regprocedure);
  n := replace(d, 'is_stop, body, profile_name) values', 'is_stop, body, profile_name, media_id, media_type, media_name, pin) values');
  if n = d then raise exception 'patch 1 did not apply'; end if; d := n;
  n := replace(d, 'left(v #>> ''{contacts,0,profile,name}'', 100)) on conflict',
    'left(v #>> ''{contacts,0,profile,name}'', 100),
        case when m->>''type'' in (''image'',''audio'',''video'',''document'',''sticker'') then left(m #>> array[m->>''type'',''id''], 200) end,
        case when m->>''type'' in (''image'',''audio'',''video'',''document'',''sticker'') then left(m #>> array[m->>''type'',''mime_type''], 100) end,
        left(m #>> ''{document,filename}'', 200),
        case when m->>''type'' = ''location'' then left(concat_ws('','', m #>> ''{location,latitude}'', m #>> ''{location,longitude}''), 60) end) on conflict');
  if n = d then raise exception 'patch 2 did not apply'; end if; execute n;

  d := pg_get_functiondef('public.mfm_wa_messages(text)'::regprocedure);
  n := replace(d, 'null::text reason from wa.inbound', 'null::text reason, media_id is not null file, media_type mime, media_name fname, pin from wa.inbound');
  if n = d then raise exception 'patch 3 did not apply'; end if; d := n;
  n := replace(d, 'then reason end', 'then reason end, false, null, null, null');
  if n = d then raise exception 'patch 4 did not apply'; end if; execute n;
end $patch$;

-- Staff only: where Meta keeps one received file.
create function public.mfm_wa_media(p_id text) returns jsonb
language plpgsql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v jsonb;
begin
  perform public.mfm_honey_require_staff();
  select jsonb_build_object('media_id', i.media_id, 'version', c.api_version, 'number', c.phone_number_id) into v
  from wa.inbound i, wa.config c where 'i'||i.wamid = p_id and i.media_id is not null;
  if v is null then raise exception 'This file is not available.' using errcode='P0001'; end if;
  return v;
end $$;
revoke all on function public.mfm_wa_media(text) from public, anon;
grant execute on function public.mfm_wa_media(text) to authenticated;

-- Server only: the Edge Function reads the WhatsApp token from Vault. Never callable from a browser.
create function public.mfm_wa_media_key() returns text
language sql stable security definer set search_path to 'pg_catalog','pg_temp' as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'whatsapp_access_token'
$$;
revoke all on function public.mfm_wa_media_key() from public, anon, authenticated;
grant execute on function public.mfm_wa_media_key() to service_role;
