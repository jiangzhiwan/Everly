-- Run on a disposable database after the migrations, as the database owner.
begin;
do $$
declare
    test_user uuid := gen_random_uuid();
    day_value date := (clock_timestamp() at time zone 'Asia/Shanghai')::date;
    offer record;
    receipt jsonb;
    old_expiry timestamptz;
    new_expiry timestamptz;
    reference_value text := 'daily-login:' || to_char(day_value, 'YYYY-MM-DD');
    plan_code text;
    plan_amount integer;
begin
    insert into auth.users (id, email) values (test_user, 'daily-reward-test@example.invalid');
    perform set_config('request.jwt.claim.sub', test_user::text, true);
    assert has_function_privilege('authenticated', 'public.claim_my_daily_login_reward(date)', 'execute');
    assert not has_function_privilege('anon', 'public.claim_my_daily_login_reward(date)', 'execute');
    select * into offer from everly_private.daily_login_reward_snapshot(test_user, '2026-11-22 15:59:59+00');
    assert offer.reward_day = '2026-11-22'::date and offer.reset_at = '2026-11-22 16:00:00+00'::timestamptz;
    select * into offer from everly_private.daily_login_reward_snapshot(test_user, '2026-11-22 16:00:00+00');
    assert offer.reward_day = '2026-11-23'::date and offer.expires_at = '2026-11-23 16:00:00+00'::timestamptz;
    assert (public.get_my_daily_login_reward()->>'amount')::int = 3;
    receipt := public.claim_my_daily_login_reward(day_value - 1);
    assert (receipt->>'granted_amount')::int = 0 and not (receipt->'status'->>'claimed')::boolean;
    receipt := public.claim_my_daily_login_reward(day_value);
    assert (receipt->>'granted_amount')::int = 3 and (receipt->'account_state'->'credits'->>'available')::int = 23;
    select expires_at into old_expiry from everly_private.credit_grants
    where user_id = test_user and source_reference = reference_value;
    assert old_expiry = (day_value + 1)::timestamp at time zone 'Asia/Shanghai';
    assert (public.claim_my_daily_login_reward(day_value)->>'granted_amount')::int = 0;
    assert (select count(*) from public.get_my_credit_statement('income', 20, null)
            where category = 'daily_login_reward' and amount = 3) = 1;

    for plan_code, plan_amount in select * from (values ('base', 4), ('pro', 7), ('ultra', 14)) plans(code, amount)
    loop
        perform public.admin_simulate_subscription(test_user, 'activate', plan_code, 365, null);
        assert (public.get_my_daily_login_reward()->>'amount')::int = plan_amount;
        assert (public.claim_my_daily_login_reward(day_value)->>'granted_amount')::int = 0;
    end loop;
    assert (select expires_at from everly_private.credit_grants
            where user_id = test_user and source_reference = reference_value) = old_expiry;

    -- Isolated fixture: remove the Free grant so the same date can exercise a paid grant.
    delete from everly_private.credit_grants where user_id = test_user and source_reference = reference_value;
    receipt := public.claim_my_daily_login_reward(day_value);
    assert (receipt->>'granted_amount')::int = 14;
    select current_period_end into old_expiry from everly_private.user_subscriptions where user_id = test_user;
    assert (select expires_at from everly_private.credit_grants
            where user_id = test_user and source_reference = reference_value) = old_expiry;
    -- Simulate an annual subscription one day into its term, then renew.
    update everly_private.user_subscriptions set current_period_end = current_period_end - interval '1 day'
    where user_id = test_user;
    perform public.admin_simulate_subscription(test_user, 'renew', null, 365, null);
    select current_period_end into new_expiry from everly_private.user_subscriptions where user_id = test_user;
    assert (select expires_at from everly_private.credit_grants
            where user_id = test_user and source_reference = reference_value) = new_expiry;
    perform public.admin_simulate_subscription(test_user, 'expire', null, 30, null);
    assert (select expires_at <= clock_timestamp() from everly_private.credit_grants
            where user_id = test_user and source_reference = reference_value);
    perform public.admin_settle_checkout(test_user, 'base', 'monthly', null);
    assert (select expires_at <= clock_timestamp() from everly_private.credit_grants
            where user_id = test_user and source_reference = reference_value);
    -- A fresh monthly reward follows its monthly term and its renewal.
    delete from everly_private.credit_grants where user_id = test_user and source_reference = reference_value;
    assert (public.claim_my_daily_login_reward(day_value)->>'granted_amount')::int = 4;
    select current_period_end into old_expiry from everly_private.user_subscriptions where user_id = test_user;
    assert (select expires_at from everly_private.credit_grants
            where user_id = test_user and source_reference = reference_value) = old_expiry;
    update everly_private.user_subscriptions set current_period_end = current_period_end - interval '1 day'
    where user_id = test_user;
    perform public.admin_simulate_subscription(test_user, 'renew', null, 30, null);
    assert (select expires_at from everly_private.credit_grants
            where user_id = test_user and source_reference = reference_value) = old_expiry;
end;
$$;
rollback;
