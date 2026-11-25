begin;

-- Subscription writes and account-state reads share the credit engine's
-- per-account lock. Take it before changing subscription or grant rows.
alter function public.admin_simulate_subscription(uuid, text, text, integer, text)
    set schema everly_private;
alter function public.admin_settle_checkout(uuid, text, text, text)
    set schema everly_private;
revoke all on function everly_private.admin_simulate_subscription(uuid, text, text, integer, text)
    from public, anon, authenticated, service_role;
revoke all on function everly_private.admin_settle_checkout(uuid, text, text, text)
    from public, anon, authenticated, service_role;

create function public.admin_simulate_subscription(
    p_user_id uuid,
    p_action text,
    p_plan_code text default null,
    p_period_days integer default 30,
    p_event_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
    perform pg_advisory_xact_lock(hashtextextended('everly:' || p_user_id::text, 0));
    return everly_private.admin_simulate_subscription(p_user_id, p_action, p_plan_code, p_period_days, p_event_key);
end;
$$;

create function public.admin_settle_checkout(
    p_user_id uuid, p_product_code text, p_billing_interval text, p_event_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
begin
    perform pg_advisory_xact_lock(hashtextextended('everly:' || p_user_id::text, 0));
    return everly_private.admin_settle_checkout(p_user_id, p_product_code, p_billing_interval, p_event_key);
end;
$$;

revoke all on function public.admin_simulate_subscription(uuid, text, text, integer, text)
    from public, anon, authenticated;
revoke all on function public.admin_settle_checkout(uuid, text, text, text)
    from public, anon, authenticated;
grant execute on function public.admin_simulate_subscription(uuid, text, text, integer, text) to service_role;
grant execute on function public.admin_settle_checkout(uuid, text, text, text) to service_role;

-- Paid rewards follow a continuous subscription, while free rewards and
-- already expired balances are never extended.
create function everly_private.follow_daily_reward_subscription()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
declare
    changed_at timestamptz := clock_timestamp();
    new_expiry timestamptz;
begin
    if old.status not in ('trialing', 'active') or old.current_period_end <= changed_at then
        return new;
    end if;
    if new.status not in ('trialing', 'active') then
        new_expiry := least(old.current_period_end, now());
    elsif new.current_period_end is distinct from old.current_period_end then
        new_expiry := new.current_period_end;
    else
        return new;
    end if;

    update everly_private.credit_grants
    set expires_at = new_expiry
    where user_id = old.user_id
      and grant_type = 'promotion'
      and source_reference like 'daily-login:%'
      and metadata ->> 'subscription_id' = old.id::text
      and remaining_amount > 0
      and expires_at > changed_at;
    return new;
end;
$$;

create trigger follow_daily_reward_subscription
after update of current_period_end, status on everly_private.user_subscriptions
for each row execute function everly_private.follow_daily_reward_subscription();

-- This helper is shared by status and claim. Only the server chooses the
-- calendar day, tier, amount and expiry.
create function everly_private.daily_login_reward_snapshot(p_user_id uuid, p_at timestamptz)
returns table (
    reward_day date, reset_at timestamptz, reward_amount bigint,
    subscription_id uuid, expires_at timestamptz, reward_reference text, claimed boolean
)
language sql
stable
set search_path = pg_catalog
as $$
    with calendar as (
        select (p_at at time zone 'Asia/Shanghai')::date as reward_day
    ), plan as (
        select subscription.id, subscription.current_period_end, tier.code
        from everly_private.user_subscriptions subscription
        join everly_private.subscription_plans tier on tier.id = subscription.plan_id
        where subscription.user_id = p_user_id
          and subscription.status in ('trialing', 'active')
          and subscription.current_period_end > p_at
          and tier.code in ('base', 'pro', 'ultra')
    ), offer as (
        select calendar.reward_day,
               (calendar.reward_day + 1)::timestamp at time zone 'Asia/Shanghai' as reset_at,
               (case plan.code when 'base' then 4 when 'pro' then 7 when 'ultra' then 14 else 3 end)::bigint as reward_amount,
               plan.id,
               plan.current_period_end,
               'daily-login:' || to_char(calendar.reward_day, 'YYYY-MM-DD') as reward_reference
        from calendar left join plan on true
    )
    select offer.reward_day, offer.reset_at, offer.reward_amount, offer.id,
           coalesce(offer.current_period_end, offer.reset_at), offer.reward_reference,
           exists (
               select 1 from everly_private.credit_grants credit
               where credit.user_id = p_user_id and credit.source_reference = offer.reward_reference
           )
    from offer;
$$;

create function public.get_my_daily_login_reward()
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
    current_user_id uuid := auth.uid();
    checked_at timestamptz := clock_timestamp();
    offer record;
begin
    if current_user_id is null then
        raise exception 'authentication_required';
    end if;
    select * into offer from everly_private.daily_login_reward_snapshot(current_user_id, checked_at);
    return jsonb_build_object(
        'day', to_char(offer.reward_day, 'YYYY-MM-DD'), 'amount', offer.reward_amount,
        'claimed', offer.claimed, 'reset_in_seconds', extract(epoch from (offer.reset_at - checked_at))
    );
end;
$$;

create function public.claim_my_daily_login_reward(p_day date)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
    current_user_id uuid := auth.uid();
    checked_at timestamptz;
    offer record;
    granted_amount bigint := 0;
    claimed boolean;
    state jsonb;
begin
    if current_user_id is null then
        raise exception 'authentication_required';
    end if;

    perform pg_advisory_xact_lock(hashtextextended('everly:' || current_user_id::text, 0));
    checked_at := clock_timestamp();
    select * into offer from everly_private.daily_login_reward_snapshot(current_user_id, checked_at);
    claimed := offer.claimed;

    if p_day = offer.reward_day and not claimed then
        if everly_private.grant_credits(
            current_user_id, offer.reward_amount, 'promotion', offer.expires_at, offer.reward_reference,
            jsonb_strip_nulls(jsonb_build_object('subscription_id', offer.subscription_id))
        ) is not null then
            granted_amount := offer.reward_amount;
        end if;
        claimed := true;
    end if;

    if claimed then
        state := everly_private.build_account_state(current_user_id);
    end if;
    return jsonb_build_object(
        'status', jsonb_build_object(
            'day', to_char(offer.reward_day, 'YYYY-MM-DD'), 'amount', offer.reward_amount,
            'claimed', claimed, 'reset_in_seconds', greatest(0, extract(epoch from (offer.reset_at - clock_timestamp())))
        ),
        'granted_amount', granted_amount,
        'account_state', state
    );
end;
$$;

revoke all on function everly_private.daily_login_reward_snapshot(uuid, timestamptz)
    from public, anon, authenticated;
revoke all on function everly_private.follow_daily_reward_subscription()
    from public, anon, authenticated;
revoke all on function public.get_my_daily_login_reward() from public, anon, authenticated;
revoke all on function public.claim_my_daily_login_reward(date) from public, anon, authenticated;
grant execute on function public.get_my_daily_login_reward() to authenticated;
grant execute on function public.claim_my_daily_login_reward(date) to authenticated;

create or replace function public.get_my_credit_statement(
    p_direction text default 'all',
    p_limit integer default 20,
    p_before_at timestamptz default null
)
returns table (
    category text,
    amount bigint,
    occurred_at timestamptz,
    capability text,
    reference text
)
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    current_user_id uuid := auth.uid();
    direction_value text := lower(trim(coalesce(p_direction, 'all')));
    limit_value integer := least(greatest(coalesce(p_limit, 20), 1), 50);
begin
    if current_user_id is null then
        raise exception 'authentication_required';
    end if;
    if direction_value not in ('all', 'income', 'expense') then
        raise exception 'invalid_statement_direction';
    end if;

    perform everly_private.settle_expired_credits(current_user_id);

    return query
    with normalized as (
        select
            case
                when ledger.entry_type = 'deduct' then 'ai_usage'
                when ledger.entry_type = 'expire' then 'expiration'
                when ledger.entry_type = 'refund' then 'refund'
                when ledger.entry_type = 'grant' and ledger.reference like 'daily-login:%'
                    then 'daily_login_reward'
                when ledger.entry_type = 'grant' and ledger.reference like 'signup-bonus:%'
                    then 'signup_bonus'
                when ledger.entry_type = 'grant' and credit.grant_type = 'subscription'
                    then 'subscription_grant'
                when ledger.entry_type = 'grant' and credit.grant_type = 'purchase'
                    then 'purchase'
                when ledger.entry_type = 'grant' then 'grant'
                else 'adjustment'
            end as category,
            ledger.amount,
            ledger.created_at as occurred_at,
            request.capability,
            ledger.reference
        from everly_private.credit_ledger ledger
        left join everly_private.credit_grants credit on credit.id = ledger.grant_id
        left join everly_private.ai_requests request on request.id = ledger.request_id
        where ledger.user_id = current_user_id
    )
    select
        normalized.category,
        normalized.amount,
        normalized.occurred_at,
        normalized.capability,
        normalized.reference
    from normalized
    where (direction_value = 'all'
        or (direction_value = 'income' and normalized.amount > 0)
        or (direction_value = 'expense' and normalized.amount < 0))
      and (p_before_at is null or normalized.occurred_at < p_before_at)
    order by normalized.occurred_at desc
    limit limit_value;
end;
$$;

revoke all on function public.get_my_credit_statement(text, integer, timestamptz)
from public, anon;
grant execute on function public.get_my_credit_statement(text, integer, timestamptz)
to authenticated;

commit;
