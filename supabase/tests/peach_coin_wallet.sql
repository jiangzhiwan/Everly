begin;

insert into auth.users (id, email) values
    ('7deed2f1-fd2b-4688-89d7-e0279ed6c5ac', 'peach-one@example.test'),
    ('65abbb75-ecad-43b0-87c1-c954efde5b00', 'peach-two@example.test');

do $$
begin
    if exists (select 1 from everly_private.store_catalog where item_kind = 'credits' and enabled) then
        raise exception 'Legacy credit packs are still available';
    end if;
end;
$$;

select public.admin_settle_peach_coin_checkout('7deed2f1-fd2b-4688-89d7-e0279ed6c5ac', 'peach-coins-30', 'sim-1');
select public.admin_settle_peach_coin_checkout('7deed2f1-fd2b-4688-89d7-e0279ed6c5ac', 'peach-coins-30', 'sim-1');

set local role authenticated;
select set_config('request.jwt.claim.sub', '7deed2f1-fd2b-4688-89d7-e0279ed6c5ac', true);
do $$
declare
    first constant uuid := '7d46f7cd-89d5-49c6-a6da-999762ae4b05';
    second constant uuid := '120e7be2-846d-48d6-8240-7b052af870a3';
    gift_key uuid := gen_random_uuid();
    progress jsonb;
begin
    if public.get_my_peach_coin_balance() ->> 'balance' <> '30' then raise exception 'Purchase was duplicated'; end if;
    if public.exchange_my_peach_coins(3, 'exchange-1') ->> 'credits_added' <> '30' then raise exception 'Conversion rate failed'; end if;
    if public.exchange_my_peach_coins(3, 'exchange-1') ->> 'peach_coin_balance' <> '27' then raise exception 'Exchange was duplicated'; end if;
    if (select count(*) from public.get_my_credit_statement() where reference = 'peach-exchange:exchange-1' and amount = 30) <> 1 then
        raise exception 'Credit grant missing or duplicated';
    end if;
    progress := public.my_peach_companion(first, 'gift', 2, gift_key);
    if progress ->> 'affection' <> '4' or not (progress -> 'unlocked_dates' @> '[1]'::jsonb) then raise exception 'Gift unlock failed'; end if;
    if public.my_peach_companion(first, 'gift', 2, gift_key) <> progress then raise exception 'Gift receipt was duplicated'; end if;
    progress := public.my_peach_companion(first, 'gift', 2, gen_random_uuid());
    if progress ->> 'affection' <> '8' or not (progress -> 'unlocked_dates' @> '[2]'::jsonb) then raise exception 'Threshold unlock failed'; end if;
    if public.my_peach_companion(second) <> '{"balance":19,"affection":0,"unlocked_dates":[]}'::jsonb then raise exception 'Account or companion scope failed'; end if;
    progress := public.my_peach_companion(second, 'date', 10, gen_random_uuid());
    if progress <> '{"balance":12,"affection":0,"unlocked_dates":[10]}'::jsonb then raise exception 'Paid unlock failed'; end if;
    if public.my_peach_companion(second, 'date', 10, gen_random_uuid()) <> progress then raise exception 'Replay debit'; end if;
    begin
        perform public.my_peach_companion(second, 'gift', 15, gen_random_uuid());
        raise exception 'Overdraw accepted';
    exception when raise_exception then
        if sqlerrm <> 'insufficient_peach_coins' then raise; end if;
    end;
    if public.my_peach_companion(second) <> progress then raise exception 'Failed debit changed state'; end if;
end;
$$;

select set_config('request.jwt.claim.sub', '65abbb75-ecad-43b0-87c1-c954efde5b00', true);
do $$
begin
    if public.get_my_peach_coin_balance() ->> 'balance' <> '0' then raise exception 'Wallet leaked across accounts'; end if;
end;
$$;
rollback;
