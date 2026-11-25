begin;

alter table public.everly_announcements
    add column kind text not null default 'notice' check (kind in ('notice', 'mail', 'activity')),
    add column starts_at timestamptz,
    add column ends_at timestamptz,
    add column reward_credits integer not null default 0 check (reward_credits between 0 and 1000000),
    add column reward_peach_coins integer not null default 0 check (reward_peach_coins between 0 and 1000000),
    add constraint everly_announcement_window check (
        (kind = 'activity' and starts_at is not null and ends_at is not null and starts_at < ends_at)
        or (kind <> 'activity' and starts_at is null and ends_at is null)
    ),
    add constraint everly_announcement_mail_rewards check (
        kind = 'mail' or (reward_credits = 0 and reward_peach_coins = 0)
    );

create table everly_private.operations_mail_recipients (
    mail_id uuid references public.everly_announcements(id) on delete cascade,
    user_id uuid references auth.users(id) on delete cascade,
    claimed_at timestamptz,
    primary key (mail_id, user_id)
);
create index on everly_private.operations_mail_recipients(user_id, mail_id);

create table everly_private.activity_snoozes (
    user_id uuid references auth.users(id) on delete cascade,
    activity_id uuid references public.everly_announcements(id) on delete cascade,
    snoozed_on date not null,
    primary key (user_id, activity_id)
);

alter table everly_private.peach_coin_events drop constraint peach_coin_events_event_type_check;
alter table everly_private.peach_coin_events add constraint peach_coin_events_event_type_check
    check (event_type in ('purchase', 'exchange', 'spend', 'mail_reward'));

-- Freeze the delivery list in the same transaction as publication. A client retry
-- with the same mail ID returns the original delivery count without sending again.
create function public.admin_publish_operations_mail(
    p_id uuid, p_title text, p_body text, p_credits integer, p_peach_coins integer,
    p_audience text, p_user_ids uuid[], p_registered_from timestamptz, p_registered_before timestamptz,
    p_membership text, p_level_min integer, p_level_max integer
) returns bigint language plpgsql security definer set search_path = pg_catalog as $$
declare
    delivered bigint;
    min_xp numeric;
    before_xp numeric;
begin
    if p_id is null then raise exception 'invalid_mail_id'; end if;
    perform pg_advisory_xact_lock(hashtextextended('operations-mail:' || p_id::text, 0));
    if exists (select 1 from public.everly_announcements where id = p_id and kind = 'mail') then
        return (select count(*) from everly_private.operations_mail_recipients where mail_id = p_id);
    end if;
    if p_audience is null or p_audience not in ('all', 'users', 'filtered') then
        raise exception 'invalid_mail_audience';
    end if;
    if p_audience = 'users' and (coalesce(cardinality(p_user_ids), 0) = 0 or exists (
        select 1 from unnest(p_user_ids) requested(id) where not exists (
            select 1 from auth.users u where u.id = requested.id and u.deleted_at is null
        )
    )) then raise exception 'invalid_mail_recipients'; end if;
    if p_audience = 'filtered' and (
        (p_registered_from is null and p_registered_before is null and p_membership is null
            and p_level_min is null and p_level_max is null)
        or (p_registered_from >= p_registered_before)
        or (p_level_min < 1 or p_level_max < 1 or p_level_min > p_level_max)
        or (p_membership not in ('free', 'paid', 'base', 'pro', 'ultra'))
    ) then raise exception 'invalid_mail_filters'; end if;

    -- The XP threshold grows by 25 per level, starting at 100.
    min_xp := (p_level_min::numeric - 1) * (25 * (p_level_min::numeric - 2) + 200) / 2;
    before_xp := p_level_max::numeric * (25 * (p_level_max::numeric - 1) + 200) / 2;
    insert into public.everly_announcements(id, title, body, published_at, kind, reward_credits, reward_peach_coins)
    values (p_id, btrim(p_title), btrim(p_body), now(), 'mail', p_credits, p_peach_coins);

    insert into everly_private.operations_mail_recipients(mail_id, user_id)
    select p_id, u.id from auth.users u
    where u.deleted_at is null and (
        p_audience = 'all' or (p_audience = 'users' and u.id = any(p_user_ids)) or (
            p_audience = 'filtered'
            and (p_registered_from is null or u.created_at >= p_registered_from)
            and (p_registered_before is null or u.created_at < p_registered_before)
            and (p_membership is null or case p_membership
                when 'free' then not exists (
                    select 1 from everly_private.user_subscriptions s
                    join everly_private.subscription_plans p on p.id = s.plan_id and p.code <> 'free'
                    where s.user_id = u.id and s.status in ('trialing', 'active') and s.current_period_end > now()
                )
                else exists (
                    select 1 from everly_private.user_subscriptions s
                    join everly_private.subscription_plans p on p.id = s.plan_id
                    where s.user_id = u.id and s.status in ('trialing', 'active') and s.current_period_end > now()
                    and p.code <> 'free' and (p_membership = 'paid' or p.code = p_membership)
                ) end)
            and ((min_xp is null and before_xp is null) or exists (
                select 1 from (
                    select coalesce((select sum(xp) from everly_private.companion_progress_events where user_id = u.id), 0)
                         + coalesce((select sum(xp) from everly_private.companion_achievements where user_id = u.id), 0) as xp
                ) progress where (min_xp is null or greatest(progress.xp, 0) >= min_xp)
                    and (before_xp is null or greatest(progress.xp, 0) < before_xp)
            ))
        )
    );
    get diagnostics delivered = row_count;
    if delivered = 0 then raise exception 'no_mail_recipients'; end if;
    return delivered;
