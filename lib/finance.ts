export type SplitMode = 'equal' | 'exact' | 'percentage';
export type Share = { userId: string; amountMinor: number };

/** Deterministic largest-remainder allocation. All monetary values are integer minor units. */
export function allocate(totalMinor: number, members: string[], mode: SplitMode, values?: number[]): Share[] {
  if (!Number.isSafeInteger(totalMinor) || totalMinor < 0) throw new Error('Amount must be a non-negative integer in minor units');
  if (!members.length || new Set(members).size !== members.length) throw new Error('Participants must be non-empty and unique');
  if (mode === 'equal') {
    const q = Math.floor(totalMinor / members.length), r = totalMinor % members.length;
    return members.map((userId, i) => ({ userId, amountMinor: q + (i < r ? 1 : 0) }));
  }
  if (!values || values.length !== members.length || values.some(v => !Number.isFinite(v) || v < 0)) throw new Error('Each participant needs a valid allocation');
  if (mode === 'exact') {
    if (values.some(v => !Number.isSafeInteger(v)) || values.reduce((a,b)=>a+b,0) !== totalMinor) throw new Error('Exact allocations must add up to the total');
    return members.map((userId,i)=>({userId,amountMinor:values[i]}));
  }
  if (Math.abs(values.reduce((a,b)=>a+b,0)-100)>1e-8) throw new Error('Percentages must add up to 100');
  const raw=values.map(v=>totalMinor*v/100), base=raw.map(Math.floor); let remain=totalMinor-base.reduce((a,b)=>a+b,0);
  const order=raw.map((v,i)=>({i,frac:v-base[i]})).sort((a,b)=>b.frac-a.frac||a.i-b.i);
  for(let k=0;k<remain;k++) base[order[k].i]++;
  return members.map((userId,i)=>({userId,amountMinor:base[i]}));
}

export type Transfer = { from: string; to: string; amountMinor: number };
/** Net balances include expense shares and payments. Greedy matching is minimum for one-dimensional debtor/creditor balances. */
export function simplifyDebts(balances: Record<string, number>): Transfer[] {
  const entries=Object.entries(balances);
  if(entries.some(([,n])=>!Number.isSafeInteger(n))) throw new Error('Balances must be integer minor units');
  const debtors=entries.filter(([,n])=>n<0).map(([id,n])=>({id,n:-n})).sort((a,b)=>b.n-a.n||a.id.localeCompare(b.id));
  const creditors=entries.filter(([,n])=>n>0).map(([id,n])=>({id,n})).sort((a,b)=>b.n-a.n||a.id.localeCompare(b.id));
  const out:Transfer[]=[];let i=0,j=0;
  while(i<debtors.length&&j<creditors.length){const amount=Math.min(debtors[i].n,creditors[j].n);out.push({from:debtors[i].id,to:creditors[j].id,amountMinor:amount});debtors[i].n-=amount;creditors[j].n-=amount;if(!debtors[i].n)i++;if(!creditors[j].n)j++;}
  if(debtors.slice(i).some(x=>x.n)||creditors.slice(j).some(x=>x.n)) throw new Error('Balances do not net to zero');
  return out;
}
