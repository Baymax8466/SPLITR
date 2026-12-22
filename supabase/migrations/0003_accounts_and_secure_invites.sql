-- SPLITR account and invitation hardening.
-- Apply after 0001_initial.sql and 0002_multi_user_trips_invites.sql.
-- This file is prepared for review only; the application never executes migrations.

create or replace function public.handle_new_user_profile()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  display_name_value text;
  username_value text;
begin
  display_name_value := coalesce(nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''), split_part(new.email, '@', 1), 'SPLITR member');
  username_value := lower(regexp_replace(split_part(coalesce(new.email, new.id::text), '@', 1), '[^a-zA-Z0-9_]+', '-', 'g')) || '-' || left(new.id::text, 8);
  insert into public.profiles(id, username, display_name)
  values(new.id, username_value, display_name_value)
  on conflict (id) do update set display_name = excluded.display_name;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_profile on auth.users;
create trigger on_auth_user_created_profile
after insert on auth.users
for each row execute function public.handle_new_user_profile();

alter table public.profiles enable row level security;
drop policy if exists profiles_select_self on public.profiles;
drop policy if exists profiles_update_self on public.profiles;
create policy profiles_select_self on public.profiles for select to authenticated using(id = auth.uid());
create policy profiles_update_self on public.profiles for update to authenticated using(id = auth.uid()) with check(id = auth.uid());

-- SECURITY DEFINER membership helpers avoid recursive policies on group_members.
insert into public.group_members(group_id,user_id,role)
select g.id,g.created_by,'admin' from public.groups g where g.created_by is not null
on conflict(group_id,user_id) do update set role='admin';

