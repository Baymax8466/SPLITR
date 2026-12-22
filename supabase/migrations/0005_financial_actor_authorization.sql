-- Security hardening for financial RPC actor identity.
-- Apply once, after 0004_cloud_transactions_and_profiles.sql, only after review.
-- This migration is not run by the application.

create or replace function public.enforce_financial_actor()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  actor uuid := auth.uid();
  is_admin boolean := false;
begin
  -- Explicitly trusted server administration remains possible without a user JWT.
  if coalesce(auth.role(), '') = 'service_role' then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;
  if actor is null then
    raise exception 'Authentication is required for financial changes' using errcode = '42501';
  end if;

  if tg_table_name = 'expenses' then
    if tg_op = 'DELETE' then
      if old.group_id is not null then
        is_admin := public.is_group_admin(old.group_id);
      else
        is_admin := public.is_trip_admin(old.trip_id);
      end if;
      if actor <> old.paid_by and not is_admin then
        raise exception 'Only the payer or a workspace administrator can delete this expense' using errcode = '42501';
      end if;
      return old;
    end if;

    if new.group_id is not null then
      is_admin := public.is_group_admin(new.group_id);
    else
      is_admin := public.is_trip_admin(new.trip_id);
    end if;
    if tg_op = 'UPDATE' and actor <> old.paid_by and not is_admin then
      raise exception 'Only the payer or a workspace administrator can edit this expense' using errcode = '42501';
    end if;
    if actor <> new.paid_by and not is_admin then
      raise exception 'Only a workspace administrator can record an expense paid by another member' using errcode = '42501';
    end if;
    return new;
  end if;

  if tg_table_name = 'settlements' and tg_op = 'INSERT' then
    if actor <> new.payer_id then
      raise exception 'Only the payer can record a settlement; the recipient must confirm it' using errcode = '42501';
    end if;
    return new;
  end if;

  raise exception 'Unsupported financial operation' using errcode = '42501';
end;
$$;

revoke all on function public.enforce_financial_actor() from public, anon, authenticated;

drop trigger if exists expenses_enforce_actor on public.expenses;
create trigger expenses_enforce_actor
before insert or update or delete on public.expenses
for each row execute function public.enforce_financial_actor();

drop trigger if exists settlements_enforce_actor on public.settlements;
create trigger settlements_enforce_actor
before insert on public.settlements
for each row execute function public.enforce_financial_actor();
