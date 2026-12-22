import { createClient, type SupabaseClient } from '@supabase/supabase-js';

let browserClient: SupabaseClient | null = null;

function isPrivilegedKey(key: string): boolean {
  if (/^sb_secret_/i.test(key) || /service[_-]?role/i.test(key)) return true;
  const payload = key.split('.')[1];
  if (!payload) return false;
  try {
    const claims = JSON.parse(atob(payload.replace(/-/g, '+').replace(/_/g, '/')));
    return claims?.role === 'service_role';
  } catch {
    return false;
  }
}

/** Public browser configuration only. Never put a service-role key in NEXT_PUBLIC variables. */
export function getSupabaseConfig() {
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL?.trim();
  const key = process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY?.trim()
    || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY?.trim();
  if (!url || !key) {
    throw new Error('Supabase is not configured. Set NEXT_PUBLIC_SUPABASE_URL and NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY in .env.local, then restart Next.js.');
  }
  let parsed: URL;
  try { parsed = new URL(url); } catch {
    throw new Error('NEXT_PUBLIC_SUPABASE_URL must be a valid HTTPS URL.');
  }
  if (parsed.protocol !== 'https:' && parsed.hostname !== 'localhost' && parsed.hostname !== '127.0.0.1') {
    throw new Error('NEXT_PUBLIC_SUPABASE_URL must use HTTPS (localhost is allowed for development).');
  }
  if (isPrivilegedKey(key)) {
    throw new Error('A service-role key must never be used in the browser. Use the Supabase publishable/anon key.');
  }
  return { url: parsed.toString().replace(/\/$/, ''), key };
}

export function isSupabaseConfigured(): boolean {
  try { getSupabaseConfig(); return true; } catch { return false; }
}

/** Lazy singleton so importing this module is safe when local Supabase values are absent. */
export function getSupabaseBrowserClient(): SupabaseClient {
  if (typeof window === 'undefined') throw new Error('The Supabase browser client can only be used in the browser.');
  if (!browserClient) {
    const { url, key } = getSupabaseConfig();
    browserClient = createClient(url, key, { auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true } });
  }
  return browserClient;
}
