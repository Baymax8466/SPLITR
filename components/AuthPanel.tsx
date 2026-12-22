"use client";

import { useEffect, useState } from 'react';
import Image from 'next/image';
import { Check, Eye, EyeOff, X } from 'lucide-react';
import type { Session } from '@supabase/supabase-js';
import { getSupabaseBrowserClient, isSupabaseConfigured } from '../lib/supabase/client';
import { getPasswordRequirements, getPasswordStrength, isStrongPassword } from '../lib/auth-validation';
import { normalizeAvatarUrl, normalizeDisplayName } from '../lib/profile-validation';

type Mode = 'login' | 'signup' | 'reset' | 'recovery' | 'settings';

export default function AuthPanel({ onToast, onSession }: { onToast: (message: string) => void; onSession: (session: Session | null) => void }) {
  const [session, setSession] = useState<Session | null>(null);
  const [mode, setMode] = useState<Mode>('login');
  const [open, setOpen] = useState(false);
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [showPassword, setShowPassword] = useState(false);
  const [displayName, setDisplayName] = useState('');
  const [avatarUrl, setAvatarUrl] = useState('');
  const [settingsPassword, setSettingsPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const [profileLoading, setProfileLoading] = useState(false);
  const [error, setError] = useState('');
  const configured = isSupabaseConfigured();
  const passwordRequirements = getPasswordRequirements(password);
  const passwordStrength = getPasswordStrength(password);
  const settingsRequirements = getPasswordRequirements(settingsPassword);
  const settingsStrength = getPasswordStrength(settingsPassword);

  useEffect(() => {
    if (!configured) return;
    const client = getSupabaseBrowserClient();
    let alive = true;
    client.auth.getSession().then(({ data, error: sessionError }) => {
      if (!alive) return;
      if (sessionError) setError(sessionError.message);
      setSession(data.session); onSession(data.session);
    }).catch((reason: unknown) => {
      if (alive) setError(reason instanceof Error ? reason.message : 'Could not load account session.');
    });
    const { data: { subscription } } = client.auth.onAuthStateChange((event, nextSession) => {
      setSession(nextSession); onSession(nextSession);
      if (event === 'PASSWORD_RECOVERY') { setMode('recovery'); setOpen(true); }
    });
    return () => { alive = false; subscription.unsubscribe(); };
  }, [configured, onSession]);

  async function openSettings() {
    if (!session) return;
    setMode('settings'); setOpen(true); setError(''); setSettingsPassword('');
    setDisplayName(String(session.user.user_metadata?.display_name ?? ''));
    setAvatarUrl(String(session.user.user_metadata?.avatar_url ?? ''));
    setProfileLoading(true);
    try {
      const { data, error: profileError } = await getSupabaseBrowserClient()
        .from('profiles').select('display_name,avatar_url').eq('id', session.user.id).single();
      if (profileError) throw profileError;
      setDisplayName(data.display_name ?? '');
      setAvatarUrl(data.avatar_url ?? '');
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : 'Could not load your profile.');
    } finally { setProfileLoading(false); }
  }

  async function submit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    setBusy(true); setError('');
    try {
      const client = getSupabaseBrowserClient();
      if (mode === 'signup') {
        if (!isStrongPassword(password)) throw new Error('Meet all four password requirements before creating your account.');
        const { data, error: authError } = await client.auth.signUp({ email: email.trim(), password, options: { data: { display_name: displayName.trim() } } });
        if (authError) throw authError;
        if (!data.session) onToast('Check your email to confirm your SPLITR account.');
        else onToast('Account created.');
      } else if (mode === 'recovery') {
        const { error: authError } = await client.auth.updateUser({ password });
        if (authError) throw authError;
        onToast('Password updated.');
      } else if (mode === 'reset') {
        const { error: authError } = await client.auth.resetPasswordForEmail(email.trim(), { redirectTo: `${window.location.origin}/` });
        if (authError) throw authError;
        onToast('Password reset instructions sent if the account exists.');
      } else {
        const { error: authError } = await client.auth.signInWithPassword({ email: email.trim(), password });
        if (authError) throw authError;
        onToast('Signed in.');
      }
      if (mode !== 'reset') { setOpen(false); setPassword(''); }
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : 'Authentication failed.');
    } finally { setBusy(false); }
  }

  async function saveSettings(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!session) return;
    let name: string;
    let avatar: string | null;
    try { name = normalizeDisplayName(displayName); avatar = normalizeAvatarUrl(avatarUrl); }
    catch (reason) { setError(reason instanceof Error ? reason.message : 'Profile details are invalid.'); return; }
    if (settingsPassword && !isStrongPassword(settingsPassword)) { setError('Meet all four password requirements before changing your password.'); return; }
    setBusy(true); setError('');
    try {
      const client = getSupabaseBrowserClient();
      const { error: profileError } = await client.from('profiles')
        .update({ display_name: name, avatar_url: avatar }).eq('id', session.user.id).select('id').single();
      if (profileError) throw profileError;
      const { error: authError } = await client.auth.updateUser({
        data: { display_name: name, avatar_url: avatar },
        ...(settingsPassword ? { password: settingsPassword } : {}),
      });
      if (authError) throw new Error(`Profile data saved, but account settings could not be fully synchronized: ${authError.message}`);
      const { data: current } = await client.auth.getSession();
      setSession(current.session); onSession(current.session);
      setSettingsPassword(''); setOpen(false);
      onToast(settingsPassword ? 'Profile saved and password changed.' : 'Profile saved.');
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : 'Could not save account settings.');
    } finally { setBusy(false); }
  }

  async function signOut() {
    setBusy(true); setError('');
    try {
      const { error: authError } = await getSupabaseBrowserClient().auth.signOut();
      if (authError) throw authError;
      setOpen(false); onToast('Signed out. Local device data is unchanged.');
    } catch (reason) { setError(reason instanceof Error ? reason.message : 'Could not sign out.'); }
    finally { setBusy(false); }
  }

  const label = session?.user.user_metadata?.display_name || session?.user.email || 'Account';
  const requirements = (items: ReturnType<typeof getPasswordRequirements>) => (
    <ul>{([['minLength','At least 8 characters'],['uppercase','At least one uppercase letter'],['number','At least one number'],['special','At least one special character (!@#$%^&*)']] as const).map(([key, text]) => <li key={key} className={items[key] ? 'met' : ''}><span className="requirementcheck">{items[key] ? <Check size={12} strokeWidth={3}/> : null}</span>{text}</li>)}</ul>
  );

  return <>
    <button className="accountbutton" onClick={() => session ? void openSettings() : (setMode('login'), setOpen(true))} disabled={busy} title={session ? 'Account settings' : 'Sign in or create an account'}>
      {session ? `Account · ${label}` : configured ? 'Sign in / Create account' : 'Account setup'}
    </button>
    {!configured && <small className="accountnote">Supabase keys are not available to this browser build.</small>}
    {error && !open && <small className="autherror" role="alert">{error}</small>}
    {open && <div className="overlay" onClick={() => setOpen(false)}><form className="modal authmodal" onClick={event => event.stopPropagation()} onSubmit={mode === 'settings' ? saveSettings : submit}>
      <button type="button" className="close" onClick={() => setOpen(false)} aria-label="Close authentication dialog"><X size={23} strokeWidth={2.5}/></button>
      <div className="eyebrow">SPLITR ACCOUNT</div>
      <h2>{mode === 'settings' ? 'Profile & settings' : mode === 'login' ? 'Welcome back' : mode === 'signup' ? 'Create your account' : mode === 'recovery' ? 'Choose a new password' : 'Reset password'}</h2>
      <p>{mode === 'settings' ? 'Your profile is visible to members of your shared groups and trips.' : configured ? 'Your account is managed securely by Supabase Authentication.' : 'Add the public Supabase URL and publishable key to .env.local, then restart the app.'}</p>
      {error && <p className="formerror" role="alert">{error}</p>}
      {mode === 'settings' ? <>
        {profileLoading ? <p>Loading profile…</p> : <>
          <label htmlFor="settings-email">Registered email</label><input id="settings-email" type="email" value={session?.user.email ?? ''} readOnly/>
          <label htmlFor="settings-display-name">Display name</label><input id="settings-display-name" value={displayName} onChange={event => setDisplayName(event.target.value)} maxLength={80} required/>
          <label htmlFor="settings-avatar">Avatar image URL (HTTPS)</label><input id="settings-avatar" type="url" value={avatarUrl} onChange={event => setAvatarUrl(event.target.value)} placeholder="https://…"/>
          {avatarUrl.startsWith('https://') && <Image src={avatarUrl} alt="Avatar preview" width={52} height={52} unoptimized referrerPolicy="no-referrer" style={{width:52,height:52,objectFit:'cover',borderRadius:'50%',border:'1px solid var(--line)'}}/>}
          <label htmlFor="settings-password">New password (optional)</label><input id="settings-password" type="password" autoComplete="new-password" value={settingsPassword} onChange={event => setSettingsPassword(event.target.value)}/>
          {settingsPassword && <div className="passwordrules" aria-live="polite"><div className="strengthrow"><span>Password strength</span><b className={`strength-${settingsStrength.toLowerCase()}`}>{settingsStrength}</b></div><div className="strengthtrack"><i className={`strengthfill strengthfill-${settingsStrength.toLowerCase()}`}/></div>{requirements(settingsRequirements)}</div>}
          {session?.user.created_at && <p>Member since {new Date(session.user.created_at).toLocaleDateString()}</p>}
          <button className="primary full" type="submit" disabled={busy || !configured || (Boolean(settingsPassword) && !isStrongPassword(settingsPassword))}>{busy ? 'Saving…' : 'Save settings'}</button>
          <button className="textbutton full" type="button" onClick={() => void signOut()} disabled={busy}>{busy ? 'Please wait…' : 'Sign out'}</button>
        </>}
      </> : <>
        {mode !== 'recovery' && <><label htmlFor="auth-email">Email</label><input id="auth-email" type="email" autoComplete="email" value={email} onChange={event => setEmail(event.target.value)} required disabled={!configured}/></>}
        {mode === 'signup' && <><label htmlFor="auth-name">Name</label><input id="auth-name" autoComplete="name" value={displayName} onChange={event => setDisplayName(event.target.value)} maxLength={80} disabled={!configured}/></>}
        {mode !== 'reset' && <><label htmlFor="auth-password">Password</label><div className="passwordfield"><input id="auth-password" type={showPassword ? 'text' : 'password'} autoComplete={mode === 'signup' || mode === 'recovery' ? 'new-password' : 'current-password'} value={password} onChange={event => setPassword(event.target.value)} required disabled={!configured}/><button className="passwordtoggle" type="button" aria-label={showPassword ? 'Hide password' : 'Show password'} aria-pressed={showPassword} onClick={() => setShowPassword(value => !value)} disabled={!configured}>{showPassword ? <EyeOff size={18}/> : <Eye size={18}/>}</button></div>
          {mode === 'signup' && <div className="passwordrules" aria-live="polite"><div className="strengthrow"><span>Password strength</span><b className={`strength-${passwordStrength.toLowerCase()}`}>{passwordStrength}</b></div><div className="strengthtrack"><i className={`strengthfill strengthfill-${passwordStrength.toLowerCase()}`}/></div>{requirements(passwordRequirements)}</div>}
        </>}
        <button className="primary full" type="submit" disabled={busy || !configured || (mode === 'signup' && !isStrongPassword(password))}>{busy ? 'Please wait…' : mode === 'login' ? 'Sign in' : mode === 'signup' ? 'Create account' : mode === 'recovery' ? 'Update password' : 'Send reset link'}</button>
        <div className="authlinks">{mode !== 'login' && <button type="button" onClick={() => { setMode('login'); setError(''); }}>Sign in</button>}{mode !== 'signup' && <button type="button" onClick={() => { setMode('signup'); setError(''); }}>Create account</button>}{mode !== 'reset' && <button type="button" onClick={() => { setMode('reset'); setError(''); }}>Forgot password?</button>}</div>
      </>}
    </form></div>}
  </>;
}