end;
$$;

create or replace function public.get_my_announcements() returns jsonb
language sql stable security definer set search_path = pg_catalog as $$
    select coalesce(jsonb_agg(to_jsonb(feed) order by published_at desc, id), '[]'::jsonb)
    from (
        select a.id, a.title, a.body, a.published_at, r.user_id is not null as is_read,
               a.kind, a.reward_credits, a.reward_peach_coins, m.claimed_at is not null as is_claimed
        from public.everly_announcements a
        left join everly_private.announcement_reads r on r.announcement_id = a.id and r.user_id = auth.uid()
        left join everly_private.operations_mail_recipients m on m.mail_id = a.id and m.user_id = auth.uid()
        where auth.uid() is not null and a.published_at <= now()
          and (a.kind <> 'mail' or m.user_id is not null)
          and (a.kind <> 'activity' or (a.starts_at <= now() and now() < a.ends_at))
    ) feed;
$$;

create or replace function public.read_my_announcement(p_id uuid) returns void
language sql security definer set search_path = pg_catalog as $$
    insert into everly_private.announcement_reads(user_id, announcement_id)
    select auth.uid(), a.id from public.everly_announcements a
    where auth.uid() is not null and a.id = p_id and a.published_at <= now()
      and (a.kind <> 'activity' or (a.starts_at <= now() and now() < a.ends_at))
      and (a.kind <> 'mail' or exists (
          select 1 from everly_private.operations_mail_recipients m where m.mail_id = a.id and m.user_id = auth.uid()
      ))
    on conflict do nothing;
$$;

create function public.claim_my_operations_mail(p_id uuid) returns void
language plpgsql security definer set search_path = pg_catalog as $$
declare
    actor uuid := auth.uid();
    mail public.everly_announcements%rowtype;
    reward_key text := 'operations-mail:' || p_id::text;
    already_claimed timestamptz;
begin
    if actor is null then raise exception 'authentication_required'; end if;
    select a.* into mail from public.everly_announcements a
    where a.id = p_id and a.kind = 'mail' and a.published_at <= now()
    for share;
    if not found or (mail.reward_credits = 0 and mail.reward_peach_coins = 0) then
        raise exception 'mail_reward_unavailable';
    end if;
    select claimed_at into already_claimed from everly_private.operations_mail_recipients
    where user_id = actor and mail_id = p_id for update;
    if not found then raise exception 'mail_reward_unavailable'; end if;
    if already_claimed is not null then return; end if;

    -- Wallet before credits, as in the existing Peach Coin exchange path.
    if mail.reward_peach_coins > 0 then
        insert into everly_private.peach_coin_wallets(user_id, balance) values (actor, mail.reward_peach_coins)
        on conflict (user_id) do update set balance = peach_coin_wallets.balance + excluded.balance, updated_at = now();
        insert into everly_private.peach_coin_events(event_key, user_id, event_type, amount, reference)
        -- Reserve a namespace longer than the 100-character client exchange key limit.
        values (rpad(reward_key, 101, ':'), actor, 'mail_reward', mail.reward_peach_coins, reward_key);
    end if;
    if mail.reward_credits > 0 then
        perform everly_private.grant_credits(actor, mail.reward_credits, 'promotion', null, reward_key,
            jsonb_build_object('mail_id', p_id));
    end if;
    update everly_private.operations_mail_recipients set claimed_at = now() where user_id = actor and mail_id = p_id;
end;
$$;

create function public.get_my_launch_activities() returns jsonb
language sql stable security definer set search_path = pg_catalog as $$
    select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'title', a.title, 'body', a.body, 'ends_at', a.ends_at)
        order by a.published_at desc, a.id), '[]'::jsonb)
    from public.everly_announcements a
    where auth.uid() is not null and a.kind = 'activity' and a.published_at <= now()
        and a.starts_at <= now() and now() < a.ends_at
        and not exists (select 1 from everly_private.activity_snoozes s
            where s.user_id = auth.uid() and s.activity_id = a.id
            and s.snoozed_on = (now() at time zone 'Asia/Shanghai')::date);
$$;

create function public.snooze_my_launch_activity(p_id uuid) returns void
language sql security definer set search_path = pg_catalog as $$
    insert into everly_private.activity_snoozes(user_id, activity_id, snoozed_on)
    select auth.uid(), a.id, (now() at time zone 'Asia/Shanghai')::date
    from public.everly_announcements a
    where auth.uid() is not null and a.id = p_id and a.kind = 'activity' and a.published_at <= now()
        and a.starts_at <= now() and now() < a.ends_at
    on conflict (user_id, activity_id) do update set snoozed_on = excluded.snoozed_on;
$$;

revoke all on function public.admin_publish_operations_mail(uuid, text, text, integer, integer, text, uuid[],
    timestamptz, timestamptz, text, integer, integer) from public, anon, authenticated;
grant execute on function public.admin_publish_operations_mail(uuid, text, text, integer, integer, text, uuid[],
    timestamptz, timestamptz, text, integer, integer) to service_role;
revoke all on function public.claim_my_operations_mail(uuid), public.get_my_launch_activities(),
    public.snooze_my_launch_activity(uuid) from public, anon;
grant execute on function public.claim_my_operations_mail(uuid), public.get_my_launch_activities(),
    public.snooze_my_launch_activity(uuid) to authenticated;

commit;
