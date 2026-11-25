begin;

-- Finalization shares begin's per-account lock. Only the first transition
-- from an active request may change grant balances.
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
    request_user_id uuid;
begin
    select user_id into request_user_id from everly_private.ai_requests where id = p_request_id;
    if not found then
        return;
    end if;
    perform pg_advisory_xact_lock(hashtextextended('everly:' || request_user_id::text, 0));

    update everly_private.ai_requests
    set status = p_status, charged_credits = 0, error_code = p_error_code, completed_at = now()
    where id = p_request_id and status in ('reserved', 'streaming');
    if not found then
        return;
    end if;

    update everly_private.credit_grants grant_row
    set reserved_amount = grant_row.reserved_amount - reservation.reserved_amount
    from everly_private.credit_reservations reservation
    where reservation.request_id = p_request_id and reservation.grant_id = grant_row.id;
end;
$$;

revoke all on function everly_private.release_request_reservations(uuid, text, text)
from public, anon, authenticated;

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
    request_user_id uuid;
    reservation_record record;
    charged_value bigint := 0;
begin
    select user_id into request_user_id from everly_private.ai_requests where id = p_request_id;
    if not found then
        raise exception 'request_not_found';
    end if;
    perform pg_advisory_xact_lock(hashtextextended('everly:' || request_user_id::text, 0));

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
    stale_request record;
    expired_total bigint := 0;
begin
    if p_user_id is null then
        raise exception 'authentication_required';
    end if;

    perform pg_advisory_xact_lock(
        hashtextextended('everly:' || p_user_id::text, 0)
    );

    -- Account refresh also recovers reservations if an Edge worker stopped or
    -- a failed begin transaction rolled back its own stale-reservation sweep.
    for stale_request in
        select id
        from everly_private.ai_requests
        where user_id = p_user_id
          and status in ('reserved', 'streaming')
          and reservation_expires_at <= now()
    loop
        perform everly_private.release_request_reservations(stale_request.id, 'released', 'reservation_expired');
    end loop;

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
