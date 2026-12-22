import type { Expense } from './store';

export function normalizeExpenseTags(value: string | readonly string[] | undefined): string[] {
  const parts = typeof value === 'string' ? value.split(',') : value ?? [];
  const tags = [...new Set(parts.map(tag => tag.trim().replace(/^#/, '').toLowerCase()).filter(Boolean))];
  if (tags.length > 12) throw new Error('Use no more than 12 tags per expense.');
  if (tags.some(tag => tag.length > 32 || !/^[\p{L}\p{N}_-]+$/u.test(tag))) {
    throw new Error('Tags can contain letters, numbers, hyphens and underscores (up to 32 characters).');
  }
  return tags;
}

export function expenseMatchesSearch(expense: Expense, query: string): boolean {
  const term = query.trim().toLocaleLowerCase();
  if (!term) return true;
  return [expense.title, expense.note ?? '', expense.category, expense.date, ...(expense.tags ?? [])]
    .some(value => value.toLocaleLowerCase().includes(term.replace(/^#/, '')));
}
