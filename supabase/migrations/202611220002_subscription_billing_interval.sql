begin;

-- Store checkout records 30-day and 365-day terms. Expose the interval for
-- existing and new subscriptions without rewriting their dates. Custom
-- simulator terms have no storefront billing interval.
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
            'billing_interval', case
                when plan_record.code = 'free' then null
                when subscription_record.current_period_end - subscription_record.current_period_start = interval '365 days' then 'annual'
                when subscription_record.current_period_end - subscription_record.current_period_start = interval '30 days' then 'monthly'
                else null
            end,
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

commit;
