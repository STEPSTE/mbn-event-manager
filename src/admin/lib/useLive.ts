// Rafraîchissement automatique des écrans : signaux Supabase Realtime
// (checkins, payments, seat_assignments) + interrogation périodique de secours.
import { useEffect, useRef } from 'react';
import { supabase } from '@/lib/supabase';
import { env } from '@/lib/env';

export function useLive(
  reload: () => void | Promise<void>,
  { eventId, tables = [], intervalMs = 30_000, enabled = true }: {
    eventId: string; tables?: Array<'checkins' | 'payments' | 'seat_assignments'>; intervalMs?: number; enabled?: boolean;
  },
): void {
  const ref = useRef(reload);
  useEffect(() => {
    ref.current = reload;
  }, [reload]);

  useEffect(() => {
    if (!enabled || !eventId) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const trigger = () => {
      clearTimeout(timer);
      timer = setTimeout(() => {
        if (document.visibilityState === 'visible') void ref.current();
      }, 800);
    };
    const poll = setInterval(trigger, intervalMs);
    const onVisible = () => {
      if (document.visibilityState === 'visible') trigger();
    };
    document.addEventListener('visibilitychange', onVisible);

    let channel: ReturnType<typeof supabase.channel> | null = null;
    if (env.realtime && tables.length > 0) {
      channel = supabase.channel(`mbn-${eventId}-${tables.join('-')}-${Math.random().toString(36).slice(2, 8)}`);
      for (const table of tables) {
        channel.on('postgres_changes', { event: '*', schema: 'public', table, filter: `event_id=eq.${eventId}` }, trigger);
      }
      channel.subscribe();
    }
    return () => {
      clearTimeout(timer);
      clearInterval(poll);
      document.removeEventListener('visibilitychange', onVisible);
      if (channel) void supabase.removeChannel(channel);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [eventId, enabled, intervalMs, tables.join(',')]);
}
