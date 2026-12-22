-- Atomic cloud writes and shared profile names. Apply after 0003.
-- Prepared for review; not run against the remote Supabase project by the app.

alter table public.expenses add column if not exists version integer not null default 1;
alter table public.expenses add column if not exists updated_at timestamptz not null default now();
alter table public.settlements add column if not exists confirmed_at timestamptz;
alter table public.settlements add column if not exists confirmed_by uuid references public.profiles(id) on delete set null;
alter table public.groups add column if not exists description text not null default '';
alter table public.groups add column if not exists starts_on date;
alter table public.groups add column if not exists ends_on date;
do $$ begin
  if not exists(select 1 from pg_constraint where conrelid='public.groups'::regclass and conname='groups_date_range_check') then
    alter table public.groups add constraint groups_date_range_check check (starts_on is null or ends_on is null or ends_on >= starts_on);
  end if;
  if not exists(select 1 from pg_constraint where conrelid='public.trips'::regclass and conname='trips_date_range_check') then
    alter table public.trips add constraint trips_date_range_check check (starts_on is null or ends_on is null or ends_on >= starts_on);
  end if;
end $$;
alter table public.group_invitations alter column group_id drop not null;
alter table public.group_invitations add column if not exists trip_id uuid references public.trips(id) on delete cascade;
do $$ begin
  if not exists(select 1 from pg_constraint where conrelid='public.group_invitations'::regclass and conname='group_invitations_one_parent') then
    alter table public.group_invitations add constraint group_invitations_one_parent check ((group_id is not null)::integer + (trip_id is not null)::integer = 1);
  end if;
end $$;
create index if not exists group_invitations_trip_idx on public.group_invitations(trip_id) where trip_id is not null;
create index if not exists settlements_group_created_idx on public.settlements(group_id,created_at desc) where group_id is not null;
create index if not exists expenses_group_payer_date_idx on public.expenses(group_id,paid_by,occurred_on desc) where group_id is not null;
create index if not exists expenses_trip_payer_date_idx on public.expenses(trip_id,paid_by,occurred_on desc) where trip_id is not null;

drop policy if exists profiles_select_self on public.profiles;
drop policy if exists profiles_read_self_or_shared_group on public.profiles;
create policy profiles_read_self_or_shared_group on public.profiles for select to authenticated using (
  id = auth.uid() or exists(select 1 from public.group_members other where other.user_id = profiles.id and public.is_group_member(other.group_id))
  or exists(select 1 from public.trip_members other_trip where other_trip.user_id = profiles.id and public.is_trip_member(other_trip.trip_id))
);
insert into public.profiles(id,username,display_name)
select u.id, lower(regexp_replace(split_part(coalesce(u.email,u.id::text),'@',1),'[^a-zA-Z0-9_]+','-','g')) || '-' || left(u.id::text,8), coalesce(nullif(trim(u.raw_user_meta_data->>'display_name'),''),split_part(coalesce(u.email,'SPLITR member'),'@',1))
from auth.users u on conflict(id) do nothing;

drop policy if exists group_admins_read_invites on public.group_invitations;
drop policy if exists admins_read_invitations on public.group_invitations;
create policy admins_read_invitations on public.group_invitations for select to authenticated using(
  (group_id is not null and public.is_group_admin(group_id)) or (trip_id is not null and public.is_trip_admin(trip_id))
);

drop policy if exists group_members_admin_manage on public.group_members;
create policy group_members_admin_manage on public.group_members for delete to authenticated using(
  public.is_group_admin(group_id) and user_id <> auth.uid()
  and not exists(select 1 from public.expenses e where e.group_id=group_members.group_id and (e.paid_by=group_members.user_id or exists(select 1 from public.expense_participants ep where ep.expense_id=e.id and ep.user_id=group_members.user_id)))
  and not exists(select 1 from public.settlements st where st.group_id=group_members.group_id and (st.payer_id=group_members.user_id or st.payee_id=group_members.user_id))
);

drop policy if exists trip_admins_manage_members on public.trip_members;
create policy trip_admins_delete_members on public.trip_members for delete to authenticated using(
  public.is_trip_admin(trip_id) and user_id <> auth.uid()
  and not exists(select 1 from public.expenses e where e.trip_id=trip_members.trip_id and (e.paid_by=trip_members.user_id or exists(select 1 from public.expense_participants ep where ep.expense_id=e.id and ep.user_id=trip_members.user_id)))
  and not exists(select 1 from public.settlements st where st.trip_id=trip_members.trip_id and (st.payer_id=trip_members.user_id or st.payee_id=trip_members.user_id))
);

