import { createContext, useContext, type ReactNode } from 'react';
import { rpc } from '@/lib/api';
import { env } from '@/lib/env';
import type { PublicEvent } from '@/lib/types';
import { useAsync, type AsyncState } from '@/lib/useAsync';

const Ctx = createContext<AsyncState<PublicEvent | null> | null>(null);

export function PublicEventProvider({ children }: { children: ReactNode }) {
  const state = useAsync(() => rpc<PublicEvent | null>('get_public_event', { p_slug: env.eventSlug }), []);
  return <Ctx.Provider value={state}>{children}</Ctx.Provider>;
}

export function usePublicEvent(): AsyncState<PublicEvent | null> {
  const ctx = useContext(Ctx);
  if (!ctx) throw new Error('PublicEventProvider manquant');
  return ctx;
}
