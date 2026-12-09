// Utilitaires communs aux Edge Functions (Deno uniquement).
import { createClient, type SupabaseClient } from '@supabase/supabase-js';

export function env(name: string, required = true): string {
  const value = Deno.env.get(name)?.trim() ?? '';
  if (!value && required) throw new ConfigError(`Variable d'environnement manquante : ${name}`);
  return value;
}

export class ConfigError extends Error {}

export class HttpError extends Error {
  constructor(public status: number, public code: string, message: string) {
    super(message);
  }
}

function allowedOrigins(): string[] {
  const list = (Deno.env.get('ALLOWED_ORIGINS') ?? '').split(',').map((s) => s.trim()).filter(Boolean);
  const site = Deno.env.get('PUBLIC_SITE_URL')?.trim();
  if (site) list.push(new URL(site).origin);
  return list;
}

export function corsHeaders(req: Request): Record<string, string> {
  const origin = req.headers.get('origin') ?? '';
  const allowed = allowedOrigins();
  const headers: Record<string, string> = {
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
    'Access-Control-Max-Age': '86400',
    Vary: 'Origin',
  };
  if (origin && allowed.includes(origin)) headers['Access-Control-Allow-Origin'] = origin;
  return headers;
}

export function json(req: Request, status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders(req), 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' },
  });
}

/** Enveloppe commune : CORS, méthode POST, erreurs normalisées. */
export function handler(fn: (req: Request) => Promise<Response>) {
  return async (req: Request): Promise<Response> => {
    if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: corsHeaders(req) });
    if (req.method !== 'POST') return json(req, 405, { error: 'METHOD_NOT_ALLOWED', message: 'Méthode non autorisée.' });
    try {
      return await fn(req);
    } catch (e) {
      if (e instanceof HttpError) return json(req, e.status, { error: e.code, message: e.message });
      if (e instanceof ConfigError) {
        console.error(e.message);
        return json(req, 500, { error: 'CONFIGURATION', message: 'Service temporairement indisponible (configuration).' });
      }
      console.error(e);
      return json(req, 500, { error: 'INTERNAL', message: 'Erreur interne. Merci de réessayer plus tard.' });
    }
  };
}

/** Client « service_role » : réservé au code serveur, jamais exposé. */
export function adminClient(): SupabaseClient {
  return createClient(env('SUPABASE_URL'), env('SUPABASE_SERVICE_ROLE_KEY'), {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

/** Client agissant avec le jeton de l'utilisateur appelant (droits vérifiés en base). */
export function userClient(req: Request): SupabaseClient {
  const authorization = req.headers.get('authorization') ?? '';
  if (!/^Bearer\s+\S+/i.test(authorization)) throw new HttpError(401, 'UNAUTHENTICATED', 'Authentification requise.');
  return createClient(env('SUPABASE_URL'), env('SUPABASE_ANON_KEY'), {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: authorization } },
  });
}

export interface StaffProfile {
  id: string;
  email: string;
  is_active: boolean;
  permissions: string[];
}

export async function requireStaffPermission(req: Request, permission: string): Promise<{ me: StaffProfile; client: SupabaseClient }> {
  const client = userClient(req);
  const { data, error } = await client.rpc('admin_me');
  if (error || !data) throw new HttpError(401, 'UNAUTHENTICATED', 'Session invalide ou expirée.');
  const me = data as StaffProfile;
  if (!me.is_active || !Array.isArray(me.permissions) || !me.permissions.includes(permission)) {
    throw new HttpError(403, 'PERMISSION_DENIED', "Vous n'avez pas les droits nécessaires pour cette action.");
  }
  return { me, client };
}

/** Comparaison à temps constant (secrets). */
export function safeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const x = enc.encode(a);
  const y = enc.encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

export function clientIp(req: Request): string | null {
  const raw = req.headers.get('cf-connecting-ip') ?? req.headers.get('x-real-ip') ?? req.headers.get('x-forwarded-for') ?? '';
  const ip = raw.split(',')[0].trim();
  return ip || null;
}

export async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

/** Erreur PostgREST → réponse HTTP (code métier stable + message français). */
export function rpcError(error: { message?: string; details?: string | null; code?: string }): HttpError {
  const code = error.message && /^[A-Z_]+$/.test(error.message) ? error.message : 'RPC_ERROR';
  const status = code === 'PERMISSION_DENIED' || error.code === '42501' ? 403
    : code.endsWith('NOT_FOUND') ? 404
    : code === 'RATE_LIMITED' ? 429
    : code === 'RPC_ERROR' ? 500 : 400;
  return new HttpError(status, code, error.details || 'La demande n’a pas pu être traitée.');
}
