// Session du personnel : authentification Supabase, profil (admin_me),
// permissions et événement sélectionné.
import {
  createContext, useCallback, useContext, useEffect, useMemo, useState, type ReactNode,
} from 'react';
import type { Session } from '@supabase/supabase-js';
import { supabase } from '@/lib/supabase';
import { rpc } from '@/lib/api';
import { errorCode } from '@/lib/errors';
import type { AdminEventRef, AdminMe } from './lib/types';

type Status = 'loading' | 'signed_out' | 'ready' | 'forbidden' | 'error';

interface AdminContextValue {
  status: Status;
  session: Session | null;
  me: AdminMe | null;
  /** Événement en cours de gestion */
  event: AdminEventRef | null;
  eventId: string;
  setEventId: (id: string) => void;
  can: (permission: string) => boolean;
  canAny: (...permissions: string[]) => boolean;
  reloadMe: () => Promise<void>;
  signOut: () => Promise<void>;
  /** Récupération de mot de passe / invitation en cours (lien e-mail) */
  passwordRecovery: boolean;
  clearPasswordRecovery: () => void;
}

const AdminContext = createContext<AdminContextValue | null>(null);
const EVENT_KEY = 'mbn-admin-event';

export function AdminProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<Session | null>(null);
  const [sessionLoaded, setSessionLoaded] = useState(false);
  const [me, setMe] = useState<AdminMe | null>(null);
  const [status, setStatus] = useState<Status>('loading');
  const [eventId, setEventIdState] = useState<string>(() => sessionStorage.getItem(EVENT_KEY) ?? '');
  const [passwordRecovery, setPasswordRecovery] = useState(() => /type=(recovery|invite)/.test(window.location.hash));

  useEffect(() => {
    let active = true;
    void supabase.auth.getSession().then(({ data }) => {
      if (!active) return;
      setSession(data.session);
      setSessionLoaded(true);
    });
    const { data: sub } = supabase.auth.onAuthStateChange((event, s) => {
      setSession(s);
      setSessionLoaded(true);
      if (event === 'PASSWORD_RECOVERY') setPasswordRecovery(true);
      if (event === 'SIGNED_OUT') setMe(null);
    });
    return () => {
      active = false;
      sub.subscription.unsubscribe();
    };
  }, []);

  const userId = session?.user.id;
  const loadMe = useCallback(async () => {
    if (!userId) {
      setMe(null);
      setStatus('signed_out');
      return;
    }
    try {
      const data = await rpc<AdminMe | null>('admin_me');
      if (!data) {
        setMe(null);
        setStatus('forbidden');
        return;
      }
      setMe(data);
      setStatus(data.is_active && data.permissions.length > 0 ? 'ready' : 'forbidden');
    } catch (e) {
      const code = errorCode(e);
      setStatus(code === 'PERMISSION_DENIED' || code === 'NOT_STAFF' || code === 'ACCOUNT_DISABLED' ? 'forbidden' : 'error');
    }
  }, [userId]);

  useEffect(() => {
    if (!sessionLoaded) return;
    void loadMe();
  }, [sessionLoaded, loadMe]);

  const events = me?.events ?? [];
  const event = events.find((e) => e.id === eventId) ?? events[0] ?? null;

  const setEventId = useCallback((id: string) => {
    sessionStorage.setItem(EVENT_KEY, id);
    setEventIdState(id);
  }, []);

  const value = useMemo<AdminContextValue>(() => {
    const perms = new Set(me?.permissions ?? []);
    return {
      status,
      session,
      me,
      event,
      eventId: event?.id ?? '',
      setEventId,
      can: (p) => perms.has(p),
      canAny: (...ps) => ps.some((p) => perms.has(p)),
      reloadMe: loadMe,
      signOut: async () => {
        await supabase.auth.signOut();
        sessionStorage.removeItem(EVENT_KEY);
      },
      passwordRecovery,
      clearPasswordRecovery: () => setPasswordRecovery(false),
    };
  }, [status, session, me, event, setEventId, loadMe, passwordRecovery]);

  return <AdminContext.Provider value={value}>{children}</AdminContext.Provider>;
}

export function useAdmin(): AdminContextValue {
  const ctx = useContext(AdminContext);
  if (!ctx) throw new Error('AdminProvider manquant');
  return ctx;
}
