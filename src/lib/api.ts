import { FunctionsHttpError } from '@supabase/supabase-js';
import { AppError } from './errors';
import { isConfigured, supabase } from './supabase';

interface PgError {
  message?: string;
  details?: string | null;
  hint?: string | null;
  code?: string;
}

function toAppError(error: PgError): AppError {
  const msg = error.message ?? '';
  if (/^[A-Z][A-Z_]+$/.test(msg)) return new AppError(msg, error.details);
  if (error.code === '42501') return new AppError('PERMISSION_DENIED', error.details);
  if (error.code === 'PGRST301' || error.code === 'PGRST303') return new AppError('UNAUTHENTICATED');
  if (/fetch|network|Failed to fetch|NetworkError/i.test(msg)) return new AppError('NETWORK');
  return new AppError('UNKNOWN');
}

/** Appel d'une fonction SQL exposée (RPC). Lève une AppError en cas d'échec. */
export async function rpc<T>(fn: string, args?: Record<string, unknown>): Promise<T> {
  if (!isConfigured) throw new AppError('CONFIGURATION');
  let result;
  try {
    result = await supabase.rpc(fn, args ?? {});
  } catch {
    throw new AppError('NETWORK');
  }
  if (result.error) throw toAppError(result.error);
  return result.data as T;
}

/** Appel d'une Edge Function (corps JSON ou multipart). */
export async function callFunction<T>(name: string, body: FormData | Record<string, unknown>): Promise<T> {
  if (!isConfigured) throw new AppError('CONFIGURATION');
  const { data, error } = await supabase.functions.invoke(name, { body });
  if (error) {
    if (error instanceof FunctionsHttpError) {
      const res = error.context as Response;
      const payload = await res.json().catch(() => ({} as Record<string, string>));
      throw new AppError(payload.error ?? 'UNKNOWN', payload.message, res.status);
    }
    throw new AppError('NETWORK');
  }
  return data as T;
}
