-- Server-side prices and per-companion entitlements.
create table everly_private.peach_gifts (
    id integer primary key,
    price bigint not null check (price > 0),
    affection integer not null check (affection > 0)
);
insert into everly_private.peach_gifts values
    (1, 2, 4),
    (2, 4, 4),
    (3, 6, 4),
    (4, 9, 6),
    (5, 12, 6),
    (6, 18, 8),
    (7, 26, 6),
    (8, 36, 8),
    (9, 48, 8),
    (10, 66, 8),
    (11, 88, 10),
    (12, 128, 10),
    (13, 168, 12),
    (14, 268, 12),
    (15, 520, 16);

create table everly_private.peach_dates (
    id integer primary key,
    price bigint not null check (price > 0),
    affection integer not null check (affection > 0),
    gift_ids integer[] not null
);
insert into everly_private.peach_dates values
    (1, 1, 8, array[2, 8]),
    (2, 1, 8, array[1, 4]),
    (3, 1, 12, array[3, 10]),
    (4, 2, 12, array[5]),
    (5, 2, 16, array[7, 11]),
    (6, 3, 16, array[6]),
    (7, 3, 20, array[9]),
    (8, 4, 24, array[12, 13]),
    (9, 5, 28, array[14]),
    (10, 7, 32, array[15]);

create table everly_private.peach_companion_progress (
    user_id uuid not null references auth.users(id) on delete cascade,
    companion_id uuid not null,
    affection bigint not null default 0,
    unlocked_dates integer[] not null default '{}',
    primary key (user_id, companion_id)
);

create or replace function public.my_peach_companion(
    p_companion uuid, p_action text default 'read', p_item integer default null, p_key uuid default null
) returns jsonb
language plpgsql security definer set search_path = pg_catalog, auth, everly_private
as $$
declare
    actor uuid := auth.uid();
    wallet bigint;
    progress everly_private.peach_companion_progress%rowtype;
    gift everly_private.peach_gifts%rowtype;
    scene everly_private.peach_dates%rowtype;
    receipt everly_private.peach_coin_events%rowtype;
    cost bigint;
    event_reference text;
    affection_delta integer := 0;
    new_dates integer[] := '{}';
begin
    if actor is null then raise exception 'authentication_required'; end if;
    if p_companion is null then raise exception 'invalid_companion'; end if;
    if p_action <> 'read' then
        if p_key is null or p_item is null then raise exception 'invalid_event_key'; end if;
        insert into everly_private.peach_coin_wallets(user_id) values(actor) on conflict do nothing;
        select balance into wallet from everly_private.peach_coin_wallets where user_id = actor for update;
        insert into everly_private.peach_companion_progress(user_id, companion_id)
            values(actor, p_companion) on conflict do nothing;
        select * into progress from everly_private.peach_companion_progress
            where user_id = actor and companion_id = p_companion;
        event_reference := p_action || ':' || p_companion::text || ':' || p_item::text;
        select * into receipt from everly_private.peach_coin_events where user_id = actor and event_key = p_key::text;
        if found then
            if receipt.event_type <> 'spend' or receipt.reference <> event_reference then
                raise exception 'duplicate_request_key';
            end if;
        else
            case p_action
            when 'gift' then
                select * into gift from everly_private.peach_gifts where id = p_item;
                if not found then raise exception 'invalid_gift'; end if;
                cost := gift.price;
                affection_delta := gift.affection;
                select coalesce(array_agg(id order by id), '{}') into new_dates from everly_private.peach_dates
                    where p_item = any(gift_ids) or affection <= progress.affection + gift.affection;
            when 'date' then
                select * into scene from everly_private.peach_dates where id = p_item;
                if not found then raise exception 'invalid_date'; end if;
                if not (p_item = any(progress.unlocked_dates)) then
                    cost := scene.price;
                    new_dates := array[p_item];
                end if;
            else raise exception 'invalid_action';
            end case;
            if cost is not null then
                if wallet < cost then raise exception 'insufficient_peach_coins'; end if;
                update everly_private.peach_coin_wallets set balance = balance - cost, updated_at = now()
                    where user_id = actor returning balance into wallet;
                insert into everly_private.peach_coin_events(event_key, user_id, event_type, amount, reference)
                    values(p_key::text, actor, 'spend', cost, event_reference);
                update everly_private.peach_companion_progress as current_progress
                    set affection = current_progress.affection + affection_delta,
                        unlocked_dates = array(select distinct x from unnest(current_progress.unlocked_dates || new_dates) as entries(x) order by x)
                    where user_id = actor and companion_id = p_companion returning * into progress;
            end if;
        end if;
    else
        select balance into wallet from everly_private.peach_coin_wallets where user_id = actor;
        select * into progress from everly_private.peach_companion_progress
            where user_id = actor and companion_id = p_companion;
    end if;
    return jsonb_build_object('balance', coalesce(wallet, 0), 'affection', coalesce(progress.affection, 0),
                              'unlocked_dates', coalesce(progress.unlocked_dates, '{}'));
end;
$$;

revoke all on function public.my_peach_companion(uuid, text, integer, uuid) from public, anon;
grant execute on function public.my_peach_companion(uuid, text, integer, uuid) to authenticated;
