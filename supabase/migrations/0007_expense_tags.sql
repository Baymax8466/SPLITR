-- Restore structured expense tags without changing existing expense rows.
-- Apply after 0006. The save RPC remains the only authenticated write path.

alter table public.expenses add column if not exists tags text[] not null default '{}'::text[];
do $$
begin
  if not exists(select 1 from pg_constraint where conrelid='public.expenses'::regclass and conname='expenses_tags_count_check') then
    alter table public.expenses add constraint expenses_tags_count_check check(cardinality(tags) <= 12);
  end if;
end;
$$;
create index if not exists expenses_tags_gin on public.expenses using gin(tags);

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
  tags_value text[] := '{}'::text[];
begin
  if auth.uid() is null or ((group_id_value is null)::integer + (trip_id_value is null)::integer) <> 1 then raise exception 'Sign in and choose exactly one group or trip' using errcode='22023'; end if;
  if v_expense_id is null or payer is null or total_minor is null or total_minor <= 0 or total_minor > 9000000000000000 or length(trim(coalesce(payload->>'title',''))) not between 1 and 160 then raise exception 'Expense details are invalid' using errcode='22023'; end if;
  if (group_id_value is not null and not public.is_group_member(group_id_value)) or (trip_id_value is not null and not public.is_trip_member(trip_id_value)) then raise exception 'Not a member of this group or trip' using errcode='42501'; end if;
  if payload ? 'tags' and jsonb_typeof(payload->'tags') <> 'array' then raise exception 'Expense tags must be an array' using errcode='22023'; end if;
  if jsonb_array_length(coalesce(payload->'tags','[]'::jsonb)) > 12 then raise exception 'Use no more than 12 tags per expense' using errcode='22023'; end if;
  if exists(select 1 from jsonb_array_elements_text(coalesce(payload->'tags','[]'::jsonb)) as t(value)
      where length(btrim(t.value)) not between 1 and 32 or btrim(t.value) !~ '^[[:alnum:]_-]+$') then
    raise exception 'Expense tag format is invalid' using errcode='22023';
  end if;
  select coalesce(array_agg(distinct lower(btrim(t.value)) order by lower(btrim(t.value))), '{}'::text[])
    into tags_value from jsonb_array_elements_text(coalesce(payload->'tags','[]'::jsonb)) as t(value);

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
    if expected_version is null then return; end if;
    if existing.version <> expected_version then raise exception 'Expense changed on another device; refresh and retry' using errcode='40001'; end if;
    if existing.group_id is distinct from group_id_value or existing.trip_id is distinct from trip_id_value then raise exception 'Expense cannot move between group and trip' using errcode='22023'; end if;
    update public.expenses set title=trim(payload->>'title'), description=nullif(payload->>'description',''), tags=tags_value,
      amount_minor=total_minor, paid_by=payer, category=coalesce(nullif(payload->>'category',''),'other'),
      occurred_on=(payload->>'occurred_on')::date, version=version+1, updated_at=now() where id=v_expense_id;
  else
    if expected_version is not null then raise exception 'Expense was removed on another device; refresh and retry' using errcode='40001'; end if;
    insert into public.expenses(id,group_id,trip_id,title,description,tags,amount_minor,currency,paid_by,category,occurred_on)
      values(v_expense_id,group_id_value,trip_id_value,trim(payload->>'title'),nullif(payload->>'description',''),tags_value,
        total_minor,'INR',payer,coalesce(nullif(payload->>'category',''),'other'),(payload->>'occurred_on')::date);
  end if;
  delete from public.expense_participants where expense_participants.expense_id=v_expense_id;
  for split in select value from jsonb_array_elements(payload->'participants') loop
    insert into public.expense_participants(expense_id,user_id,share_minor) values(v_expense_id,(split->>'user_id')::uuid,(split->>'share_minor')::bigint);
  end loop;
end;
$$;