drop policy if exists groups_admin_delete on public.groups;
create policy groups_admin_delete_empty_only on public.groups for delete to authenticated using(
  public.is_group_admin(id)
  and not exists(select 1 from public.expenses e where e.group_id=groups.id)
  and not exists(select 1 from public.settlements st where st.group_id=groups.id)
);
drop policy if exists trip_admins_delete_trips on public.trips;
create policy trip_admins_delete_empty_only on public.trips for delete to authenticated using(
  public.is_trip_admin(id)
  and not exists(select 1 from public.expenses e where e.trip_id=trips.id)
  and not exists(select 1 from public.settlements st where st.trip_id=trips.id)
);

-- Financial writes go through transactional RPCs to preserve exact splits,
-- versions, and consistent balance/settlement ordering.
drop policy if exists group_members_manage_expenses on public.expenses;
drop policy if exists trip_members_manage_expenses on public.expenses;
create policy shared_member_read_expenses on public.expenses for select to authenticated using(
  (group_id is not null and public.is_group_member(group_id)) or (trip_id is not null and public.is_trip_member(trip_id))
);
drop policy if exists group_members_access_splits on public.expense_participants;
drop policy if exists trip_members_manage_splits on public.expense_participants;
create policy shared_member_read_splits on public.expense_participants for select to authenticated using(
  exists(select 1 from public.expenses e where e.id=expense_id and ((e.group_id is not null and public.is_group_member(e.group_id)) or (e.trip_id is not null and public.is_trip_member(e.trip_id))))
);

drop policy if exists group_members_manage_settlements on public.settlements;
drop policy if exists trip_members_manage_settlements on public.settlements;
create policy settlement_member_read on public.settlements for select to authenticated using(
  (group_id is not null and public.is_group_member(group_id)) or (trip_id is not null and public.is_trip_member(trip_id))
);
drop policy if exists settlement_participant_delete on public.settlements;

drop policy if exists "group members manage comments" on public.comments;
create policy shared_member_read_comments on public.comments for select to authenticated using(
  exists(select 1 from public.expenses e where e.id=expense_id and ((e.group_id is not null and public.is_group_member(e.group_id)) or (e.trip_id is not null and public.is_trip_member(e.trip_id))))
);
create policy members_create_own_comments on public.comments for insert to authenticated with check(
  user_id=auth.uid() and exists(select 1 from public.expenses e where e.id=expense_id and ((e.group_id is not null and public.is_group_member(e.group_id)) or (e.trip_id is not null and public.is_trip_member(e.trip_id))))
);

create or replace function public.splitr_save_expense(payload jsonb)
returns void language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare
  v_expense_id uuid := (payload->>'id')::uuid;
  group_id_value uuid := nullif(payload->>'group_id','')::uuid;
  trip_id_value uuid := nullif(payload->>'trip_id','')::uuid;
  payer uuid := (payload->>'paid_by')::uuid;
  total_minor bigint := (payload->>'amount_minor')::bigint;
  expected_version integer := nullif(payload->>'expected_version','')::integer;
  existing public.expenses%rowtype;
  split jsonb;
  split_total bigint := 0;
