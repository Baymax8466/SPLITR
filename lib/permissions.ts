/** UI affordance checks only; PostgreSQL triggers/RLS remain the security boundary. */
export function canEditExpense(userId: string | null, payerId: string, isAdmin: boolean): boolean {
  return userId === null || userId === payerId || isAdmin;
}

export function canRecordSettlement(userId: string | null, payerId: string): boolean {
  // An unauthenticated local workspace has no remote actor; cloud records must
  // be initiated by the payer and confirmed by the payee.
  return userId === null || userId === payerId;
}
