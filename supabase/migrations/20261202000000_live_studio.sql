-- VEIS Live Studio session and moderated stage-request foundation.
-- Run after the existing live_sessions schema has been applied.
create extension if not exists pgcrypto;

create table if not exists public.live_studio_sessions (
  id uuid primary key default gen_random_uuid(),
  host_id uuid not null references auth.users(id) on delete cascade,
  title text not null check (length(btrim(title)) between 1 and 120),
  description text not null default '' check (length(description) <= 1200),
  mode text not null check (mode in ('solo','group','webinar')),
  status text not null default 'scheduled' check (status in ('scheduled','live','ended')),
  max_speakers smallint not null default 4 check (max_speakers between 1 and 9),
  scheduled_at timestamptz,
  speakers jsonb not null default '[]'::jsonb check (jsonb_typeof(speakers) = 'array'),
  created_at timestamptz not null default now(),
  started_at timestamptz,
  ended_at timestamptz
);

create table if not exists public.live_stage_requests (
  id uuid primary key default gen_random_uuid(),
  session_id uuid not null references public.live_studio_sessions(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  display_name text not null default 'VEIS member',
  status text not null default 'pending' check (status in ('pending','approved','declined','canceled')),
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  unique (session_id,user_id)
);

create index if not exists live_studio_sessions_live_idx on public.live_studio_sessions(status,created_at desc);
create index if not exists live_stage_requests_pending_idx on public.live_stage_requests(session_id,created_at) where status='pending';

alter table public.live_studio_sessions enable row level security;
alter table public.live_stage_requests enable row level security;
revoke all on public.live_studio_sessions, public.live_stage_requests from anon, authenticated;
grant select on public.live_studio_sessions to authenticated;
grant select on public.live_stage_requests to authenticated;

 drop policy if exists "Authenticated members can view live studio sessions" on public.live_studio_sessions;
create policy "Authenticated members can view live studio sessions" on public.live_studio_sessions for select to authenticated using (status='live' or host_id=auth.uid());
drop policy if exists "Hosts and requesters can view stage requests" on public.live_stage_requests;
create policy "Hosts and requesters can view stage requests" on public.live_stage_requests for select to authenticated using (
  user_id=auth.uid() or exists(select 1 from public.live_studio_sessions s where s.id=session_id and s.host_id=auth.uid())
);

create or replace function public.create_live_studio_session(p_title text,p_description text,p_mode text,p_max_speakers smallint,p_scheduled_at timestamptz default null)
returns public.live_studio_sessions language plpgsql security definer set search_path=public,auth as $$
declare v_uid uuid:=auth.uid(); v_status text;
begin
  if v_uid is null then raise exception 'Sign in is required.'; end if;
  if p_mode not in ('solo','group','webinar') then raise exception 'Invalid session mode.'; end if;
  if p_mode='solo' then p_max_speakers:=1; elsif p_max_speakers<2 or p_max_speakers>9 then raise exception 'Group sessions support 2–9 stage seats.'; end if;
  v_status:=case when p_scheduled_at is null then 'live' else 'scheduled' end;
  return query insert into public.live_studio_sessions(host_id,title,description,mode,status,max_speakers,scheduled_at,started_at,speakers)
    values(v_uid,btrim(p_title),coalesce(p_description,''),p_mode,v_status,p_max_speakers,p_scheduled_at,case when v_status='live' then now() end,
      jsonb_build_array(jsonb_build_object('user_id',v_uid,'name',coalesce(auth.jwt()->'user_metadata'->>'full_name',split_part(auth.jwt()->>'email','@',1)),'initials',upper(left(coalesce(auth.jwt()->'user_metadata'->>'full_name','V'),2)),'role','Host')))
    returning *;
end; $$;

create or replace function public.request_live_stage(p_session_id uuid)
returns public.live_stage_requests language plpgsql security definer set search_path=public,auth as $$
declare v_uid uuid:=auth.uid(); v_session public.live_studio_sessions; v_name text; v_row public.live_stage_requests;
begin
  if v_uid is null then raise exception 'Sign in is required.'; end if;
  select * into v_session from public.live_studio_sessions where id=p_session_id and status='live' for update;
  if not found then raise exception 'This session is not live.'; end if;
  if v_session.mode='solo' then raise exception 'This host is not accepting stage speakers.'; end if;
  if v_session.host_id=v_uid or exists(select 1 from jsonb_array_elements(v_session.speakers) s where s->>'user_id'=v_uid::text) then raise exception 'You are already on stage.'; end if;
  if jsonb_array_length(v_session.speakers)>=v_session.max_speakers then raise exception 'The stage is full.'; end if;
  v_name:=coalesce(auth.jwt()->'user_metadata'->>'full_name',split_part(auth.jwt()->>'email','@',1),'VEIS member');
  insert into public.live_stage_requests(session_id,user_id,display_name,status,created_at,decided_at)
    values(p_session_id,v_uid,v_name,'pending',now(),null)
    on conflict(session_id,user_id) do update set display_name=excluded.display_name,status='pending',created_at=now(),decided_at=null returning * into v_row;
  return v_row;
end; $$;

create or replace function public.review_live_stage_request(p_request_id uuid,p_approve boolean)
returns public.live_stage_requests language plpgsql security definer set search_path=public,auth as $$
declare v_uid uuid:=auth.uid(); v_req public.live_stage_requests; v_session public.live_studio_sessions; v_user public.live_stage_requests;
begin
  if v_uid is null then raise exception 'Sign in is required.'; end if;
  select r.* into v_req from public.live_stage_requests r join public.live_studio_sessions s on s.id=r.session_id where r.id=p_request_id and s.host_id=v_uid for update of r;
  if not found then raise exception 'Only the session host may review this request.'; end if;
  select * into v_session from public.live_studio_sessions where id=v_req.session_id for update;
  if v_req.status<>'pending' or v_session.status<>'live' then raise exception 'This request is no longer pending.'; end if;
  if p_approve then
    if jsonb_array_length(v_session.speakers)>=v_session.max_speakers then raise exception 'The stage is full.'; end if;
    update public.live_studio_sessions set speakers=speakers||jsonb_build_array(jsonb_build_object('user_id',v_req.user_id,'name',v_req.display_name,'initials',upper(left(v_req.display_name,2)),'role','Speaker')) where id=v_session.id;
  end if;
  update public.live_stage_requests set status=case when p_approve then 'approved' else 'declined' end,decided_at=now() where id=p_request_id returning * into v_user;
  return v_user;
end; $$;

create or replace function public.remove_live_stage_speaker(p_session_id uuid,p_user_id uuid)
returns void language plpgsql security definer set search_path=public,auth as $$
begin
  if auth.uid() is null or not exists(select 1 from public.live_studio_sessions where id=p_session_id and host_id=auth.uid()) then raise exception 'Only the host may remove speakers.'; end if;
  update public.live_studio_sessions set speakers=coalesce((select jsonb_agg(s) from jsonb_array_elements(speakers) s where s->>'user_id'<>p_user_id::text),'[]'::jsonb) where id=p_session_id and status='live';
  update public.live_stage_requests set status='canceled',decided_at=now() where session_id=p_session_id and user_id=p_user_id and status='approved';
end; $$;

create or replace function public.end_live_studio_session(p_session_id uuid)
returns void language plpgsql security definer set search_path=public,auth as $$
begin
  if auth.uid() is null or not exists(select 1 from public.live_studio_sessions where id=p_session_id and host_id=auth.uid()) then raise exception 'Only the host may end this session.'; end if;
  update public.live_studio_sessions set status='ended',ended_at=now() where id=p_session_id and status<>'ended';
  update public.live_stage_requests set status='canceled',decided_at=now() where session_id=p_session_id and status='pending';
end; $$;

create or replace function public.leave_live_stage(p_session_id uuid)
returns void language plpgsql security definer set search_path=public,auth as $$
begin
  if auth.uid() is null then raise exception 'Sign in is required.'; end if;
  update public.live_studio_sessions set speakers=coalesce((select jsonb_agg(s) from jsonb_array_elements(speakers) s where s->>'user_id'<>auth.uid()::text),'[]'::jsonb) where id=p_session_id and status='live' and host_id<>auth.uid();
  update public.live_stage_requests set status='canceled',decided_at=now() where session_id=p_session_id and user_id=auth.uid() and status in ('pending','approved');
end; $$;

grant execute on function public.create_live_studio_session(text,text,text,smallint,timestamptz) to authenticated;
grant execute on function public.request_live_stage(uuid) to authenticated;
grant execute on function public.review_live_stage_request(uuid,boolean) to authenticated;
grant execute on function public.remove_live_stage_speaker(uuid,uuid) to authenticated;
grant execute on function public.end_live_studio_session(uuid) to authenticated;
grant execute on function public.leave_live_stage(uuid) to authenticated;