begin
  if auth.uid() is null or ((group_id_value is null)::integer + (trip_id_value is null)::integer) <> 1 then raise exception 'Sign in and choose exactly one group or trip' using errcode='22023'; end if;
  if v_expense_id is null or payer is null or total_minor is null or total_minor <= 0 or total_minor > 9000000000000000 or length(trim(coalesce(payload->>'title',''))) not between 1 and 160 then raise exception 'Expense details are invalid' using errcode='22023'; end if;
  if (group_id_value is not null and not public.is_group_member(group_id_value)) or (trip_id_value is not null and not public.is_trip_member(trip_id_value)) then raise exception 'Not a member of this group or trip' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(coalesce(group_id_value,trip_id_value)::text, 0));
  if group_id_value is not null and not exists(select 1 from public.group_members where group_id=group_id_value and user_id=payer) then raise exception 'Payer is not a group member' using errcode='22023'; end if;
  if trip_id_value is not null and not exists(select 1 from public.trip_members where trip_id=trip_id_value and user_id=payer) then raise exception 'Payer is not a trip member' using errcode='22023'; end if;
  if jsonb_typeof(payload->'participants') <> 'array' or jsonb_array_length(payload->'participants') = 0 then raise exception 'At least one participant is required' using errcode='22023'; end if;
  for split in select value from jsonb_array_elements(payload->'participants') loop
    if (split->>'share_minor')::bigint < 0 then raise exception 'Split amount cannot be negative' using errcode='22023'; end if;
    if group_id_value is not null and not exists(select 1 from public.group_members where group_id=group_id_value and user_id=(split->>'user_id')::uuid) then raise exception 'A split participant is not a group member' using errcode='22023'; end if;
    if trip_id_value is not null and not exists(select 1 from public.trip_members where trip_id=trip_id_value and user_id=(split->>'user_id')::uuid) then raise exception 'A split participant is not a trip member' using errcode='22023'; end if;
    split_total := split_total + (split->>'share_minor')::bigint;
  end loop;
  if split_total <> total_minor then raise exception 'Split amounts must equal the expense total' using errcode='22023'; end if;
  select * into existing from public.expenses where id=v_expense_id for update;
  if found then
    if expected_version is null then return; end if; -- retry of an already committed client-generated id
    if expected_version is null or existing.version <> expected_version then raise exception 'Expense changed on another device; refresh and retry' using errcode='40001'; end if;
    if (existing.group_id is distinct from group_id_value) or (existing.trip_id is distinct from trip_id_value) then raise exception 'Expense cannot move between group and trip' using errcode='22023'; end if;
    update public.expenses set title=trim(payload->>'title'), description=nullif(payload->>'description',''), amount_minor=total_minor, paid_by=payer, category=coalesce(nullif(payload->>'category',''),'other'), occurred_on=(payload->>'occurred_on')::date, version=version+1, updated_at=now() where id=v_expense_id;
  else
    if expected_version is not null then raise exception 'Expense was removed on another device; refresh and retry' using errcode='40001'; end if;
    insert into public.expenses(id,group_id,trip_id,title,description,amount_minor,currency,paid_by,category,occurred_on)
      values(v_expense_id,group_id_value,trip_id_value,trim(payload->>'title'),nullif(payload->>'description',''),total_minor,'INR',payer,coalesce(nullif(payload->>'category',''),'other'),(payload->>'occurred_on')::date);
  end if;
  delete from public.expense_participants where expense_participants.expense_id=v_expense_id;
  for split in select value from jsonb_array_elements(payload->'participants') loop
    insert into public.expense_participants(expense_id,user_id,share_minor) values(v_expense_id,(split->>'user_id')::uuid,(split->>'share_minor')::bigint);
  end loop;
end $$;

create or replace function public.splitr_delete_expense(target_expense uuid)
returns void language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare parent_group uuid; parent_trip uuid;
begin
  select group_id,trip_id into parent_group,parent_trip from public.expenses where id=target_expense;
  if not found then return; end if;
  if (parent_group is not null and not public.is_group_member(parent_group)) or (parent_trip is not null and not public.is_trip_member(parent_trip)) then raise exception 'Not authorized to delete this expense' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(coalesce(parent_group,parent_trip)::text, 0));
  delete from public.expenses where id=target_expense;
end $$;

create or replace function public.splitr_delete_settlement(target_settlement uuid)
returns void language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare parent_group uuid; parent_trip uuid; payer uuid; payee uuid;
begin
  select group_id,trip_id,payer_id,payee_id into parent_group,parent_trip,payer,payee from public.settlements where id=target_settlement;
  if not found then return; end if;
  if auth.uid() is null or (auth.uid() not in (payer,payee) and not ((parent_group is not null and public.is_group_admin(parent_group)) or (parent_trip is not null and public.is_trip_admin(parent_trip)))) then raise exception 'Not authorized to delete this settlement' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(coalesce(parent_group,parent_trip)::text, 0));
  delete from public.settlements where id=target_settlement;
end $$;

create or replace function public.create_trip_invitation(target_trip uuid, lifetime interval default interval '7 days', uses_limit integer default 100)
returns table(invitation_id uuid, invitation_token text, expires_at timestamptz)
language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare raw_token text; new_id uuid; expiry timestamptz;
begin
  if auth.uid() is null or not public.is_trip_admin(target_trip) then raise exception 'Only a trip administrator can invite members' using errcode='42501'; end if;
  if lifetime is null or lifetime <= interval '0 seconds' or lifetime > interval '30 days' or uses_limit is null or uses_limit < 1 or uses_limit > 500 then raise exception 'Invitation settings are invalid'; end if;
  raw_token := encode(gen_random_bytes(32), 'hex'); expiry := now() + lifetime;
  insert into public.group_invitations(trip_id,token_hash,created_by,expires_at,max_uses)
    values(target_trip,encode(digest(raw_token,'sha256'),'hex'),auth.uid(),expiry,uses_limit) returning id into new_id;
  return query select new_id,raw_token,expiry;
