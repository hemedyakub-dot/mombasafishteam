-- Facebook Page comments: Claude drafts or posts a public reply as the Page.
-- Applied with fb.config.mode = 'draft': replies are written and kept here, nothing is posted until the owner sets 'live'.
-- The Edge Function facebook-webhook receives Meta's 'feed' events, checks their signature, and calls fb_webhook.
-- It can only reply under a comment that arrived here: the comment id always comes from this table.
set local lock_timeout = '3s';
create schema if not exists fb;
revoke all on schema fb from public, anon, authenticated;

create table fb.config (
  id boolean primary key default true check (id),
  page_id text not null default '175782732859865',            -- Mombasafish The Big Fish Shop
  mode text not null default 'draft' check (mode in ('off','draft','live')),
  daily_limit int not null default 150,
  updated_at timestamptz not null default now());
insert into fb.config default values;

create table fb.comments (
  comment_id text primary key, post_id text, parent_id text, from_id text, from_name text, message text,
  created_time timestamptz, received_at timestamptz not null default now(),
  status text not null default 'waiting' check (status in ('waiting','working','posted','draft','staff','skipped','failed','off')),
  reply text, needs_staff boolean not null default false, note text, reply_id text, done_at timestamptz,
  cleared_at timestamptz, cleared_by text);
create index fb_comments_open on fb.comments(received_at) where status in ('waiting','working','draft','staff');
create index fb_comments_post on fb.comments(post_id, received_at);
alter table fb.config enable row level security; alter table fb.comments enable row level security;
revoke all on fb.config, fb.comments from public, anon, authenticated;

-- Meta's feed event. Stores each new comment by someone other than the Page and returns the ids to answer.
create function public.fb_webhook(p jsonb) returns text[]
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare c fb.config; v jsonb; v_ids text[] := '{}';
begin
  select * into c from fb.config;
  for v in select ch->'value' from jsonb_array_elements(coalesce(p->'entry','[]'::jsonb)) e,
                  jsonb_array_elements(coalesce(e->'changes','[]'::jsonb)) ch
           where ch->>'field' = 'feed' and e->>'id' = c.page_id loop
    if v->>'item' <> 'comment' or v->>'verb' <> 'add' or v->>'comment_id' is null then continue; end if;
    if v #>> '{from,id}' = c.page_id then continue; end if;                    -- the Page's own comments and replies
    insert into fb.comments(comment_id, post_id, parent_id, from_id, from_name, message, created_time, status)
    values (left(v->>'comment_id', 100), left(v->>'post_id', 100), left(v->>'parent_id', 100), left(v #>> '{from,id}', 50),
            left(v #>> '{from,name}', 100), left(v->>'message', 4000), case when v->>'created_time' ~ '^\d{9,11}$' then to_timestamp((v->>'created_time')::bigint) end,
            case when c.mode = 'off' then 'off' else 'waiting' end)
    on conflict do nothing;                                                     -- Meta redelivers; handle each comment once
    if found and c.mode <> 'off' then v_ids := v_ids || left(v->>'comment_id', 100); end if;
  end loop;
  return v_ids;
end $$;

-- Hands the function one waiting comment with its thread, or null.
create function public.fb_claim(p_comment text) returns jsonb
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare m fb.comments; c fb.config;
begin
  select * into c from fb.config;
  select * into m from fb.comments where comment_id = p_comment and status = 'waiting' and received_at > now() - interval '30 minutes' for update;
  if not found then return null; end if;
  update fb.comments set status = 'working' where comment_id = m.comment_id;
  return jsonb_build_object('comment_id', m.comment_id, 'post_id', m.post_id,
    'reply_to', case when m.parent_id is not null and m.parent_id <> m.post_id then m.parent_id else m.comment_id end, 'name', split_part(btrim(coalesce(m.from_name,'')), ' ', 1),
    'message', m.message, 'mode', c.mode,
    'room', (select count(*) from fb.comments where status = 'posted'
             and done_at >= date_trunc('day', now() at time zone 'Africa/Nairobi') at time zone 'Africa/Nairobi') < c.daily_limit,
    'earlier', coalesce((select jsonb_agg(jsonb_build_object('who', x.from_name, 'txt', left(x.message, 500), 'page_reply', x.reply) order by x.received_at)
       from (select * from fb.comments where post_id = m.post_id and comment_id <> m.comment_id order by received_at desc limit 6) x), '[]'::jsonb));
end $$;

-- Records what the AI decided. Returns 'post' when the function should publish the reply now.
create function public.fb_finish(p_comment text, p_action text, p_reply text, p_note text) returns text
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $$
declare v text := left(btrim(coalesce(p_reply,'')), 1500); c fb.config; v_room boolean;
begin
  select * into c from fb.config;
  if not exists (select 1 from fb.comments where comment_id = p_comment and status = 'working') then return 'gone'; end if;
  v_room := (select count(*) from fb.comments where status = 'posted'
             and done_at >= date_trunc('day', now() at time zone 'Africa/Nairobi') at time zone 'Africa/Nairobi') < c.daily_limit;
  if p_action = 'skip' then
    update fb.comments set status = 'skipped', note = left(p_note, 300), done_at = now() where comment_id = p_comment; return 'skip';
  elsif p_action = 'staff' or v = '' then
    update fb.comments set status = 'staff', needs_staff = true, reply = nullif(v,''),
      note = coalesce(nullif(left(p_note, 300), ''), 'Please reply to this comment.'), done_at = now() where comment_id = p_comment; return 'staff';
  elsif c.mode = 'live' and v_room then
    update fb.comments set reply = v, note = nullif(left(btrim(coalesce(p_note,'')), 300), '') where comment_id = p_comment; return 'post';
  else
    update fb.comments set status = 'draft', reply = v, note = nullif(left(btrim(coalesce(p_note,'')), 300), ''), done_at = now() where comment_id = p_comment; return 'draft';
  end if;
end $$;

create function public.fb_posted(p_comment text, p_reply_id text, p_error text) returns void
language sql security definer set search_path to 'pg_catalog','pg_temp' as $$
  update fb.comments set status = case when p_reply_id is null then 'failed' else 'posted' end, reply_id = left(p_reply_id, 100),
    needs_staff = p_reply_id is null, note = case when p_reply_id is null then left('Not posted: ' || coalesce(p_error,'unknown error'), 300) else note end,
    done_at = now()
  where comment_id = p_comment and status = 'working'
$$;

revoke all on function public.fb_webhook(jsonb), public.fb_claim(text), public.fb_finish(text, text, text, text), public.fb_posted(text, text, text)
  from public, anon, authenticated;
grant usage on schema fb to service_role;
grant execute on function public.fb_webhook(jsonb), public.fb_claim(text), public.fb_finish(text, text, text, text), public.fb_posted(text, text, text)
  to service_role;
