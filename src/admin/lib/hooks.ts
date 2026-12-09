// Petits hooks partagés du back-office.
import { useCallback, useEffect, useMemo, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { rpc } from '@/lib/api';
import { useAsync } from '@/lib/useAsync';
import { useDebounced } from '../components/common';
import type { RoomSummary } from './types';

/** Filtres conservés dans l'URL (partageables, retour arrière conservé). */
export function useUrlFilters<K extends string>(keys: readonly K[]) {
  const [params, setParams] = useSearchParams();
  const values = useMemo(
    () => Object.fromEntries(keys.map((k) => [k, params.get(k) ?? ''])) as Record<K, string>,
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [params.toString()],
  );
  const set = useCallback((patch: Partial<Record<K, string>>, resetPage = true) => {
    setParams((prev) => {
      const next = new URLSearchParams(prev);
      for (const [k, v] of Object.entries(patch) as Array<[string, string | undefined]>) {
        if (v) next.set(k, v); else next.delete(k);
      }
      if (resetPage && !('page' in patch)) next.delete('page');
      return next;
    }, { replace: true });
  }, [setParams]);
  return [values, set] as const;
}

/** Paramètres de liste sans valeurs vides. */
export function compact(obj: Record<string, unknown>): Record<string, unknown> {
  return Object.fromEntries(Object.entries(obj).filter(([, v]) => v !== '' && v !== null && v !== undefined && v !== false));
}

export function useRooms(eventId: string) {
  return useAsync(() => rpc<RoomSummary[]>('admin_list_rooms', { p_event_id: eventId }), [eventId]);
}

/** Récupère toutes les lignes d'une liste paginée (exports). */
export async function fetchAll<T>(fn: string, eventId: string, params: Record<string, unknown>, pageSize = 500): Promise<T[]> {
  const all: T[] = [];
  for (let offset = 0; offset < 20_000; offset += pageSize) {
    const res = await rpc<{ rows: T[]; total: number }>(fn, { p_event_id: eventId, p_params: { ...params, limit: pageSize, offset } });
    all.push(...res.rows);
    if (all.length >= res.total || res.rows.length === 0) break;
  }
  return all;
}

/** Champ de recherche avec application différée (300 ms) au filtre d'URL. */
export function useSearchField(value: string, apply: (v: string) => void): [string, (v: string) => void] {
  const [text, setText] = useState(value);
  const debounced = useDebounced(text);
  useEffect(() => {
    if (debounced !== value) apply(debounced);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [debounced]);
  return [text, setText];
}