end $$;

create or replace function public.join_trip_with_invitation(raw_token text)
returns uuid language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare invitation public.group_invitations%rowtype;
begin
  if auth.uid() is null then raise exception 'Sign in before joining a trip' using errcode='42501'; end if;
  if raw_token is null or length(raw_token)<32 or length(raw_token)>256 then raise exception 'Trip invitation is invalid or expired'; end if;
  select * into invitation from public.group_invitations gi where gi.trip_id is not null and gi.token_hash=encode(digest(raw_token,'sha256'),'hex') for update;
  if not found or invitation.revoked_at is not null or invitation.expires_at<=now() or invitation.uses>=invitation.max_uses then raise exception 'Trip invitation is invalid, expired, revoked, or fully used'; end if;
  if exists(select 1 from public.trip_members tm where tm.trip_id=invitation.trip_id and tm.user_id=auth.uid()) then return invitation.trip_id; end if;
  insert into public.trip_members(trip_id,user_id,role) values(invitation.trip_id,auth.uid(),'member') on conflict(trip_id,user_id) do nothing;
  update public.group_invitations set uses=uses+1 where id=invitation.id;
  return invitation.trip_id;
end $$;

create or replace function public.revoke_trip_invitation(target_invitation uuid)
returns void language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
begin
  update public.group_invitations gi set revoked_at=now() where gi.id=target_invitation and gi.trip_id is not null and gi.revoked_at is null and public.is_trip_admin(gi.trip_id);
  if not found then raise exception 'Invitation not found or permission denied' using errcode='42501'; end if;
end $$;

create or replace function public.splitr_record_settlement(payload jsonb)
returns void language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare
  settlement_id uuid := (payload->>'id')::uuid;
  group_id_value uuid := nullif(payload->>'group_id','')::uuid;
  trip_id_value uuid := nullif(payload->>'trip_id','')::uuid;
  payer uuid := (payload->>'payer_id')::uuid;
  payee uuid := (payload->>'payee_id')::uuid;
  amount_value bigint := (payload->>'amount_minor')::bigint;
  payer_balance bigint;
  payee_balance bigint;
begin
  if auth.uid() is null or ((group_id_value is null)::integer + (trip_id_value is null)::integer) <> 1 or settlement_id is null or payer is null or payee is null or amount_value is null or amount_value <= 0 or amount_value > 9000000000000000 or payer=payee then raise exception 'Settlement details are invalid' using errcode='22023'; end if;
  if auth.uid() not in (payer,payee) then raise exception 'Only a settlement participant can record it' using errcode='42501'; end if;
  if group_id_value is not null and not public.is_group_member(group_id_value) then raise exception 'Not a member of the group' using errcode='42501'; end if;
  if trip_id_value is not null and not public.is_trip_member(trip_id_value) then raise exception 'Not a member of the trip' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(coalesce(group_id_value,trip_id_value)::text, 0));
  if exists(select 1 from public.settlements where id=settlement_id) then
    if exists(select 1 from public.settlements where id=settlement_id and group_id is not distinct from group_id_value and trip_id is not distinct from trip_id_value and payer_id=payer and payee_id=payee and amount_minor=amount_value and note is not distinct from nullif(payload->>'note','')) then
      return;
    end if;
    raise exception 'Settlement id was already used for a different payment' using errcode='22023';
  end if;
  with parties as (
    select gm.user_id from public.group_members gm where group_id_value is not null and gm.group_id=group_id_value
    union all select tm.user_id from public.trip_members tm where trip_id_value is not null and tm.trip_id=trip_id_value
  ), net as (
    select p.user_id,
      coalesce((select sum(e.amount_minor) from public.expenses e where e.paid_by=p.user_id and ((group_id_value is not null and e.group_id=group_id_value) or (trip_id_value is not null and e.trip_id=trip_id_value))),0)
      - coalesce((select sum(ep.share_minor) from public.expense_participants ep join public.expenses e on e.id=ep.expense_id where ep.user_id=p.user_id and ((group_id_value is not null and e.group_id=group_id_value) or (trip_id_value is not null and e.trip_id=trip_id_value))),0)
      + coalesce((select sum(st.amount_minor) from public.settlements st where st.payer_id=p.user_id and ((group_id_value is not null and st.group_id=group_id_value) or (trip_id_value is not null and st.trip_id=trip_id_value))),0)
      - coalesce((select sum(st.amount_minor) from public.settlements st where st.payee_id=p.user_id and ((group_id_value is not null and st.group_id=group_id_value) or (trip_id_value is not null and st.trip_id=trip_id_value))),0) balance
      from parties p
  ) select (select balance from net where user_id=payer),(select balance from net where user_id=payee) into payer_balance,payee_balance;
  if payer_balance is null or payee_balance is null or payer_balance >= 0 or payee_balance <= 0 or amount_value > least(-payer_balance,payee_balance) then raise exception 'Settlement exceeds the current outstanding balance' using errcode='22023'; end if;
  insert into public.settlements(id,group_id,trip_id,payer_id,payee_id,amount_minor,status,note)
    values(settlement_id,group_id_value,trip_id_value,payer,payee,amount_value,'recorded',nullif(payload->>'note',''));
