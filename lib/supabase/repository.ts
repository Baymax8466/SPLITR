import type { Session, SupabaseClient } from '@supabase/supabase-js';
import type { Expense, Group, Member, Payment, Store, Trip } from '../store';

type Row = Record<string, any>;
const fail = (error: { message: string } | null) => { if (error) throw new Error(error.message); };
const localId = (id: string, uid: string) => id === uid ? 'me' : id;
const dbId = (id: string, uid: string) => id === 'me' ? uid : id;

export async function loadCloudStore(client: SupabaseClient, session: Session): Promise<Store> {
  const uid = session.user.id;
  const [groupsQ, membersQ, tripsQ, tripMembersQ, expensesQ, splitsQ, settlementsQ] = await Promise.all([
    client.from('groups').select('*').neq('category','Trip').order('created_at'),
    client.from('group_members').select('group_id,user_id,role,profiles(display_name,avatar_url)'),
    client.from('trips').select('*').order('created_at'),
    client.from('trip_members').select('trip_id,user_id,role,profiles(display_name,avatar_url)'),
    client.from('expenses').select('*').order('occurred_on', { ascending: false }),
    client.from('expense_participants').select('*'),
    client.from('settlements').select('*').order('created_at', { ascending: false }),
  ]);
  for (const result of [groupsQ, membersQ, tripsQ, tripMembersQ, expensesQ, splitsQ, settlementsQ]) fail(result.error);
  const groups: Group[] = (groupsQ.data ?? []).map((g: Row) => ({
    id: g.id, name: g.name, kind: g.category ?? 'custom', description: g.description ?? '', startDate: g.starts_on ?? '', endDate: g.ends_on ?? '', members: (membersQ.data ?? []).filter((m: Row) => m.group_id === g.id).map((m: Row) => ({
      id: localId(m.user_id, uid), name: m.profiles?.display_name ?? (m.user_id === uid ? session.user.email ?? 'You' : 'SPLITR member'), role: m.role, avatarUrl: m.profiles?.avatar_url ?? null,
    })),
  }));
  const trips: Trip[] = (tripsQ.data ?? []).map((t: Row) => ({
    id: t.id, name: t.name, kind: 'Trip', destination: t.destination ?? '', description: t.description ?? '',
    startDate: t.starts_on ?? '', endDate: t.ends_on ?? '', createdAt: t.created_at ?? '',
    members: (tripMembersQ.data ?? []).filter((m: Row) => m.trip_id === t.id).map((m: Row) => ({ id: localId(m.user_id, uid), name: m.profiles?.display_name ?? 'SPLITR member', role: m.role, avatarUrl: m.profiles?.avatar_url ?? null })),
  }));
  const expenses: Expense[] = (expensesQ.data ?? []).map((e: Row) => ({
    id: e.id, groupId: e.trip_id ?? e.group_id, title: e.title, amountMinor: Number(e.amount_minor), revision: Number(e.version ?? 1),
    paidBy: localId(e.paid_by, uid), category: e.category ?? 'Other', date: e.occurred_on,
    note: e.description ?? undefined, tags: Array.isArray(e.tags) ? e.tags : [],
    shares: (splitsQ.data ?? []).filter((p: Row) => p.expense_id === e.id).map((p: Row) => ({ userId: localId(p.user_id, uid), amountMinor: Number(p.share_minor) })),
  }));
  const payments: Payment[] = (settlementsQ.data ?? []).map((p: Row) => ({
    id: p.id, groupId: p.trip_id ?? p.group_id, from: localId(p.payer_id, uid), to: localId(p.payee_id, uid),
    amountMinor: Number(p.amount_minor), date: p.created_at?.slice(0, 10) ?? '', note: p.note ?? undefined,
    status: p.status === 'confirmed' ? 'confirmed' : 'recorded',
  }));
  return { groups, trips, expenses, payments };
}

function equal(a: unknown, b: unknown) { return JSON.stringify(a) === JSON.stringify(b); }

/** Persist one UI store transition. Expense split replacement and settlements use
 * transactional RPCs; inserts are idempotent by caller-generated UUID. */
