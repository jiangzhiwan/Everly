-- Account-wide Peach Coin wallet and idempotent simulated store settlement.
create table if not exists everly_private.peach_coin_catalog (
    product_code text primary key,
    amount bigint not null check (amount > 0),
    price_cny integer not null check (price_cny > 0),
    display_order integer not null,
    enabled boolean not null default true
);

insert into everly_private.peach_coin_catalog (product_code, amount, price_cny, display_order)
values
    ('peach-coins-6', 6, 6, 7),
    ('peach-coins-30', 30, 30, 8),
    ('peach-coins-68', 68, 68, 9),
    ('peach-coins-128', 128, 128, 10)
on conflict (product_code) do update set
    amount = excluded.amount,
    price_cny = excluded.price_cny,
    display_order = excluded.display_order,
    enabled = true;

create table if not exists everly_private.peach_coin_wallets (
    user_id uuid primary key references auth.users(id) on delete cascade,
    balance bigint not null default 0 check (balance >= 0),
    updated_at timestamptz not null default now()
);

create table if not exists everly_private.peach_coin_events (
    event_key text not null,
    user_id uuid not null references auth.users(id) on delete cascade,
    event_type text not null check (event_type in ('purchase', 'exchange', 'spend')),
    amount bigint not null check (amount > 0),
    reference text not null,
    created_at timestamptz not null default now(),
    primary key (user_id, event_key)
);

create index if not exists peach_coin_events_user_idx
    on everly_private.peach_coin_events(user_id, created_at desc);

create or replace function public.get_my_peach_coin_balance()
returns jsonb
language sql
security definer
set search_path = pg_catalog, auth, everly_private
as $$
    select jsonb_build_object('balance', coalesce((
        select balance from everly_private.peach_coin_wallets where user_id = auth.uid()
    ), 0));
$$;

create or replace function public.exchange_my_peach_coins(p_amount bigint, p_event_key text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    actor uuid := auth.uid();
    balance_value bigint;
    credits_value bigint;
    key_value text := nullif(trim(p_event_key), '');
begin
    if actor is null then raise exception 'authentication_required'; end if;
    if p_amount is null or p_amount <= 0 or p_amount > 922337203685477580 then raise exception 'invalid_peach_coin_amount'; end if;
    if key_value is null or length(key_value) > 100 then raise exception 'invalid_event_key'; end if;
    credits_value := p_amount * 10;
    insert into everly_private.peach_coin_wallets(user_id) values(actor) on conflict do nothing;
    perform 1 from everly_private.peach_coin_wallets where user_id = actor for update;
    if exists(select 1 from everly_private.peach_coin_events where user_id = actor and event_key = key_value) then
        if not exists(select 1 from everly_private.peach_coin_events where user_id = actor and event_key = key_value
                      and event_type = 'exchange' and amount = p_amount) then
            raise exception 'duplicate_request_key';
        end if;
        select balance into balance_value from everly_private.peach_coin_wallets where user_id = actor;
        return jsonb_build_object('peach_coin_balance', balance_value, 'credits_added', credits_value, 'duplicated', true);
    end if;
    update everly_private.peach_coin_wallets
       set balance = balance - p_amount, updated_at = now()
     where user_id = actor and balance >= p_amount
     returning balance into balance_value;
    if not found then raise exception 'insufficient_peach_coins'; end if;
    insert into everly_private.peach_coin_events(event_key,user_id,event_type,amount,reference)
    values(key_value, actor, 'exchange', p_amount, 'exchange:' || key_value);
    perform everly_private.grant_credits(actor, credits_value, 'promotion', null,
        'peach-exchange:' || key_value, jsonb_build_object('peach_coins', p_amount));
    return jsonb_build_object('peach_coin_balance', balance_value, 'credits_added', credits_value, 'duplicated', false);
end;
$$;

create or replace function public.admin_settle_peach_coin_checkout(
    p_user_id uuid, p_product_code text, p_event_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, auth, everly_private
as $$
declare
    item_record everly_private.peach_coin_catalog%rowtype;
    balance_value bigint;
begin
    if p_event_key is null or length(trim(p_event_key)) not between 1 and 100 then raise exception 'invalid_event_key'; end if;
    if not exists(select 1 from auth.users where id = p_user_id) then raise exception 'user_not_found'; end if;
    select * into item_record from everly_private.peach_coin_catalog
     where product_code = lower(trim(p_product_code)) and enabled;
    if not found then raise exception 'invalid_checkout_product'; end if;
    insert into everly_private.peach_coin_wallets(user_id) values(p_user_id) on conflict do nothing;
    perform 1 from everly_private.peach_coin_wallets where user_id = p_user_id for update;
    if exists(select 1 from everly_private.peach_coin_events where user_id = p_user_id and event_key = p_event_key) then
        if not exists(select 1 from everly_private.peach_coin_events where user_id = p_user_id and event_key = p_event_key
                      and event_type = 'purchase' and reference = item_record.product_code || ':CNY' || item_record.price_cny::text) then
            raise exception 'duplicate_request_key';
        end if;
        select balance into balance_value from everly_private.peach_coin_wallets where user_id = p_user_id;
        return jsonb_build_object('balance', balance_value, 'duplicated', true);
    end if;
    update everly_private.peach_coin_wallets set balance = balance + item_record.amount, updated_at = now()
     where user_id = p_user_id returning balance into balance_value;
    insert into everly_private.peach_coin_events(event_key,user_id,event_type,amount,reference)
    values(p_event_key, p_user_id, 'purchase', item_record.amount,
        item_record.product_code || ':CNY' || item_record.price_cny::text);
    return jsonb_build_object('balance', balance_value, 'duplicated', false);
end;
$$;

revoke all on function public.get_my_peach_coin_balance() from public, anon;
grant execute on function public.get_my_peach_coin_balance() to authenticated;
revoke all on function public.exchange_my_peach_coins(bigint, text) from public, anon;
grant execute on function public.exchange_my_peach_coins(bigint, text) to authenticated;
revoke all on function public.admin_settle_peach_coin_checkout(uuid, text, text) from public, anon, authenticated;
grant execute on function public.admin_settle_peach_coin_checkout(uuid, text, text) to service_role;

-- Replace the old packs without altering any existing credit grants.
update everly_private.store_catalog set enabled = false
where product_code in ('credits-60', 'credits-300', 'credits-680', 'credits-1280');
