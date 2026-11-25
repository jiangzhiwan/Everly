begin;

insert into auth.users (id, email, created_at) values
    ('f2769bce-c60f-4961-9d87-a381b03f15f9', 'ops-target@example.test', now() - interval '2 days'),
    ('51a67d3a-516c-4699-9798-d0a9649895ce', 'ops-other@example.test', now() - interval '2 days');
insert into everly_private.companion_progress_events (user_id, event_id, kind, day, xp)
values ('f2769bce-c60f-4961-9d87-a381b03f15f9', gen_random_uuid(), 'chat', current_date, 100);
insert into public.everly_announcements (id, title, body, kind, published_at, starts_at, ends_at) values
    ('10000000-0000-0000-0000-000000000001', 'Active', 'Body', 'activity', now(), now() - interval '1 day', now() + interval '1 day'),
    ('10000000-0000-0000-0000-000000000002', 'Future', 'Body', 'activity', now(), now() + interval '1 day', now() + interval '2 days'),
    ('10000000-0000-0000-0000-000000000003', 'Expired', 'Body', 'activity', now() - interval '2 days', now() - interval '2 days', now());

set local role service_role;
do $$
declare
    mail constant uuid := '20000000-0000-0000-0000-000000000001';
begin
    if public.admin_publish_operations_mail(mail, 'Gift', 'Body', 17, 3, 'filtered', null,
        now() - interval '3 days', now() - interval '1 day', 'free', 2, 2) <> 1 then
        raise exception 'Combined filter should deliver to exactly one account';
    end if;
    if public.admin_publish_operations_mail(mail, 'Gift', 'Body', 17, 3, 'filtered', null,
        now() - interval '3 days', now() - interval '1 day', 'free', 2, 2) <> 1 then
        raise exception 'Publishing again changed delivery';
    end if;
    if public.admin_publish_operations_mail('20000000-0000-0000-0000-000000000002', 'Direct', 'Body', 0, 0, 'users',
        array['51a67d3a-516c-4699-9798-d0a9649895ce'::uuid], null, null, null, null, null) <> 1 then
        raise exception 'Direct delivery failed';
    end if;
    if public.admin_publish_operations_mail('20000000-0000-0000-0000-000000000003', 'All', 'Body', 0, 0, 'all',
        null, null, null, null, null, null) < 2 then
        raise exception 'All-user delivery failed';
    end if;
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub', '51a67d3a-516c-4699-9798-d0a9649895ce', true);
do $$
begin
    if has_function_privilege(current_user, 'public.admin_publish_operations_mail(uuid,text,text,integer,integer,text,uuid[],timestamptz,timestamptz,text,integer,integer)', 'execute')
        or has_table_privilege(current_user, 'public.everly_announcements', 'select') then
        raise exception 'Player has operations privileges';
    end if;
    if public.get_my_announcements() @> '[{"title":"Gift"}]' or not (public.get_my_announcements() @> '[{"title":"Direct"},{"title":"All"}]') then
        raise exception 'Wrong mail visibility';
    end if;
    begin
        perform public.claim_my_operations_mail('20000000-0000-0000-0000-000000000001');
        raise exception 'Non-recipient claimed reward';
    exception when raise_exception then
        if sqlerrm <> 'mail_reward_unavailable' then raise; end if;
    end;
    if not (public.get_my_launch_activities() @> '[{"title":"Active"}]')
        or public.get_my_launch_activities() @> '[{"title":"Future"}]'
        or public.get_my_launch_activities() @> '[{"title":"Expired"}]' then
        raise exception 'Incorrect activity time window';
    end if;
    perform public.snooze_my_launch_activity('10000000-0000-0000-0000-000000000001');
    if public.get_my_launch_activities() @> '[{"title":"Active"}]' then raise exception 'Activity was not snoozed'; end if;
end;
$$;

select set_config('request.jwt.claim.sub', 'f2769bce-c60f-4961-9d87-a381b03f15f9', true);
do $$
declare
    mail constant uuid := '20000000-0000-0000-0000-000000000001';
    balance bigint := (public.get_my_peach_coin_balance() ->> 'balance')::bigint;
begin
    if not (public.get_my_announcements() @> '[{"title":"Gift","is_claimed":false}]') then raise exception 'Gift not available'; end if;
    perform public.read_my_announcement(mail);
    if (public.get_my_peach_coin_balance() ->> 'balance')::bigint <> balance then raise exception 'Reading awarded coins'; end if;
    perform public.claim_my_operations_mail(mail);
    perform public.claim_my_operations_mail(mail);
    if not (public.get_my_announcements() @> '[{"title":"Gift","is_claimed":true,"is_read":true}]') then
        raise exception 'Claim status or read status missing';
    end if;
    if (public.get_my_peach_coin_balance() ->> 'balance')::bigint <> balance + 3 then raise exception 'Peach Coin payout incorrect'; end if;
    if (select count(*) from public.get_my_credit_statement() where reference = 'operations-mail:' || mail::text and amount = 17) <> 1 then
        raise exception 'Credit payout missing or duplicated';
    end if;
    if not (public.get_my_launch_activities() @> '[{"title":"Active"}]') then raise exception 'Snooze leaked to another account'; end if;
end;
$$;

reset role;
update everly_private.activity_snoozes set snoozed_on = snoozed_on - 1
where activity_id = '10000000-0000-0000-0000-000000000001';
set local role authenticated;
select set_config('request.jwt.claim.sub', '51a67d3a-516c-4699-9798-d0a9649895ce', true);
do $$
begin
    if not (public.get_my_launch_activities() @> '[{"title":"Active"}]') then raise exception 'Yesterday snooze is still active'; end if;
end;
$$;

rollback;
