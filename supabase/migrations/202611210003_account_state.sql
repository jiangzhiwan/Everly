-- Everly account state: subscription lifecycle (simulated store), per-month
-- subscription credit grants, checkout settlement, account state query,
-- feature usage metering, statement, signup bonus and account deletion.

begin;

-- ============================================================
-- 1. Subscription-month credit grants (idempotent, lazy)
-- ============================================================

-- Grants the plan's monthly credits for one subscription month. The reference
-- encodes subscription + period start, so renewals and annual months each get
-- exactly one grant even if the RPC is replayed.
create or replace function everly_private.grant_subscription_cycle_credits(
    p_user_id uuid,
    p_subscription_id uuid,
    p_plan_id uuid,
    p_period_start timestamptz,
    p_period_end timestamptz
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    plan_record everly_private.subscription_plans%rowtype;
begin
    select * into plan_record
    from everly_private.subscription_plans
    where id = p_plan_id;

    if plan_record.monthly_grant_credits <= 0 then
        return;
    end if;

    perform everly_private.grant_credits(
        p_user_id,
        plan_record.monthly_grant_credits,
        'subscription',
        -- Subscription credits are valid for the subscription month they
        -- belong to, with a 24h grace into the next period.
        p_period_end + interval '24 hours',
        'subscription:' || p_subscription_id::text || ':' || p_period_start::text,
        jsonb_build_object('plan_code', plan_record.code)
    );

    update everly_private.user_subscriptions
    set next_credit_grant_at = least(
            p_period_end,
            p_period_start + interval '30 days'
        ),
        updated_at = now()
    where id = p_subscription_id;
end;
$$;

revoke all on function everly_private.grant_subscription_cycle_credits(uuid, uuid, uuid, timestamptz, timestamptz)
from public, anon, authenticated;

-- Lazily grant every due subscription month (annual billing spreads the
-- monthly grant over the year). Called from the access-state refresh.
create or replace function everly_private.sync_subscription_cycle_credits(
    p_user_id uuid
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    subscription_record everly_private.user_subscriptions%rowtype;
    cycle_start timestamptz;
    guard integer := 0;
begin
    select * into subscription_record
    from everly_private.user_subscriptions
    where user_id = p_user_id
    for update;

    if not found then
        return;
    end if;
    if subscription_record.status not in ('trialing', 'active') then
        return;
    end if;
    if subscription_record.next_credit_grant_at is null
       or subscription_record.next_credit_grant_at > now() then
        return;
    end if;

    cycle_start := subscription_record.next_credit_grant_at;
    while cycle_start <= now() and guard < 48 loop
        guard := guard + 1;
        perform everly_private.grant_subscription_cycle_credits(
            p_user_id,
            subscription_record.id,
            subscription_record.plan_id,
            cycle_start,
            cycle_start + interval '30 days'
        );
        select * into subscription_record
        from everly_private.user_subscriptions
        where id = subscription_record.id;
        exit when subscription_record.next_credit_grant_at is null
            or subscription_record.next_credit_grant_at > now()
            or subscription_record.current_period_end <= cycle_start;
        cycle_start := subscription_record.next_credit_grant_at;
    end loop;
end;
$$;

revoke all on function everly_private.sync_subscription_cycle_credits(uuid)
from public, anon, authenticated;

-- ============================================================
-- 2. Simulated subscription mutations (service_role only)
-- ============================================================

create or replace function public.admin_simulate_subscription(
    p_user_id uuid,
    p_action text,
    p_plan_code text default null,
    p_period_days integer default 30,
    p_event_key text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    action_value text;
    event_key_value text;
    plan_record everly_private.subscription_plans%rowtype;
    subscription_record everly_private.user_subscriptions%rowtype;
    period_start_value timestamptz;
    period_end_value timestamptz;
begin
    action_value := lower(trim(p_action));
    event_key_value := coalesce(nullif(trim(p_event_key), ''), gen_random_uuid()::text);

    if p_period_days < 1 or p_period_days > 366 then
        raise exception 'invalid_subscription_period_days';
    end if;
    if not exists (select 1 from auth.users where id = p_user_id) then
        raise exception 'user_not_found';
    end if;

    if exists (
        select 1 from everly_private.subscription_events
        where event_key = event_key_value
    ) then
        return everly_private.build_account_state(p_user_id)
            || jsonb_build_object('debug', jsonb_build_object('duplicated', true));
    end if;

    if action_value in ('activate', 'upgrade', 'schedule_downgrade') then
        select * into plan_record
        from everly_private.subscription_plans
        where code = lower(trim(coalesce(p_plan_code, '')))
          and active
          and code <> 'free';
        if not found then
            raise exception 'subscription_plan_not_found';
        end if;
    end if;

    if action_value = 'activate' then
        period_start_value := now();
        period_end_value := period_start_value + make_interval(days => p_period_days);

        insert into everly_private.user_subscriptions (
            user_id, plan_id, status, current_period_start, current_period_end,
            cancel_at_period_end, scheduled_plan_id, source
        )
        values (
            p_user_id, plan_record.id, 'active',
            period_start_value, period_end_value,
            false, null, 'simulator'
        )
        on conflict (user_id) do update
        set
            plan_id = excluded.plan_id,
            status = 'active',
            current_period_start = excluded.current_period_start,
            current_period_end = excluded.current_period_end,
            cancel_at_period_end = false,
            scheduled_plan_id = null,
            source = 'simulator',
            updated_at = now()
        returning * into subscription_record;

        perform everly_private.grant_subscription_cycle_credits(
            p_user_id,
            subscription_record.id,
            subscription_record.plan_id,
            subscription_record.current_period_start,
            subscription_record.current_period_end
        );

    elsif action_value = 'upgrade' then
        update everly_private.user_subscriptions
        set
            plan_id = plan_record.id,
            scheduled_plan_id = null,
            source = 'simulator',
            updated_at = now()
        where user_id = p_user_id
          and status in ('trialing', 'active')
          and current_period_end > now()
        returning * into subscription_record;

        if not found then
            raise exception 'subscription_not_active';
        end if;

        -- Immediate upgrade re-grants the new plan's current month. Previously
        -- granted credits are never clawed back (月知遥 rule).
        perform everly_private.grant_subscription_cycle_credits(
            p_user_id,
            subscription_record.id,
            subscription_record.plan_id,
            now(),
            subscription_record.current_period_end
        );

    elsif action_value = 'schedule_downgrade' then
        update everly_private.user_subscriptions
        set
            scheduled_plan_id = plan_record.id,
            source = 'simulator',
            updated_at = now()
        where user_id = p_user_id
          and status in ('trialing', 'active')
          and current_period_end > now()
        returning * into subscription_record;

        if not found then
            raise exception 'subscription_not_active';
        end if;

    elsif action_value = 'cancel_at_period_end' then
        update everly_private.user_subscriptions
        set
            cancel_at_period_end = true,
            source = 'simulator',
            updated_at = now()
        where user_id = p_user_id
          and status in ('trialing', 'active')
          and current_period_end > now()
        returning * into subscription_record;

        if not found then
            raise exception 'subscription_not_active';
        end if;

    elsif action_value = 'renew' then
        select * into subscription_record
        from everly_private.user_subscriptions
        where user_id = p_user_id
        for update;

        if not found then
            raise exception 'subscription_not_found';
        end if;
        if subscription_record.cancel_at_period_end then
            raise exception 'subscription_cancelled';
        end if;

        period_start_value := now();
        period_end_value := period_start_value + make_interval(days => p_period_days);

        update everly_private.user_subscriptions
        set
            plan_id = coalesce(scheduled_plan_id, plan_id),
            status = 'active',
            current_period_start = period_start_value,
            current_period_end = period_end_value,
            cancel_at_period_end = false,
            scheduled_plan_id = null,
            source = 'simulator',
            updated_at = now()
        where id = subscription_record.id
        returning * into subscription_record;

        perform everly_private.grant_subscription_cycle_credits(
            p_user_id,
            subscription_record.id,
            subscription_record.plan_id,
            subscription_record.current_period_start,
            subscription_record.current_period_end
        );

    elsif action_value in ('expire', 'clear') then
        update everly_private.user_subscriptions
        set
            status = 'expired',
            current_period_end = greatest(current_period_start, now()),
            cancel_at_period_end = false,
            scheduled_plan_id = null,
            source = 'simulator',
            updated_at = now()
        where user_id = p_user_id
        returning * into subscription_record;

        if not found then
            raise exception 'subscription_not_found';
        end if;

    elsif action_value = 'set_auto_renew' then
        raise exception 'invalid_simulation_action';

    else
        raise exception 'invalid_simulation_action';
    end if;

    insert into everly_private.subscription_events (user_id, event_key, action, payload)
    values (
        p_user_id,
        event_key_value,
        action_value,
        jsonb_build_object(
            'plan_code', p_plan_code,
            'period_days', p_period_days
        )
    );

    return everly_private.build_account_state(p_user_id)
        || jsonb_build_object('debug', jsonb_build_object('duplicated', false));
end;
$$;

revoke all on function public.admin_simulate_subscription(uuid, text, text, integer, text)
from public, anon, authenticated;
grant execute on function public.admin_simulate_subscription(uuid, text, text, integer, text)
to service_role;

-- ============================================================
-- 3. Checkout settlement (service_role only)
-- ============================================================

-- Simulated store checkout: subscriptions (monthly / annual) and one-time
-- credit packs. The catalog decides the final price and the granted credits,
-- never the client. Idempotent through the event key.
create or replace function public.admin_settle_checkout(
    p_user_id uuid,
    p_product_code text,
    p_billing_interval text,
    p_event_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    item_record everly_private.store_catalog%rowtype;
    plan_record everly_private.subscription_plans%rowtype;
    subscription_record everly_private.user_subscriptions%rowtype;
    interval_value text;
    period_days integer;
    period_start_value timestamptz;
    period_end_value timestamptz;
    event_key_value text;
begin
    if not exists (select 1 from auth.users where id = p_user_id) then
        raise exception 'user_not_found';
    end if;

    event_key_value := coalesce(nullif(trim(p_event_key), ''), 'checkout:' || gen_random_uuid()::text);

    if exists (
        select 1 from everly_private.subscription_events
        where event_key = event_key_value
    ) then
        return everly_private.build_account_state(p_user_id)
            || jsonb_build_object('debug', jsonb_build_object('duplicated', true));
    end if;

    interval_value := lower(trim(coalesce(p_billing_interval, '')));

    select * into item_record
    from everly_private.store_catalog
    where product_code = lower(trim(p_product_code))
      and enabled
      and (
          item_kind = 'credits'
          or unit = nullif(interval_value, '')
      );

    if not found then
        raise exception 'invalid_checkout_product';
    end if;

    if item_record.item_kind = 'credits' then
        perform everly_private.grant_credits(
            p_user_id,
            item_record.credits,
            'purchase',
            null,
            'checkout:' || event_key_value,
            jsonb_build_object('product_code', item_record.product_code, 'price_cny', item_record.price_cny)
        );
    else
        select * into plan_record
        from everly_private.subscription_plans
        where code = item_record.product_code and active;

        if not found then
            raise exception 'subscription_plan_not_found';
        end if;

        period_days := case item_record.unit when 'annual' then 365 else 30 end;
        period_start_value := now();
        period_end_value := period_start_value + make_interval(days => period_days);

        insert into everly_private.user_subscriptions (
            user_id, plan_id, status, current_period_start, current_period_end,
            cancel_at_period_end, scheduled_plan_id, source
        )
        values (
            p_user_id, plan_record.id, 'active',
            period_start_value, period_end_value,
            false, null, 'store'
        )
        on conflict (user_id) do update
        set
            plan_id = excluded.plan_id,
            status = 'active',
            current_period_start = excluded.current_period_start,
            current_period_end = excluded.current_period_end,
            cancel_at_period_end = false,
            scheduled_plan_id = null,
            source = 'store',
            updated_at = now()
        returning * into subscription_record;

        perform everly_private.grant_subscription_cycle_credits(
            p_user_id,
            subscription_record.id,
            subscription_record.plan_id,
            subscription_record.current_period_start,
            subscription_record.current_period_end
        );
    end if;

    insert into everly_private.subscription_events (user_id, event_key, action, payload)
    values (
        p_user_id,
        event_key_value,
        'checkout',
        jsonb_build_object(
            'product_code', item_record.product_code,
            'item_kind', item_record.item_kind,
            'unit', item_record.unit,
            'price_cny', item_record.price_cny
        )
    );

    return everly_private.build_account_state(p_user_id)
        || jsonb_build_object('debug', jsonb_build_object('duplicated', false));
end;
$$;

revoke all on function public.admin_settle_checkout(uuid, text, text, text)
from public, anon, authenticated;
grant execute on function public.admin_settle_checkout(uuid, text, text, text)
to service_role;

-- ============================================================
-- 4. Account state query (authenticated)
-- ============================================================

-- Core builder, parameterized by user id so service-role RPCs (checkout,
-- simulator) can reuse it — in their context auth.uid() is null.
create or replace function everly_private.build_account_state(
    p_user_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    subscription_record everly_private.user_subscriptions%rowtype;
    plan_record everly_private.subscription_plans%rowtype;
    scheduled_plan_record everly_private.subscription_plans%rowtype;
    limits_record everly_private.tier_limits%rowtype;
    available_value bigint;
    reserved_value bigint;
begin
    if p_user_id is null then
        raise exception 'authentication_required';
    end if;

    perform everly_private.settle_expired_credits(p_user_id);
    perform everly_private.sync_subscription_cycle_credits(p_user_id);

    select * into subscription_record
    from everly_private.user_subscriptions
    where user_id = p_user_id;

    if found and subscription_record.status in ('trialing', 'active')
       and subscription_record.current_period_end > now() then
        select * into plan_record
        from everly_private.subscription_plans
        where id = subscription_record.plan_id;
        select * into scheduled_plan_record
        from everly_private.subscription_plans
        where id = subscription_record.scheduled_plan_id;
    else
        select * into plan_record
        from everly_private.subscription_plans
        where code = 'free';
    end if;

    select * into limits_record
    from everly_private.tier_limits
    where plan_code = plan_record.code;

    select
        coalesce(sum(remaining_amount - reserved_amount), 0),
        coalesce(sum(reserved_amount), 0)
    into available_value, reserved_value
    from everly_private.credit_grants
    where user_id = p_user_id
      and (expires_at is null or expires_at > now());

    return jsonb_build_object(
        'access', jsonb_build_object(
            'effective_tier', plan_record.code,
            'source', coalesce(subscription_record.source, 'default_free')
        ),
        'subscription', jsonb_build_object(
            'status', coalesce(subscription_record.status, 'none'),
            'plan', plan_record.code,
            'period_end', subscription_record.current_period_end,
            'cancel_at_period_end', coalesce(subscription_record.cancel_at_period_end, false),
            'scheduled_plan', scheduled_plan_record.code
        ),
        'credits', jsonb_build_object(
            'available', available_value,
            'reserved', reserved_value
        ),
        'limits', jsonb_build_object(
            'max_characters', limits_record.max_characters,
            'max_conversations_per_character', limits_record.max_conversations_per_character,
            'large_document_parsing', limits_record.large_document_parsing,
            'daily_autonomous_interactions', limits_record.daily_autonomous_interactions
        ),
        'pricing', (
            select coalesce(jsonb_object_agg(capability, credits_per_call), '{}'::jsonb)
            from everly_private.ai_pricing
        ),
        'usage_today', (
            select coalesce(jsonb_object_agg(feature, use_count), '{}'::jsonb)
            from everly_private.feature_usage_daily
            where user_id = p_user_id
              and usage_date = current_date
        )
    );
end;
$$;

revoke all on function everly_private.build_account_state(uuid)
from public, anon, authenticated;

-- One round-trip for the client: effective tier, subscription, credit balance,
-- tier limits, AI prices and daily feature usage.
create or replace function public.get_my_account_state()
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
begin
    if auth.uid() is null then
        raise exception 'authentication_required';
    end if;
    return everly_private.build_account_state(auth.uid());
end;
$$;

revoke all on function public.get_my_account_state()
from public, anon;
grant execute on function public.get_my_account_state()
to authenticated;

-- ============================================================
-- 5. Feature usage metering (authenticated)
-- ============================================================

-- Checks + consumes one unit of a metered feature for today. Returns the
-- remaining allowance; raises when the tier limit is reached.
create or replace function public.consume_feature_usage(
    p_feature text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    current_user_id uuid := auth.uid();
    feature_value text;
    limits_record everly_private.tier_limits%rowtype;
    plan_code_value text;
    used_value integer;
    limit_value integer;
begin
    if current_user_id is null then
        raise exception 'authentication_required';
    end if;

    feature_value := lower(trim(coalesce(p_feature, '')));
    if feature_value not in ('autonomous_interaction', 'large_document_parsing') then
        raise exception 'invalid_feature';
    end if;

    perform pg_advisory_xact_lock(
        hashtextextended('everly:' || current_user_id::text, 0)
    );

    -- Resolve the effective tier (same rule as the state query).
    select plan.code into plan_code_value
    from everly_private.user_subscriptions subscription
    join everly_private.subscription_plans plan on plan.id = subscription.plan_id
    where subscription.user_id = current_user_id
      and subscription.status in ('trialing', 'active')
      and subscription.current_period_end > now();

    if plan_code_value is null then
        plan_code_value := 'free';
    end if;

    select * into limits_record
    from everly_private.tier_limits
    where plan_code = plan_code_value;

    if feature_value = 'large_document_parsing' and not limits_record.large_document_parsing then
        raise exception 'feature_not_available';
    end if;

    select use_count into used_value
    from everly_private.feature_usage_daily
    where user_id = current_user_id
      and usage_date = current_date
      and feature = feature_value
    for update;

    used_value := coalesce(used_value, 0);

    limit_value := case feature_value
        when 'autonomous_interaction' then limits_record.daily_autonomous_interactions
        when 'large_document_parsing' then null  -- gate is the tier flag, not a count
        else null
    end;

    if limit_value is not null and used_value >= limit_value then
        raise exception 'feature_limit_reached'
            using hint = 'Upgrade your subscription for a higher allowance.';
    end if;

    insert into everly_private.feature_usage_daily (user_id, usage_date, feature, use_count)
    values (current_user_id, current_date, feature_value, 1)
    on conflict (user_id, usage_date, feature)
    do update set use_count = feature_usage_daily.use_count + 1;

    return jsonb_build_object(
        'feature', feature_value,
        'used', used_value + 1,
        'limit', limit_value
    );
end;
$$;

revoke all on function public.consume_feature_usage(text)
from public, anon;
grant execute on function public.consume_feature_usage(text)
to authenticated;

-- ============================================================
-- 6. Credit statement (authenticated)
-- ============================================================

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

-- ============================================================
-- 7. Signup bonus (20 credits)
-- ============================================================

create or replace function public.grant_signup_credits()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
begin
    perform everly_private.grant_credits(
        new.id,
        20,
        'signup',
        null,
        'signup-bonus:' || new.id::text
    );
    return new;
end;
$$;

revoke all on function public.grant_signup_credits()
from public, anon, authenticated;

drop trigger if exists on_auth_user_created_credits on auth.users;
create trigger on_auth_user_created_credits
after insert on auth.users
for each row
execute function public.grant_signup_credits();

-- ============================================================
-- 8. Profile row for every new user
-- ============================================================

create or replace function public.create_profile_for_new_user()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
begin
    insert into public.profiles (id, nickname)
    values (new.id, coalesce(nullif(split_part(new.email, '@', 1), ''), 'Everly 用户'))
    on conflict (id) do nothing;
    return new;
end;
$$;

revoke all on function public.create_profile_for_new_user()
from public, anon, authenticated;

drop trigger if exists on_auth_user_created_profile on auth.users;
create trigger on_auth_user_created_profile
after insert on auth.users
for each row
execute function public.create_profile_for_new_user();

commit;
