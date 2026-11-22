-- Everly credit engine: per-call billing with reservation + settle, grants,
-- ledger, statement, feature usage and the signup bonus trigger.
--
-- Per-call pricing (confirmed 2026-11-21): chat 1 / vision 2 / image 10
-- credits per call. Prices live in a table so they can be tuned from the
-- Supabase dashboard without a redeploy.

begin;

-- ============================================================
-- 1. Per-call pricing (private, editable from the dashboard)
-- ============================================================

create table if not exists everly_private.ai_pricing (
    capability text primary key check (capability in ('chat', 'vision', 'image')),
    credits_per_call bigint not null check (credits_per_call >= 0)
);

insert into everly_private.ai_pricing (capability, credits_per_call)
values
    ('chat',   1),
    ('vision', 2),
    ('image',  10)
on conflict (capability) do update
    set credits_per_call = excluded.credits_per_call;

-- ============================================================
-- 2. Feature usage counters (private)
-- ============================================================

create table if not exists everly_private.feature_usage_daily (
    user_id uuid not null references auth.users (id) on delete cascade,
    usage_date date not null default current_date,
    feature text not null check (feature in ('autonomous_interaction', 'large_document_parsing')),
    use_count integer not null default 0,
    primary key (user_id, usage_date, feature)
);

-- ============================================================
-- 3. Grant primitive (idempotent via (user_id, source_reference))
-- ============================================================

