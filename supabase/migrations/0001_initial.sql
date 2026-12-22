create extension if not exists pgcrypto;
create table public.profiles(id uuid primary key references auth.users on delete cascade, username text unique not null, display_name text not null, avatar_url text, created_at timestamptz not null default now());
create table public.groups(id uuid primary key default gen_random_uuid(), name text not null, category text not null default 'custom', created_by uuid not null references public.profiles on delete restrict, currency char(3) not null default 'INR', created_at timestamptz not null default now());
create table public.group_members(group_id uuid references public.groups on delete cascade, user_id uuid references public.profiles on delete cascade, role text not null default 'member' check(role in ('admin','member')), joined_at timestamptz not null default now(), primary key(group_id,user_id));
create table public.expenses(id uuid primary key default gen_random_uuid(), group_id uuid not null references public.groups on delete cascade, title text not null, description text, amount_minor bigint not null check(amount_minor>0), currency char(3) not null, paid_by uuid not null references public.profiles on delete restrict, category text not null default 'other', occurred_on date not null default current_date, created_at timestamptz not null default now());
create table public.expense_participants(expense_id uuid references public.expenses on delete cascade, user_id uuid references public.profiles on delete restrict, share_minor bigint not null check(share_minor>=0), primary key(expense_id,user_id));
create table public.settlements(id uuid primary key default gen_random_uuid(), group_id uuid not null references public.groups on delete cascade, payer_id uuid not null references public.profiles, payee_id uuid not null references public.profiles, amount_minor bigint not null check(amount_minor>0), status text not null default 'recorded' check(status in ('pending','recorded','confirmed','partial')), note text, created_at timestamptz not null default now(), check(payer_id<>payee_id));
create table public.trips(id uuid primary key default gen_random_uuid(), group_id uuid not null references public.groups on delete cascade, name text not null, starts_on date, ends_on date, budget_minor bigint check(budget_minor>=0));
create table public.comments(id uuid primary key default gen_random_uuid(), expense_id uuid not null references public.expenses on delete cascade, user_id uuid not null references public.profiles, body text not null check(length(body) between 1 and 2000), created_at timestamptz default now());
create index expenses_group_date on public.expenses(group_id,occurred_on desc);
create index participants_user on public.expense_participants(user_id);
create index group_members_user on public.group_members(user_id,group_id);
do $$ declare t text; begin foreach t in array array['groups','group_members','expenses','expense_participants','settlements','trips','comments'] loop execute format('alter table public.%I enable row level security',t); end loop; end $$;
-- SECURITY DEFINER helpers prevent policies from recursively reading their own
-- protected membership table. All referenced objects are schema-qualified.
create or replace function public.is_group_member(target_group uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public
as $$ select exists(select 1 from public.group_members gm where gm.group_id=target_group and gm.user_id=auth.uid()); $$;
create or replace function public.is_group_admin(target_group uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public
as $$ select exists(select 1 from public.group_members gm where gm.group_id=target_group and gm.user_id=auth.uid() and gm.role='admin'); $$;
revoke all on function public.is_group_member(uuid) from public, anon;
revoke all on function public.is_group_admin(uuid) from public, anon;
grant execute on function public.is_group_member(uuid) to authenticated;
grant execute on function public.is_group_admin(uuid) to authenticated;
create policy "members read groups" on public.groups for select using(public.is_group_member(id));
create policy "signed in create groups" on public.groups for insert with check(created_by=auth.uid());
create policy "members read memberships" on public.group_members for select using(public.is_group_member(group_id));
create policy "admins manage memberships" on public.group_members for all using(public.is_group_admin(group_id)) with check(public.is_group_admin(group_id));
create policy "group members manage expenses" on public.expenses for all using(public.is_group_member(group_id)) with check(public.is_group_member(group_id));
create policy "group members access splits" on public.expense_participants for all using(exists(select 1 from public.expenses e where e.id=expense_id and public.is_group_member(e.group_id))) with check(exists(select 1 from public.expenses e where e.id=expense_id and public.is_group_member(e.group_id)));
create policy "group members manage settlements" on public.settlements for all using(public.is_group_member(group_id)) with check(public.is_group_member(group_id));
create policy "group members manage trips" on public.trips for all using(group_id is not null and public.is_group_member(group_id)) with check(group_id is not null and public.is_group_member(group_id));
create policy "group members manage comments" on public.comments for all using(exists(select 1 from public.expenses e where e.id=expense_id and public.is_group_member(e.group_id))) with check(user_id=auth.uid() and exists(select 1 from public.expenses e where e.id=expense_id and public.is_group_member(e.group_id)));
