-- Supabase multi-user additions. Apply after reviewing in the Supabase SQL editor.
-- This migration is intentionally not executed by the SPLITR app.
create extension if not exists pgcrypto;

alter table public.trips alter column group_id drop not null;
alter table public.trips add column if not exists destination text not null default '';
alter table public.trips add column if not exists description text not null default '';
alter table public.trips add column if not exists created_by uuid references public.profiles(id) on delete set null;
alter table public.trips add column if not exists created_at timestamptz not null default now();
alter table public.expenses alter column group_id drop not null;
alter table public.expenses add column if not exists trip_id uuid references public.trips(id) on delete cascade;
alter table public.settlements alter column group_id drop not null;
alter table public.settlements add column if not exists trip_id uuid references public.trips(id) on delete cascade;
alter table public.expenses add constraint expenses_one_parent check ((group_id is not null)::int + (trip_id is not null)::int = 1);
alter table public.settlements add constraint settlements_one_parent check ((group_id is not null)::int + (trip_id is not null)::int = 1);
create index if not exists expenses_trip_date on public.expenses(trip_id, occurred_on desc) where trip_id is not null;
create index if not exists settlements_trip_created on public.settlements(trip_id, created_at desc) where trip_id is not null;

create table public.trip_members (
  trip_id uuid not null references public.trips(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('admin','member')),
  joined_at timestamptz not null default now(),
  primary key (trip_id,user_id)
);
create index trip_members_user_idx on public.trip_members(user_id,trip_id);

create table public.group_invitations (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.groups(id) on delete cascade,
  token_hash text not null unique,
  created_by uuid not null references public.profiles(id) on delete cascade,
  expires_at timestamptz not null,
  max_uses integer not null default 1 check (max_uses > 0),
  uses integer not null default 0 check (uses >= 0 and uses <= max_uses),
  revoked_at timestamptz,
  created_at timestamptz not null default now()
);
create index group_invitations_group_idx on public.group_invitations(group_id);

-- A group creator is automatically made its first administrator. The trigger is
-- security-definer so initial membership can be created without weakening RLS.
create or replace function public.add_group_creator_membership()
returns trigger language plpgsql security definer set search_path = pg_catalog, public
as $$ begin
  insert into public.group_members(group_id,user_id,role) values(new.id,new.created_by,'admin')
  on conflict (group_id,user_id) do nothing;
  return new;
end $$;
drop trigger if exists groups_add_creator_membership on public.groups;
create trigger groups_add_creator_membership after insert on public.groups
for each row execute function public.add_group_creator_membership();

alter table public.trip_members enable row level security;
alter table public.group_invitations enable row level security;

-- Trip membership checks use definer helpers so policies never query the
-- trip_members table through its own RLS policy.
create or replace function public.is_trip_member(target_trip uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public
as $$ select exists(select 1 from public.trip_members tm where tm.trip_id=target_trip and tm.user_id=auth.uid()); $$;
create or replace function public.is_trip_admin(target_trip uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public
as $$ select exists(select 1 from public.trip_members tm where tm.trip_id=target_trip and tm.user_id=auth.uid() and tm.role='admin'); $$;
revoke all on function public.is_trip_member(uuid) from public, anon;
revoke all on function public.is_trip_admin(uuid) from public, anon;
grant execute on function public.is_trip_member(uuid) to authenticated;
grant execute on function public.is_trip_admin(uuid) to authenticated;

create policy trip_member_reads_trip on public.trips for select using (
  (group_id is not null and public.is_group_member(group_id)) or public.is_trip_member(id)
);
create policy trip_creator_inserts_trip on public.trips for insert with check(created_by=auth.uid());
create policy trip_admin_updates_trip on public.trips for update using(public.is_trip_admin(id)) with check(public.is_trip_admin(id));
create policy trip_admin_deletes_trip on public.trips for delete using(public.is_trip_admin(id));
create policy trip_members_read_memberships on public.trip_members for select using(public.is_trip_member(trip_id));
create policy trip_admin_manage_members on public.trip_members for all using(public.is_trip_admin(trip_id)) with check(public.is_trip_admin(trip_id));
create policy trip_members_read_expenses on public.expenses for select using(trip_id is not null and public.is_trip_member(trip_id));
create policy trip_members_write_expenses on public.expenses for all using(trip_id is not null and public.is_trip_member(trip_id)) with check(trip_id is not null and public.is_trip_member(trip_id));
create policy trip_members_read_splits on public.expense_participants for select using(exists(select 1 from public.expenses e where e.id=expense_id and e.trip_id is not null and public.is_trip_member(e.trip_id)));
create policy trip_members_write_splits on public.expense_participants for all using(exists(select 1 from public.expenses e where e.id=expense_id and e.trip_id is not null and public.is_trip_member(e.trip_id))) with check(exists(select 1 from public.expenses e where e.id=expense_id and e.trip_id is not null and public.is_trip_member(e.trip_id)));
create policy trip_members_access_settlements on public.settlements for all using(trip_id is not null and public.is_trip_member(trip_id)) with check(trip_id is not null and public.is_trip_member(trip_id));
create policy admins_manage_group_invitations on public.group_invitations for all using(exists(select 1 from public.group_members gm where gm.group_id=group_invitations.group_id and gm.user_id=auth.uid() and gm.role='admin')) with check(exists(select 1 from public.group_members gm where gm.group_id=group_invitations.group_id and gm.user_id=auth.uid() and gm.role='admin'));
