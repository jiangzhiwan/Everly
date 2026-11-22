begin;

-- Prevent signups from slipping between the historical backfill and trigger installation.
lock table auth.users in share row exclusive mode;

create table everly_private.account_uids (
    user_id uuid primary key references auth.users(id) on delete cascade,
    uid integer generated always as identity (start with 1000000 maxvalue 9999999 no cycle) unique,
    constraint account_uid_seven_digits check (uid between 1000000 and 9999999)
);
alter table everly_private.account_uids enable row level security;
revoke all on everly_private.account_uids from public, anon, authenticated;

insert into everly_private.account_uids (user_id)
select id from auth.users order by created_at, id;

create function everly_private.assign_account_uid()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into everly_private.account_uids (user_id) values (new.id);
    return new;
end;
$$;
revoke all on function everly_private.assign_account_uid() from public, anon, authenticated;

create trigger on_auth_user_created_uid
after insert on auth.users
for each row execute function everly_private.assign_account_uid();

create function public.get_my_uid()
returns integer
language sql stable security definer
set search_path = ''
as $$
    select uid from everly_private.account_uids where user_id = (select auth.uid());
$$;
revoke all on function public.get_my_uid() from public, anon, authenticated;
grant execute on function public.get_my_uid() to authenticated;

-- Only the login function's service role can resolve a UID to the current email.
create function public.resolve_uid_login_email(p_uid integer)
returns text
language sql stable security definer
set search_path = ''
as $$
    select u.email
    from everly_private.account_uids a
    join auth.users u on u.id = a.user_id
    where a.uid = p_uid and u.is_sso_user is not true;
$$;
revoke all on function public.resolve_uid_login_email(integer) from public, anon, authenticated;
grant execute on function public.resolve_uid_login_email(integer) to service_role;

commit;