create or replace function everly_private.grant_credits(
    p_user_id uuid,
    p_amount bigint,
    p_kind text,
    p_expires_at timestamptz default null,
    p_reference text default null,
    p_metadata jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    kind_value text;
    reference_value text;
    expires_at_value timestamptz;
    grant_id uuid;
begin
    if p_amount is null or p_amount <= 0 then
        raise exception 'invalid_credit_amount';
    end if;
    if not exists (select 1 from auth.users where id = p_user_id) then
        raise exception 'user_not_found';
    end if;

    kind_value := lower(trim(coalesce(p_kind, 'purchase')));
    if kind_value not in ('signup', 'subscription', 'purchase', 'promotion', 'refund') then
        raise exception 'invalid_credit_kind';
    end if;
    if kind_value = 'subscription' and p_expires_at is null then
        raise exception 'subscription_credit_expiry_required';
    end if;
    -- Signup and purchased credits never expire; other kinds keep the
    -- provided expiry (subscription grants expire with the period).
    expires_at_value := case
        when kind_value in ('signup', 'purchase') then null
        else p_expires_at
    end;

    reference_value := coalesce(nullif(trim(p_reference), ''), 'credit:' || gen_random_uuid()::text);

    insert into everly_private.credit_grants (
        user_id, grant_type, original_amount, remaining_amount,
        reserved_amount, expires_at, source_reference, metadata
    )
    values (
        p_user_id, kind_value, p_amount, p_amount,
        0, expires_at_value, reference_value, coalesce(p_metadata, '{}'::jsonb)
    )
    on conflict (user_id, source_reference) do nothing
    returning id into grant_id;

    if grant_id is null then
        return null;  -- duplicated reference: already granted, nothing to do
    end if;

    insert into everly_private.credit_ledger (
        user_id, grant_id, entry_type, amount, reference, metadata
    )
    values (
        p_user_id,
        grant_id,
        case when kind_value = 'refund' then 'refund' else 'grant' end,
        p_amount,
        reference_value,
        coalesce(p_metadata, '{}'::jsonb)
    );

    return grant_id;
end;
$$;

revoke all on function everly_private.grant_credits(uuid, bigint, text, timestamptz, text, jsonb)
from public, anon, authenticated;

-- ============================================================
-- 4. Reservation release helper
-- ============================================================

create or replace function everly_private.release_request_reservations(
    p_request_id uuid,
    p_status text,
    p_error_code text default null
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    reservation_record record;
begin
    for reservation_record in
        select reservation.grant_id, reservation.reserved_amount
        from everly_private.credit_reservations reservation
        where reservation.request_id = p_request_id
        for update
    loop
        update everly_private.credit_grants
        set reserved_amount = greatest(0, reserved_amount - reservation_record.reserved_amount)
        where id = reservation_record.grant_id;
    end loop;

    update everly_private.ai_requests
    set
        status = p_status,
        charged_credits = 0,
        error_code = p_error_code,
        completed_at = now()
    where id = p_request_id
      and status in ('reserved', 'streaming', 'usage_pending');
end;
$$;

revoke all on function everly_private.release_request_reservations(uuid, text, text)
from public, anon, authenticated;

-- ============================================================
-- 5. Begin an AI request: authorize, price, reserve (service_role)
-- ============================================================

create or replace function public.cloud_begin_ai_request(
    p_user_id uuid,
    p_capability text,
    p_request_key text
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    capability_value text;
    price_value bigint;
    request_id_value uuid;
    stale_record record;
    reserve_remaining bigint;
    grant_record record;
    available_on_grant bigint;
    reserve_from_grant bigint;
begin
    if p_user_id is null or not exists (
        select 1 from auth.users where id = p_user_id
    ) then
        raise exception 'authentication_required';
    end if;

    -- Serialize authorization + reservation per account, exactly like 月知遥:
    -- without the lock, concurrent requests could both pass the balance check
    -- before either reservation becomes visible.
    perform pg_advisory_xact_lock(
        hashtextextended('everly:' || p_user_id::text, 0)
    );

    capability_value := lower(trim(coalesce(p_capability, '')));
    if capability_value not in ('chat', 'vision', 'image') then
        raise exception 'invalid_capability';
    end if;

    if nullif(trim(coalesce(p_request_key, '')), '') is null then
        raise exception 'request_key_required';
    end if;

    if exists (
        select 1
        from everly_private.ai_requests request
        where request.user_id = p_user_id
          and request.request_key = p_request_key
    ) then
        raise exception 'duplicate_request_key';
    end if;

    -- Sweep stale reservations so a crashed request never locks credits forever.
    for stale_record in
        select request.id
        from everly_private.ai_requests request
        where request.user_id = p_user_id
          and request.status in ('reserved', 'streaming')
          and request.reservation_expires_at <= now()
        for update skip locked
    loop
        perform everly_private.release_request_reservations(
            stale_record.id, 'released', 'reservation_expired'
        );
    end loop;

    select credits_per_call into price_value
    from everly_private.ai_pricing
    where capability = capability_value;
    if price_value is null then
        raise exception 'capability_not_priced';
    end if;

    if price_value = 0 then
        -- Free capability: record the request, no reservation needed.
        insert into everly_private.ai_requests (
            request_key, user_id, capability, status,
            charged_credits, reservation_expires_at, started_at
        )
        values (
            p_request_key, p_user_id, capability_value, 'streaming',
            0, now() + interval '30 minutes', now()
        )
        returning id into request_id_value;

        return jsonb_build_object(
            'request_id', request_id_value,
            'capability', capability_value,
            'reserved_credits', 0
        );
    end if;

    insert into everly_private.ai_requests (
        request_key, user_id, capability, status,
        charged_credits, reservation_expires_at, started_at
    )
    values (
        p_request_key, p_user_id, capability_value, 'reserved',
        0, now() + interval '30 minutes', now()
    )
    returning id into request_id_value;

    reserve_remaining := price_value;
    for grant_record in
        select credit.*
        from everly_private.credit_grants credit
        where credit.user_id = p_user_id
          and credit.remaining_amount > credit.reserved_amount
          and (credit.expires_at is null or credit.expires_at > now())
        order by credit.expires_at asc nulls last, credit.created_at asc
        for update
    loop
        exit when reserve_remaining <= 0;
        available_on_grant := grant_record.remaining_amount - grant_record.reserved_amount;
        reserve_from_grant := least(available_on_grant, reserve_remaining);
        update everly_private.credit_grants
        set reserved_amount = reserved_amount + reserve_from_grant
        where id = grant_record.id;
        insert into everly_private.credit_reservations (request_id, grant_id, reserved_amount)
        values (request_id_value, grant_record.id, reserve_from_grant);
        reserve_remaining := reserve_remaining - reserve_from_grant;
    end loop;

    if reserve_remaining > 0 then
        -- Raises → the insert and partial reservations roll back.
        raise exception 'insufficient_credits';
    end if;

    update everly_private.ai_requests
    set status = 'streaming'
    where id = request_id_value;

    return jsonb_build_object(
        'request_id', request_id_value,
        'capability', capability_value,
        'reserved_credits', price_value
    );
end;
$$;

revoke all on function public.cloud_begin_ai_request(uuid, text, text)
from public, anon, authenticated;
grant execute on function public.cloud_begin_ai_request(uuid, text, text)
to service_role;

-- ============================================================
-- 6. Settle an AI request (service_role, idempotent)
-- ============================================================

create or replace function public.cloud_settle_ai_request(
    p_request_id uuid,
    p_succeeded boolean default true,
    p_provider_request_id text default null,
    p_error_code text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    request_record everly_private.ai_requests%rowtype;
    reservation_record record;
    charged_value bigint := 0;
begin
    select * into request_record
    from everly_private.ai_requests
    where id = p_request_id
    for update;

    if not found then
        raise exception 'request_not_found';
    end if;

    if request_record.status in ('succeeded', 'failed', 'released') then
        return jsonb_build_object(
            'request_id', request_record.id,
            'status', request_record.status,
            'charged_credits', request_record.charged_credits,
            'duplicated', true
        );
    end if;

    if not p_succeeded then
        perform everly_private.release_request_reservations(
            p_request_id, 'failed', coalesce(p_error_code, 'upstream_failed')
        );
        return jsonb_build_object(
            'request_id', p_request_id,
            'status', 'failed',
            'charged_credits', 0,
            'duplicated', false
        );
    end if;

    -- Success: consume the reserved credits. Per-call billing means the charge
    -- equals the reservation total; no usage-based recalculation.
    for reservation_record in
        select reservation.grant_id, reservation.reserved_amount
        from everly_private.credit_reservations reservation
        where reservation.request_id = p_request_id
        for update
    loop
        update everly_private.credit_grants
        set
            remaining_amount = remaining_amount - reservation_record.reserved_amount,
            reserved_amount = greatest(0, reserved_amount - reservation_record.reserved_amount)
        where id = reservation_record.grant_id;

        insert into everly_private.credit_ledger (
            user_id, grant_id, request_id, entry_type, amount, reference, metadata
        )
        values (
            request_record.user_id,
            reservation_record.grant_id,
            p_request_id,
            'deduct',
            -reservation_record.reserved_amount,
            'request:' || p_request_id::text,
            jsonb_build_object(
                'capability', request_record.capability,
                'model_id', request_record.model_id
            )
        );

        charged_value := charged_value + reservation_record.reserved_amount;
    end loop;

    update everly_private.ai_requests
    set
        status = 'succeeded',
        charged_credits = charged_value,
        provider_request_id = coalesce(p_provider_request_id, provider_request_id),
        completed_at = now()
    where id = p_request_id;

    return jsonb_build_object(
        'request_id', p_request_id,
        'status', 'succeeded',
        'charged_credits', charged_value,
        'duplicated', false
    );
end;
$$;

revoke all on function public.cloud_settle_ai_request(uuid, boolean, text, text)
from public, anon, authenticated;
grant execute on function public.cloud_settle_ai_request(uuid, boolean, text, text)
to service_role;

-- ============================================================
-- 7. Release an AI request (service_role)
-- ============================================================

create or replace function public.cloud_release_ai_request(
    p_request_id uuid,
    p_error_code text default null
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
begin
    perform everly_private.release_request_reservations(
        p_request_id, 'released', p_error_code
    );
end;
$$;

revoke all on function public.cloud_release_ai_request(uuid, text)
from public, anon, authenticated;
grant execute on function public.cloud_release_ai_request(uuid, text)
to service_role;

-- ============================================================
-- 8. Expired-grant settlement (lazy, called on state refresh)
-- ============================================================

create or replace function everly_private.settle_expired_credits(
    p_user_id uuid
)
returns bigint
language plpgsql
security definer
set search_path = pg_catalog, public, auth, everly_private
as $$
declare
    grant_record record;
    expired_total bigint := 0;
begin
    if p_user_id is null then
        raise exception 'authentication_required';
    end if;

    perform pg_advisory_xact_lock(
        hashtextextended('everly:' || p_user_id::text, 0)
    );

    for grant_record in
        select credit.id, credit.remaining_amount, credit.expires_at
        from everly_private.credit_grants credit
        where credit.user_id = p_user_id
          and credit.remaining_amount > 0
          and credit.reserved_amount = 0
          and credit.expires_at is not null
          and credit.expires_at <= now()
        order by credit.expires_at, credit.created_at
        for update
    loop
        insert into everly_private.credit_ledger (
            user_id, grant_id, entry_type, amount, reference, metadata, created_at
        )
        values (
            p_user_id,
            grant_record.id,
            'expire',
            -grant_record.remaining_amount,
            'expire:' || grant_record.id::text,
            jsonb_build_object('source', 'automatic_expiry'),
            grant_record.expires_at
        );

        update everly_private.credit_grants
        set remaining_amount = 0, reserved_amount = 0
        where id = grant_record.id;

        expired_total := expired_total + grant_record.remaining_amount;
    end loop;

    return expired_total;
end;
$$;

revoke all on function everly_private.settle_expired_credits(uuid)
from public, anon, authenticated;

commit;
