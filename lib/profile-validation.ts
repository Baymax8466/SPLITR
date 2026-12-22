export function normalizeDisplayName(value: string): string {
  const name = value.trim();
  if (!name || name.length > 80) throw new Error('Enter a display name between 1 and 80 characters.');
  return name;
}

export function normalizeAvatarUrl(value: string): string | null {
  const raw = value.trim();
  if (!raw) return null;
  let url: URL;
  try { url = new URL(raw); } catch { throw new Error('Avatar image must use a valid HTTPS URL.'); }
  if (url.protocol !== 'https:' || url.username || url.password) throw new Error('Avatar image must use a valid HTTPS URL.');
  return url.toString();
}