end $$;

create or replace function public.splitr_confirm_settlement(target_settlement uuid)
returns void language plpgsql security definer set search_path = pg_catalog, extensions, public
as $$
declare v_payee uuid; v_status text;
begin
  if auth.uid() is null or target_settlement is null then raise exception 'Sign in and choose a settlement' using errcode='42501'; end if;
  select payee_id,status into v_payee,v_status from public.settlements where id=target_settlement for update;
  if not found then raise exception 'Settlement not found'; end if;
  if auth.uid() <> v_payee then raise exception 'Only the recipient can confirm this settlement' using errcode='42501'; end if;
  if v_status='confirmed' then return; end if;
  if v_status not in ('recorded','partial') then raise exception 'Settlement is not ready for confirmation'; end if;
  update public.settlements set status='confirmed',confirmed_at=now(),confirmed_by=auth.uid() where id=target_settlement;
end $$;

-- Explicit least-privilege grants: RLS controls rows; grants control which
-- operations authenticated clients may attempt at all. Financial writes are
-- RPC-only and are not granted directly on ledger tables.
revoke all on public.profiles, public.groups, public.group_members, public.expenses,
  public.expense_participants, public.settlements, public.trips, public.trip_members,
  public.group_invitations, public.comments from anon, authenticated;
grant usage on schema public to authenticated;
grant select on public.profiles, public.groups, public.group_members, public.expenses,
  public.expense_participants, public.settlements, public.trips, public.trip_members,
  public.group_invitations, public.comments to authenticated;
grant insert, delete on public.groups, public.trips to authenticated;
grant update (name, category, currency, description, starts_on, ends_on) on public.groups to authenticated;
grant update (name, destination, description, starts_on, ends_on, budget_minor) on public.trips to authenticated;
grant update (display_name, avatar_url) on public.profiles to authenticated;
grant delete on public.group_members, public.trip_members to authenticated;
grant insert on public.comments to authenticated;

revoke all on function public.splitr_save_expense(jsonb) from public, anon;
revoke all on function public.splitr_record_settlement(jsonb) from public, anon;
revoke all on function public.splitr_confirm_settlement(uuid) from public, anon;
grant execute on function public.splitr_save_expense(jsonb) to authenticated;
grant execute on function public.splitr_record_settlement(jsonb) to authenticated;
grant execute on function public.splitr_confirm_settlement(uuid) to authenticated;
revoke all on function public.splitr_delete_expense(uuid) from public, anon;
revoke all on function public.splitr_delete_settlement(uuid) from public, anon;
grant execute on function public.splitr_delete_expense(uuid) to authenticated;
grant execute on function public.splitr_delete_settlement(uuid) to authenticated;
revoke all on function public.create_trip_invitation(uuid, interval, integer) from public, anon;
revoke all on function public.join_trip_with_invitation(text) from public, anon;
revoke all on function public.revoke_trip_invitation(uuid) from public, anon;
grant execute on function public.create_trip_invitation(uuid, interval, integer) to authenticated;
grant execute on function public.join_trip_with_invitation(text) to authenticated;
grant execute on function public.revoke_trip_invitation(uuid) to authenticated;

do $$
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime') then
    if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='trips') then alter publication supabase_realtime add table public.trips; end if;
    if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='trip_members') then alter publication supabase_realtime add table public.trip_members; end if;
  end if;
end $$;