export async function persistCloudTransition(client: SupabaseClient, session: Session, before: Store, after: Store) {
  const uid = session.user.id;
  const oldGroups = new Map(before.groups.map(x => [x.id, x]));
  for (const group of after.groups) {
    const old = oldGroups.get(group.id);
    if (!old) {
      const { error } = await client.from('groups').insert({ id: group.id, name: group.name, category: group.kind, description: group.description ?? '', starts_on: group.startDate || null, ends_on: group.endDate || null, created_by: uid, currency: 'INR' }); fail(error);
    } else if (!equal([old.name,old.kind,old.description,old.startDate,old.endDate],[group.name,group.kind,group.description,group.startDate,group.endDate])) {
      const { error } = await client.from('groups').update({ name: group.name, category: group.kind, description: group.description ?? '', starts_on: group.startDate || null, ends_on: group.endDate || null }).eq('id', group.id); fail(error);
    }
  }
  for (const group of before.groups) if (!after.groups.some(g => g.id === group.id)) { const { error } = await client.from('groups').delete().eq('id', group.id); fail(error); }

  for (const trip of after.trips) {
    const old = before.trips.find(x => x.id === trip.id);
    if (!old) {
      const { error } = await client.from('trips').insert({ id: trip.id, group_id: null, name: trip.name, destination: trip.destination, description: trip.description, starts_on: trip.startDate || null, ends_on: trip.endDate || null, created_by: uid }); fail(error);
    } else if (!equal(old, trip)) {
      const { error } = await client.from('trips').update({ name: trip.name, destination: trip.destination, description: trip.description, starts_on: trip.startDate || null, ends_on: trip.endDate || null }).eq('id', trip.id); fail(error);
    }
  }
  for (const trip of before.trips) if (!after.trips.some(t => t.id === trip.id)) { const { error } = await client.from('trips').delete().eq('id', trip.id); fail(error); }

  // New group/trip participants must join through an authenticated invitation.
  for (const [parent, previous, next, table, key] of [
    ...after.groups.map(g => [g.id, before.groups.find(x => x.id === g.id)?.members ?? [], g.members, 'group_members', 'group_id'] as const),
    ...after.trips.map(t => [t.id, before.trips.find(x => x.id === t.id)?.members ?? [], t.members, 'trip_members', 'trip_id'] as const),
  ]) {
    for (const member of next) if (!previous.some(p => p.id === member.id)) {
      if (member.id !== 'me') throw new Error('Members must join through a secure invitation using their own SPLITR account.');
    }
    for (const member of previous) if (!next.some(n => n.id === member.id) && member.id !== 'me') {
      const { data, error } = await client.from(table).delete().eq(key, parent).eq('user_id', dbId(member.id, uid)).select(key); fail(error);
      if (!data?.length) throw new Error('Member removal was denied or the member has financial history.');
    }
  }

  const oldExpenses = new Map(before.expenses.map(e => [e.id, e]));
  for (const expense of after.expenses) {
    if (equal(oldExpenses.get(expense.id), expense)) continue;
    const old = oldExpenses.get(expense.id);
    const isTrip = after.trips.some(t => t.id === expense.groupId);
    const { error } = await client.rpc('splitr_save_expense', { payload: {
      id: expense.id, group_id: isTrip ? null : expense.groupId, trip_id: isTrip ? expense.groupId : null,
      title: expense.title, description: expense.note ?? null, tags: expense.tags ?? [], amount_minor: expense.amountMinor,
      paid_by: dbId(expense.paidBy, uid), category: expense.category, occurred_on: expense.date,
      expected_version: old?.revision ?? null,
      participants: expense.shares.map(sh => ({ user_id: dbId(sh.userId, uid), share_minor: sh.amountMinor })),
    } }); fail(error);
  }
  for (const expense of before.expenses) if (!after.expenses.some(e => e.id === expense.id)) { const { error } = await client.rpc('splitr_delete_expense', { target_expense: expense.id }); fail(error); }

  for (const payment of after.payments) if (!before.payments.some(p => p.id === payment.id)) {
    const isTrip = after.trips.some(t => t.id === payment.groupId);
    const { error } = await client.rpc('splitr_record_settlement', { payload: {
      id: payment.id, group_id: isTrip ? null : payment.groupId, trip_id: isTrip ? payment.groupId : null,
      payer_id: dbId(payment.from, uid), payee_id: dbId(payment.to, uid), amount_minor: payment.amountMinor, note: payment.note ?? null,
    } }); fail(error);
  }
  for (const payment of after.payments) {
    const old = before.payments.find(p => p.id === payment.id);
    if (old?.status !== 'confirmed' && payment.status === 'confirmed') {
      const { error } = await client.rpc('splitr_confirm_settlement', { target_settlement: payment.id }); fail(error);
    }
  }
  for (const payment of before.payments) if (!after.payments.some(p => p.id === payment.id)) { const { error } = await client.rpc('splitr_delete_settlement', { target_settlement: payment.id }); fail(error); }
}

export async function createGroupInvite(client: SupabaseClient, groupId: string) {
  const { data, error } = await client.rpc('create_group_invitation', { target_group: groupId, lifetime: '7 days', uses_limit: 100 });
  fail(error);
  const row = Array.isArray(data) ? data[0] : data;
  if (!row?.invitation_token) throw new Error('Supabase returned no invitation token.');
  return { id: row.invitation_id as string, trip: false, url: `${window.location.origin}/#join=${encodeURIComponent(`group.${row.invitation_token}`)}` };
}

export async function createTripInvite(client: SupabaseClient, tripId: string) {
  const { data, error } = await client.rpc('create_trip_invitation', { target_trip: tripId, lifetime: '7 days', uses_limit: 100 });
  fail(error);
  const row = Array.isArray(data) ? data[0] : data;
  if (!row?.invitation_token) throw new Error('Supabase returned no invitation token.');
  return { id: row.invitation_id as string, trip: true, url: `${window.location.origin}/#join=${encodeURIComponent(`trip.${row.invitation_token}`)}` };
}

export async function revokeInvite(client: SupabaseClient, id: string, trip: boolean) {
  const { error } = await client.rpc(trip ? 'revoke_trip_invitation' : 'revoke_group_invitation', { target_invitation: id }); fail(error);
}

export async function joinInvite(client: SupabaseClient, token: string) {
  const isTrip = token.startsWith('trip.');
  const raw = token.slice(token.indexOf('.') + 1);
  if (!raw || raw.length < 32) throw new Error('Invitation link is invalid.');
  const { error } = await client.rpc(isTrip ? 'join_trip_with_invitation' : 'join_group_with_invitation', { raw_token: raw }); fail(error);
}

export function subscribeCloud(client: SupabaseClient, onChange: () => void, onStatus: (status: string) => void) {
  const channel = client.channel(`splitr-cloud-${crypto.randomUUID()}`)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'groups' }, onChange)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'group_members' }, onChange)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'profiles' }, onChange)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'trips' }, onChange)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'trip_members' }, onChange)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'expenses' }, onChange)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'expense_participants' }, onChange)
    .on('postgres_changes', { event: '*', schema: 'public', table: 'settlements' }, onChange)
    .subscribe(status => onStatus(status));
  return () => { void client.removeChannel(channel); };
}
