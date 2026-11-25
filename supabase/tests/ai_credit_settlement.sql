begin;

insert into auth.users (id, email)
values ('4442bf15-0807-4a45-9c34-f014eac81001', 'ai-credits@example.test');

do $$
declare
    actor constant uuid := '4442bf15-0807-4a45-9c34-f014eac81001';
    first_request uuid;
    second_request uuid;
    stale_request uuid;
    result jsonb;
begin
    update everly_private.ai_pricing
    set credits_per_call = case capability when 'chat' then 1 when 'vision' then 2 else 10 end;
    first_request := (public.cloud_begin_ai_request(actor, 'chat', 'fixture:first') ->> 'request_id')::uuid;
    second_request := (public.cloud_begin_ai_request(actor, 'vision', 'fixture:second') ->> 'request_id')::uuid;
    perform public.cloud_release_ai_request(first_request, 'upstream_failed');
    perform public.cloud_release_ai_request(first_request, 'duplicate_release');
    if (select sum(reserved_amount) from everly_private.credit_grants where user_id = actor) is distinct from 2::numeric then
        raise exception 'Repeated release changed another request reservation';
    end if;
    begin
        perform public.cloud_begin_ai_request(actor, 'vision', 'fixture:second');
        raise exception 'Duplicate request accepted';
    exception when raise_exception then
        if sqlerrm <> 'duplicate_request_key' then raise; end if;
    end;

    result := public.cloud_settle_ai_request(second_request);
    if result ->> 'charged_credits' is distinct from '2' then
        raise exception 'Vision charge was not two credits';
    end if;
    result := public.cloud_settle_ai_request(second_request);
    if result ->> 'duplicated' is distinct from 'true' then
        raise exception 'Settlement is not idempotent';
    end if;
    perform public.cloud_release_ai_request(second_request, 'late_release');
    if (select count(*) from everly_private.credit_ledger where request_id = second_request and entry_type = 'deduct') <> 1 then
        raise exception 'Expected exactly one deduction';
    end if;

    stale_request := (public.cloud_begin_ai_request(actor, 'image', 'fixture:stale') ->> 'request_id')::uuid;
    begin
        perform public.cloud_begin_ai_request(actor, 'image', 'fixture:insufficient');
        raise exception 'Insufficient balance accepted';
    exception when raise_exception then
        if sqlerrm <> 'insufficient_credits' then raise; end if;
    end;
    update everly_private.ai_requests set reservation_expires_at = now() - interval '1 second' where id = stale_request;
    result := everly_private.build_account_state(actor);
    if result #>> '{credits,available}' is distinct from '18' or result #>> '{credits,reserved}' is distinct from '0' then
        raise exception 'Account refresh did not recover the stale reservation';
    end if;
    result := public.cloud_settle_ai_request(stale_request);
    if result ->> 'status' is distinct from 'released' then
        raise exception 'Settling a released request changed its outcome';
    end if;
end;
$$;

rollback;
