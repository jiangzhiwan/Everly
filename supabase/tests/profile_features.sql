begin;

insert into auth.users (id, email) values
    ('f2769bce-c60f-4961-9d87-a381b03f15f9', 'profile-1@example.test'),
    ('51a67d3a-516c-4699-9798-d0a9649895ce', 'profile-2@example.test');
insert into public.everly_announcements (id, title, body, published_at) values
    ('84bc5f47-333c-4c36-8980-5598fcb0dd22', 'Published', 'Body', now()),
    ('0690c814-09c7-4774-ae5a-b57465b4c773', 'Draft', 'Body', null);

-- Simulate older, post-release active days without rewriting server clocks.
insert into everly_private.companion_progress_events
select 'f2769bce-c60f-4961-9d87-a381b03f15f9', gen_random_uuid(), 'chat',
    'bddff8e8-fe70-4666-aec5-d4c705657e93', (now() at time zone 'Asia/Shanghai')::date - days, 10, null
from generate_series(1, 6) as days;

set local role authenticated;
select set_config('request.jwt.claim.sub', 'f2769bce-c60f-4961-9d87-a381b03f15f9', true);
do $$
declare
    event_id uuid := gen_random_uuid();
    companion constant uuid := 'bddff8e8-fe70-4666-aec5-d4c705657e93';
    published constant uuid := '84bc5f47-333c-4c36-8980-5598fcb0dd22';
    opening jsonb;
    progress jsonb;
begin
    opening := public.record_my_companion_interaction(event_id, 'chat', companion, null);
    if opening ->> 'xp' <> '100' then raise exception 'First chat or 7-day badge incorrect'; end if;
    if public.record_my_companion_interaction(event_id, 'chat', companion, null) <> opening then
        raise exception 'Duplicate event changed progress';
    end if;
    progress := public.record_my_companion_interaction(gen_random_uuid(), 'call', companion, null);
    if progress ->> 'xp' <> '135' then raise exception 'First call XP incorrect'; end if;
    for idx in 1..30 loop
        progress := public.record_my_companion_interaction(gen_random_uuid(), 'chat', companion, null);
    end loop;
    if progress ->> 'xp' <> '160' then raise exception 'Daily XP cap incorrect'; end if;
    progress := public.record_my_companion_interaction(gen_random_uuid(), 'relationship', companion, 'friend');
    if progress ->> 'xp' <> '185' then raise exception 'Milestone should bypass daily cap'; end if;
    if public.record_my_companion_interaction(gen_random_uuid(), 'relationship', companion, 'friend') <> progress then
        raise exception 'The same stage must not earn XP twice';
    end if;
    progress := public.claim_my_companion_achievement('seven_days');
    if not (progress -> 'achievements' @> '[{"code":"seven_days","claimed":true}]'::jsonb) then
        raise exception 'Claim did not complete';
    end if;
    perform public.claim_my_companion_achievement('seven_days');
    if (select count(*) from public.get_my_credit_statement() where reference = 'achievement:seven_days' and amount = 5) <> 1 then
        raise exception 'Credit grant missing or duplicated';
    end if;
    if jsonb_array_length(public.get_my_announcements()) <> 1 then raise exception 'Draft announcement exposed'; end if;
    perform public.read_my_announcement(published);
    if public.get_my_announcements() -> 0 ->> 'is_read' <> 'true' then raise exception 'Read state missing'; end if;
end;
$$;

select set_config('request.jwt.claim.sub', '51a67d3a-516c-4699-9798-d0a9649895ce', true);
do $$
begin
    if public.get_my_announcements() -> 0 ->> 'is_read' <> 'false' then raise exception 'Read state leaked'; end if;
    if public.get_my_profile_progress() ->> 'xp' <> '0' then raise exception 'XP leaked'; end if;
end;
$$;

rollback;
