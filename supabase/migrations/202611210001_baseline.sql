-- Everly backend baseline: schema, profiles, credit ledger, subscriptions,
-- store catalog and per-tier feature limits.
--
-- Structure follows the 月知遥 (YueZhiyao) project's proven layout:
--   * private schema `everly_private` holds tables only server-side RPCs touch;
--   * `public` exposes views / RPCs the authenticated client may call;
--   * every credit mutation goes through security-definer RPCs with an
--     idempotency reference, so the client can never write balances directly.

begin;

-- ============================================================
-- 1. Private schema
-- ============================================================

create schema if not exists everly_private;

-- ============================================================
-- 2. Profiles (public: client reads/writes its own row via RLS)
-- ============================================================

create table if not exists public.profiles (
    id uuid primary key references auth.users (id) on delete cascade,
    nickname text not null default '' check (char_length(nickname) between 1 and 30),
    avatar_url text,
    -- Everly-specific profile fields, synced from the local profile editor.
    preferred_address text check (char_length(preferred_address) <= 30),
    interaction_pace text check (char_length(interaction_pace) <= 60),
    interests text check (char_length(interests) <= 400),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

drop policy if exists "profiles_select_own" on public.profiles;
create policy "profiles_select_own"
    on public.profiles for select
    to authenticated
    using (auth.uid() = id);

drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own"
    on public.profiles for insert
    to authenticated
    with check (auth.uid() = id);

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own"
    on public.profiles for update
    to authenticated
    using (auth.uid() = id)
    with check (auth.uid() = id);

-- Keep updated_at current on direct client writes.
create or replace function public.touch_profile_updated_at()
returns trigger
language plpgsql
as $$
begin
    new.updated_at = now();
    return new;
end;
$$;

drop trigger if exists on_profile_updated on public.profiles;
create trigger on_profile_updated
before update on public.profiles
for each row
execute function public.touch_profile_updated_at();

-- ============================================================
-- 3. Credit ledger (private)
-- ============================================================

-- One row per grant (signup bonus, subscription grant, purchase).
-- `source_reference` is unique per (user, source_reference) so grants are
-- naturally idempotent: replaying the same checkout event cannot double-issue.
create table if not exists everly_private.credit_grants (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users (id) on delete cascade,
    grant_type text not null check (grant_type in ('signup', 'subscription', 'purchase', 'promotion', 'refund')),
    original_amount bigint not null check (original_amount > 0),
    remaining_amount bigint not null check (remaining_amount >= 0),
    reserved_amount bigint not null default 0 check (reserved_amount >= 0),
    check (remaining_amount >= reserved_amount),
    -- Subscription grants expire with the subscription month; other kinds are
    -- permanent for now (signup bonus, purchased credits).
    expires_at timestamptz,
    source_reference text not null,
    metadata jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now(),
    unique (user_id, source_reference)
);

create index if not exists credit_grants_user_idx
    on everly_private.credit_grants (user_id, expires_at, created_at);

-- Per-request reservation rows (prevents double-charge when a request is
-- retried concurrently; mirrors 月知遥 credit_reservations).
create table if not exists everly_private.credit_reservations (
    id uuid primary key default gen_random_uuid(),
    request_id uuid not null,
    grant_id uuid not null references everly_private.credit_grants (id) on delete cascade,
    reserved_amount bigint not null check (reserved_amount > 0),
    created_at timestamptz not null default now(),
    unique (request_id, grant_id)
);

create index if not exists credit_reservations_request_idx
    on everly_private.credit_reservations (request_id);

-- Immutable statement of every balance change.
create table if not exists everly_private.credit_ledger (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users (id) on delete cascade,
    grant_id uuid references everly_private.credit_grants (id) on delete set null,
    request_id uuid,
    entry_type text not null check (entry_type in ('grant', 'deduct', 'expire', 'refund', 'adjustment')),
    amount bigint not null check (amount <> 0),
    reference text not null,
    metadata jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now()
);

create index if not exists credit_ledger_user_idx
    on everly_private.credit_ledger (user_id, created_at desc);

-- AI usage records (one row per billable call).
create table if not exists everly_private.ai_requests (
    id uuid primary key default gen_random_uuid(),
    request_key text not null,
    user_id uuid not null references auth.users (id) on delete cascade,
    capability text not null check (capability in ('chat', 'vision', 'image')),
    model_id text not null default '',
    status text not null default 'reserved'
        check (status in ('reserved', 'streaming', 'succeeded', 'failed', 'released')),
    charged_credits bigint not null default 0,
    provider_request_id text,
    error_code text,
    reservation_expires_at timestamptz,
    started_at timestamptz not null default now(),
    completed_at timestamptz,
    unique (user_id, request_key)
);

create index if not exists ai_requests_user_idx
    on everly_private.ai_requests (user_id, started_at desc);

-- ============================================================
-- 4. Subscriptions (private)
-- ============================================================

create table if not exists everly_private.subscription_plans (
    id uuid primary key default gen_random_uuid(),
    code text not null unique check (code in ('free', 'base', 'pro', 'ultra')),
    display_name text not null,
    sort_order integer not null default 0,
    -- Credits granted immediately on each subscription month.
    monthly_grant_credits bigint not null default 0 check (monthly_grant_credits >= 0),
    active boolean not null default true,
    created_at timestamptz not null default now()
);

create table if not exists everly_private.user_subscriptions (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null unique references auth.users (id) on delete cascade,
    plan_id uuid not null references everly_private.subscription_plans (id),
    status text not null default 'active' check (status in ('trialing', 'active', 'past_due', 'expired')),
    current_period_start timestamptz not null default now(),
    current_period_end timestamptz not null,
    cancel_at_period_end boolean not null default false,
    scheduled_plan_id uuid references everly_private.subscription_plans (id),
    next_credit_grant_at timestamptz,
    source text not null default 'simulator' check (source in ('simulator', 'store')),
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

create index if not exists user_subscriptions_plan_idx
    on everly_private.user_subscriptions (plan_id);

-- Idempotency log for every subscription / store mutation.
create table if not exists everly_private.subscription_events (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users (id) on delete cascade,
    event_key text not null,
    action text not null,
    payload jsonb not null default '{}'::jsonb,
    created_at timestamptz not null default now(),
    unique (event_key)
);

-- ============================================================
-- 5. Store catalog (private)
-- ============================================================

create table if not exists everly_private.store_catalog (
    product_code text not null,
    item_kind text not null check (item_kind in ('subscription', 'credits')),
    unit text not null check (unit in ('monthly', 'annual', 'one_time')),
    price_cny numeric not null check (price_cny >= 0),
    credits bigint check (credits is null or credits >= 1),
    display_order integer not null default 0,
    enabled boolean not null default true,
    primary key (product_code, unit)
);

-- ============================================================
-- 6. Feature limits per tier (private)
-- ============================================================

-- Effective limits are resolved server-side; the client renders them.
create table if not exists everly_private.tier_limits (
    plan_code text not null references everly_private.subscription_plans (code) on delete cascade,
    -- null means unlimited.
    max_characters integer check (max_characters is null or max_characters >= 0),
    max_conversations_per_character integer check (max_conversations_per_character is null or max_conversations_per_character >= 0),
    large_document_parsing boolean not null default false,
    -- null = unlimited autonomous interactions per day.
    daily_autonomous_interactions integer check (daily_autonomous_interactions is null or daily_autonomous_interactions >= 0),
    primary key (plan_code)
);

-- ============================================================
-- 7. Seed data (plans, limits, catalog)
-- ============================================================

insert into everly_private.subscription_plans (code, display_name, sort_order, monthly_grant_credits)
values
    ('free',  'Free',  0, 0),
    ('base',  'Base',  1, 200),
    ('pro',   'Pro',   2, 500),
    ('ultra', 'Ultra', 3, 1200)
on conflict (code) do update
    set display_name = excluded.display_name,
        sort_order = excluded.sort_order,
        monthly_grant_credits = excluded.monthly_grant_credits;

insert into everly_private.tier_limits (
    plan_code, max_characters, max_conversations_per_character,
    large_document_parsing, daily_autonomous_interactions
)
values
    -- Free: 3 characters, 1 conversation each, no large document parsing,
    -- 10 autonomous interactions per day.
    ('free',  3,    1,    false, 10),
    ('base',  10,   3,    false, 30),
    ('pro',   23,   6,    true,  60),
    ('ultra', null, null, true,  null)
on conflict (plan_code) do update
    set max_characters = excluded.max_characters,
        max_conversations_per_character = excluded.max_conversations_per_character,
        large_document_parsing = excluded.large_document_parsing,
        daily_autonomous_interactions = excluded.daily_autonomous_interactions;

-- Prices confirmed with the product owner (2026-11-21):
--   monthly Base 69 / Pro 129 / Ultra 239 CNY;
--   annual ≈ monthly × 8.5 → 587 / 1097 / 2032 CNY;
--   credit packs: 1 CNY = 10 credits.
insert into everly_private.store_catalog
        (product_code, item_kind, unit, price_cny, credits, display_order)
values
    ('base',           'subscription', 'monthly',  69,      null, 1),
    ('pro',            'subscription', 'monthly',  129,     null, 2),
    ('ultra',          'subscription', 'monthly',  239,     null, 3),
    ('base',           'subscription', 'annual',   587,     null, 4),
    ('pro',            'subscription', 'annual',   1097,    null, 5),
    ('ultra',          'subscription', 'annual',   2032,    null, 6),
    ('credits-60',     'credits',      'one_time', 6,       60,    7),
    ('credits-300',    'credits',      'one_time', 30,      300,   8),
    ('credits-680',    'credits',      'one_time', 68,      680,   9),
    ('credits-1280',   'credits',      'one_time', 128,     1280,  10)
on conflict (product_code, unit) do update
    set price_cny = excluded.price_cny,
        credits = excluded.credits,
        display_order = excluded.display_order;

commit;
