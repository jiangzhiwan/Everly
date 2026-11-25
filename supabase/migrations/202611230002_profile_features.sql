begin;

create table everly_private.companion_progress_events (
    user_id uuid not null references auth.users(id) on delete cascade,
    event_id uuid not null,
    kind text not null check (kind in ('chat', 'call', 'relationship')),
    companion_id uuid,
    day date not null,
    xp smallint not null,
    stage text,
    primary key (user_id, event_id)
);
create index on everly_private.companion_progress_events (user_id, day);
create unique index on everly_private.companion_progress_events (user_id, companion_id, stage) where stage is not null;
create table everly_private.companion_achievements (
    user_id uuid references auth.users(id) on delete cascade,
    code text,
    xp smallint not null,
    credits smallint not null,
    claimed boolean not null default false,
    primary key (user_id, code)
);
create table public.everly_announcements (
    id uuid primary key default gen_random_uuid(),
    title text not null check (length(btrim(title)) between 1 and 150),
    body text not null check (length(btrim(body)) between 1 and 12000),
    created_at timestamptz not null default now(),
    published_at timestamptz
);
alter table public.everly_announcements enable row level security;
revoke all on public.everly_announcements from public, anon, authenticated;
grant all on public.everly_announcements to service_role;

create table everly_private.announcement_reads (
    user_id uuid references auth.users(id) on delete cascade,
    announcement_id uuid references public.everly_announcements(id) on delete cascade,
    primary key (user_id, announcement_id)
);

create function public.get_my_profile_progress() returns jsonb
language sql stable security definer set search_path = pg_catalog as $$
    select jsonb_build_object(
        'xp', coalesce((select sum(xp) from everly_private.companion_progress_events where user_id = auth.uid()), 0)
            + coalesce((select sum(xp) from everly_private.companion_achievements where user_id = auth.uid()), 0),
        'achievements', coalesce((select jsonb_agg(jsonb_build_object('code', code, 'claimed', claimed))
            from everly_private.companion_achievements where user_id = auth.uid()), '[]'::jsonb)
    );
$$;

create function public.record_my_companion_interaction(p_event_id uuid, p_kind text, p_companion_id uuid, p_stage text)
returns jsonb language plpgsql security definer set search_path = pg_catalog as $$
declare
    actor uuid := auth.uid();
    today date := (now() at time zone 'Asia/Shanghai')::date;
    earned integer;
    first_of_kind boolean;
    active_days integer;
begin
    if actor is null then raise exception 'authentication_required'; end if;
    if p_kind not in ('chat', 'call', 'relationship') or p_kind is null then raise exception 'invalid_event'; end if;
    perform pg_advisory_xact_lock(hashtextextended('everly:' || actor::text, 0));
    if exists (select 1 from everly_private.companion_progress_events where user_id = actor and event_id = p_event_id) then
        return public.get_my_profile_progress();
    end if;
    if p_kind = 'relationship' then
        if p_companion_id is null or p_stage is null or p_stage not in
            ('friend', 'confidant', 'ambiguous', 'lover', 'partner', 'family') then
            raise exception 'invalid_event';
        end if;
        insert into everly_private.companion_progress_events values
            (actor, p_event_id, p_kind, p_companion_id, today, 25, p_stage) on conflict do nothing;
        return public.get_my_profile_progress();
    end if;
    select coalesce(sum(xp), 0), count(*) filter (where kind = p_kind) = 0
        into earned, first_of_kind
        from everly_private.companion_progress_events where user_id = actor and day = today and kind in ('chat', 'call');
    if earned >= 50 and not (p_kind = 'call' and first_of_kind)
        and (p_companion_id is null or exists (
            select 1 from everly_private.companion_progress_events
            where user_id = actor and day = today and companion_id = p_companion_id and kind in ('chat', 'call')
        )) then
        return public.get_my_profile_progress();
    end if;
    insert into everly_private.companion_progress_events values
        (actor, p_event_id, p_kind, p_companion_id, today, least(50 - earned,
            case when p_kind = 'chat' then case when first_of_kind then 10 else 2 end
            else case when first_of_kind then 15 else 3 end end), null);
    if p_kind = 'call' then
        insert into everly_private.companion_achievements values (actor, 'first_call', 20, 0, false) on conflict do nothing;
    end if;
    if p_companion_id is not null then
        select count(distinct day) into active_days from everly_private.companion_progress_events
            where user_id = actor and companion_id = p_companion_id and kind in ('chat', 'call');
        if active_days >= 7 then
            insert into everly_private.companion_achievements values (actor, 'seven_days', 30, 5, false) on conflict do nothing;
        end if;
        if active_days >= 30 then
            insert into everly_private.companion_achievements values (actor, 'thirty_days', 80, 15, false) on conflict do nothing;
        end if;
    end if;
    return public.get_my_profile_progress();
end;
$$;

create function public.claim_my_companion_achievement(p_code text) returns jsonb
language plpgsql security definer set search_path = pg_catalog as $$
declare
    actor uuid := auth.uid();
    reward smallint;
begin
    if actor is null then raise exception 'authentication_required'; end if;
    perform pg_advisory_xact_lock(hashtextextended('everly:' || actor::text, 0));
    select credits into reward from everly_private.companion_achievements
        where user_id = actor and code = p_code and not claimed and credits > 0;
    if found then
        perform everly_private.grant_credits(actor, reward, 'promotion', null, 'achievement:' || p_code, '{}'::jsonb);
        update everly_private.companion_achievements set claimed = true where user_id = actor and code = p_code;
    end if;
    return public.get_my_profile_progress();
end;
$$;

create function public.get_my_announcements() returns jsonb
language sql stable security definer set search_path = pg_catalog as $$
    select coalesce(jsonb_agg(to_jsonb(feed) order by published_at desc), '[]'::jsonb)
    from (
        select a.id, a.title, a.body, a.published_at, r.user_id is not null as is_read
        from public.everly_announcements a
        left join everly_private.announcement_reads r on r.announcement_id = a.id and r.user_id = auth.uid()
        where auth.uid() is not null and a.published_at <= now()
    ) feed;
$$;

create function public.read_my_announcement(p_id uuid) returns void
language sql security definer set search_path = pg_catalog as $$
    insert into everly_private.announcement_reads
        select auth.uid(), id from public.everly_announcements
        where id = p_id and published_at <= now() and auth.uid() is not null
        on conflict do nothing;
$$;

revoke all on function public.get_my_profile_progress(), public.record_my_companion_interaction(uuid, text, uuid, text),
    public.claim_my_companion_achievement(text), public.get_my_announcements(), public.read_my_announcement(uuid)
    from public, anon;
grant execute on function public.get_my_profile_progress(), public.record_my_companion_interaction(uuid, text, uuid, text),
    public.claim_my_companion_achievement(text), public.get_my_announcements(), public.read_my_announcement(uuid)
    to authenticated;

commit;
