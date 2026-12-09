// Configuration publique (variables VITE_*). Aucune clé privée côté navigateur :
// la clé « anon / publishable » est conçue pour être publique, les droits
// étant appliqués en base (RLS + fonctions sécurisées).
export const env = {
  supabaseUrl: (import.meta.env.VITE_SUPABASE_URL as string | undefined)?.replace(/\/+$/, '') ?? '',
  supabaseAnonKey: (import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined) ?? '',
  siteUrl: ((import.meta.env.VITE_PUBLIC_SITE_URL as string | undefined) || window.location.origin).replace(/\/+$/, ''),
  eventSlug: (import.meta.env.VITE_EVENT_SLUG as string | undefined) || null,
  /** Mises à jour en direct (Supabase Realtime) ; désactivées sur la pile locale. */
  realtime: (import.meta.env.VITE_REALTIME as string | undefined) !== 'false',
};

export const isConfigured = Boolean(env.supabaseUrl && env.supabaseAnonKey);