create or replace function public.is_group_member(target_group uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public
as $$ select exists(select 1 from public.group_members gm where gm.group_id = target_group and gm.user_id = auth.uid()); $$;

create or replace function public.is_group_admin(target_group uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public
as $$ select exists(select 1 from public.group_members gm where gm.group_id = target_group and gm.user_id = auth.uid() and gm.role = 'admin'); $$;

revoke all on function public.is_group_member(uuid) from public, anon;
revoke all on function public.is_group_admin(uuid) from public, anon;
grant execute on function public.is_group_member(uuid) to authenticated;
grant execute on function public.is_group_admin(uuid) to authenticated;

create or replace function public.is_trip_member(target_trip uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public
as $$ select exists(select 1 from public.trip_members tm where tm.trip_id = target_trip and tm.user_id = auth.uid()); $$;

create or replace function public.is_trip_admin(target_trip uuid)
returns boolean language sql stable security definer set search_path = pg_catalog, public
as $$ select exists(select 1 from public.trip_members tm where tm.trip_id = target_trip and tm.user_id = auth.uid() and tm.role = 'admin'); $$;
revoke all on function public.is_trip_member(uuid) from public, anon;
revoke all on function public.is_trip_admin(uuid) from public, anon;
grant execute on function public.is_trip_member(uuid) to authenticated;
grant execute on function public.is_trip_admin(uuid) to authenticated;

create or replace function public.add_trip_creator_membership()
returns trigger language plpgsql security definer set search_path = pg_catalog, public
as $$ begin
  if new.created_by is not null then
    insert into public.trip_members(trip_id, user_id, role) values(new.id, new.created_by, 'admin')
    on conflict (trip_id, user_id) do nothing;
  end if;
  return new;
end $$;
drop trigger if exists trips_add_creator_membership on public.trips;
create trigger trips_add_creator_membership after insert on public.trips
for each row execute function public.add_trip_creator_membership();
-- Convert legacy Trip-category groups that had no trip row yet.
insert into public.trips(group_id,name,created_by)
select g.id,g.name,g.created_by from public.groups g
where g.category='Trip' and not exists(select 1 from public.trips t where t.group_id=g.id);
-- Existing trips created under the original group-linked model inherit group members.
insert into public.trip_members(trip_id,user_id,role)
select t.id,gm.user_id,gm.role from public.trips t join public.group_members gm on gm.group_id=t.group_id
where t.group_id is not null on conflict (trip_id,user_id) do nothing;
-- The earlier prototype stored trip transactions on groups categorized "Trip".
-- Refuse ambiguous legacy mappings instead of moving money unpredictably when
-- multiple trip rows reference a single legacy group.
do $$
begin
  if exists(
    select 1 from public.groups g join public.trips t on t.group_id=g.id
    where g.category='Trip' group by g.id having count(*) > 1
  ) then
    raise exception 'Legacy Trip group maps to multiple trips; resolve duplicate trip rows before applying migration 0003';
  end if;
end $$;
-- Move only those linked transactions to the independent trip ledger.
update public.expenses e set trip_id=t.id,group_id=null
from public.trips t join public.groups g on g.id=t.group_id
where e.group_id=g.id and g.category='Trip' and (select count(*) from public.trips tx where tx.group_id=g.id)=1;
update public.settlements s set trip_id=t.id,group_id=null
from public.trips t join public.groups g on g.id=t.group_id
where s.group_id=g.id and g.category='Trip' and (select count(*) from public.trips tx where tx.group_id=g.id)=1;

drop policy if exists "members read groups" on public.groups;
create policy groups_read_for_members on public.groups for select to authenticated using(public.is_group_member(id));
drop policy if exists "signed in create groups" on public.groups;
create policy groups_create_by_owner on public.groups for insert to authenticated with check(created_by = auth.uid());
create policy groups_admin_update on public.groups for update to authenticated using(public.is_group_admin(id)) with check(public.is_group_admin(id));
create policy groups_admin_delete on public.groups for delete to authenticated using(public.is_group_admin(id));

drop policy if exists "members read memberships" on public.group_members;
drop policy if exists "admins manage memberships" on public.group_members;
create policy group_members_read_for_members on public.group_members for select to authenticated using(public.is_group_member(group_id));
create policy group_members_admin_manage on public.group_members for all to authenticated
using(public.is_group_admin(group_id)) with check(public.is_group_admin(group_id));

drop policy if exists admins_manage_group_invitations on public.group_invitations;
create policy group_admins_read_invites on public.group_invitations for select to authenticated using(public.is_group_admin(group_id));

drop policy if exists trip_members_read_memberships on public.trip_members;
drop policy if exists trip_admin_manage_members on public.trip_members;
create policy trip_members_read_for_members on public.trip_members for select to authenticated using(public.is_trip_member(trip_id));
create policy trip_admins_manage_members on public.trip_members for all to authenticated
using(public.is_trip_admin(trip_id)) with check(public.is_trip_admin(trip_id));

drop policy if exists trip_member_reads_trip on public.trips;
drop policy if exists trip_creator_inserts_trip on public.trips;
drop policy if exists trip_admin_updates_trip on public.trips;
drop policy if exists trip_admin_deletes_trip on public.trips;
create policy trip_members_read_trips on public.trips for select to authenticated using(public.is_trip_member(id) or (group_id is not null and public.is_group_member(group_id)));
create policy trip_creators_create_trips on public.trips for insert to authenticated
with check(created_by = auth.uid() and (group_id is null or public.is_group_admin(group_id)));
create policy trip_admins_update_trips on public.trips for update to authenticated using(public.is_trip_admin(id)) with check(public.is_trip_admin(id));
create policy trip_admins_delete_trips on public.trips for delete to authenticated using(public.is_trip_admin(id));

drop policy if exists trip_members_read_expenses on public.expenses;
drop policy if exists trip_members_write_expenses on public.expenses;
create policy trip_members_manage_expenses on public.expenses for all to authenticated
using(trip_id is not null and public.is_trip_member(trip_id))
with check(trip_id is not null and public.is_trip_member(trip_id));
drop policy if exists trip_members_read_splits on public.expense_participants;
drop policy if exists trip_members_write_splits on public.expense_participants;
create policy trip_members_manage_splits on public.expense_participants for all to authenticated
using(exists(select 1 from public.expenses e where e.id = expense_id and e.trip_id is not null and public.is_trip_member(e.trip_id)))
with check(exists(select 1 from public.expenses e where e.id = expense_id and e.trip_id is not null and public.is_trip_member(e.trip_id)));
drop policy if exists trip_members_access_settlements on public.settlements;
create policy trip_members_manage_settlements on public.settlements for all to authenticated
using(trip_id is not null and public.is_trip_member(trip_id))
with check(trip_id is not null and public.is_trip_member(trip_id));

drop policy if exists "group members manage expenses" on public.expenses;
create policy group_members_manage_expenses on public.expenses for all to authenticated
using(group_id is not null and public.is_group_member(group_id))
with check(group_id is not null and public.is_group_member(group_id));
drop policy if exists "group members access splits" on public.expense_participants;
create policy group_members_access_splits on public.expense_participants for all to authenticated
using(exists(select 1 from public.expenses e where e.id = expense_id and e.group_id is not null and public.is_group_member(e.group_id)))
with check(exists(select 1 from public.expenses e where e.id = expense_id and e.group_id is not null and public.is_group_member(e.group_id)));
drop policy if exists "group members manage settlements" on public.settlements;
create policy group_members_manage_settlements on public.settlements for all to authenticated
using(group_id is not null and public.is_group_member(group_id))
with check(group_id is not null and public.is_group_member(group_id));

-- Invitations contain only a SHA-256 digest in the database. The one-time raw
-- token is returned to the admin at creation and is never available for reread.
create or replace function public.create_group_invitation(target_group uuid, lifetime interval default interval '7 days', uses_limit integer default 25)
returns table(invitation_id uuid, invitation_token text, expires_at timestamptz)
language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare raw_token text; new_id uuid; expiry timestamptz;
begin
  if auth.uid() is null or not public.is_group_admin(target_group) then
    raise exception 'Only a group administrator can create invitations' using errcode = '42501';
  end if;
  if lifetime is null or lifetime <= interval '0 seconds' or lifetime > interval '30 days' then raise exception 'Invitation expiry must be within 30 days'; end if;
  if uses_limit is null or uses_limit < 1 or uses_limit > 500 then raise exception 'Invitation use limit must be between 1 and 500'; end if;
  raw_token := encode(gen_random_bytes(32), 'hex');
  expiry := now() + lifetime;
  insert into public.group_invitations(group_id, token_hash, created_by, expires_at, max_uses)
    values(target_group, encode(digest(raw_token, 'sha256'), 'hex'), auth.uid(), expiry, uses_limit)
    returning id into new_id;
  return query select new_id, raw_token, expiry;
end $$;

create or replace function public.join_group_with_invitation(raw_token text)
returns uuid language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare invitation public.group_invitations%rowtype;
begin
  if auth.uid() is null then raise exception 'Sign in before joining a group' using errcode = '42501'; end if;
  if raw_token is null or length(raw_token) < 32 or length(raw_token) > 256 then raise exception 'Invitation is invalid or expired'; end if;
  select * into invitation from public.group_invitations gi
    where gi.token_hash = encode(digest(raw_token, 'sha256'), 'hex')
    for update;
  if not found or invitation.revoked_at is not null or invitation.expires_at <= now() or invitation.uses >= invitation.max_uses then
    raise exception 'Invitation is invalid, expired, revoked, or fully used';
  end if;
  if exists(select 1 from public.group_members gm where gm.group_id=invitation.group_id and gm.user_id=auth.uid()) then return invitation.group_id; end if;
  insert into public.group_members(group_id, user_id, role)
    values(invitation.group_id, auth.uid(), 'member') on conflict (group_id, user_id) do nothing;
  if not exists(select 1 from public.group_members gm where gm.group_id = invitation.group_id and gm.user_id = auth.uid()) then
    raise exception 'Could not join group';
  end if;
  update public.group_invitations set uses = uses + 1 where id = invitation.id;
  return invitation.group_id;
end $$;

create or replace function public.revoke_group_invitation(target_invitation uuid)
returns void language plpgsql security definer set search_path = pg_catalog, public
as $$
begin
  update public.group_invitations gi set revoked_at = now()
  where gi.id = target_invitation and gi.revoked_at is null and public.is_group_admin(gi.group_id);
  if not found then raise exception 'Invitation not found or permission denied' using errcode = '42501'; end if;
end $$;

revoke all on function public.create_group_invitation(uuid, interval, integer) from public, anon;
revoke all on function public.join_group_with_invitation(text) from public, anon;
revoke all on function public.revoke_group_invitation(uuid) from public, anon;
grant execute on function public.create_group_invitation(uuid, interval, integer) to authenticated;
grant execute on function public.join_group_with_invitation(text) to authenticated;
grant execute on function public.revoke_group_invitation(uuid) to authenticated;

-- Supabase Realtime publication may not be present in local Postgres. Add the
-- tables only when the managed publication exists; clients still need to opt in.
do $$
begin
  if exists(select 1 from pg_publication where pubname = 'supabase_realtime') then
    if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='groups') then alter publication supabase_realtime add table public.groups; end if;
    if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='group_members') then alter publication supabase_realtime add table public.group_members; end if;
    if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='expenses') then alter publication supabase_realtime add table public.expenses; end if;
    if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='expense_participants') then alter publication supabase_realtime add table public.expense_participants; end if;
    if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='settlements') then alter publication supabase_realtime add table public.settlements; end if;
  end if;
end $$;
