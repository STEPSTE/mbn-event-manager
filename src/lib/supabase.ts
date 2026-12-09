import { createClient } from '@supabase/supabase-js';
import { env, isConfigured } from './env';

export const supabase = createClient(
  env.supabaseUrl || 'http://configuration-manquante.invalid',
  env.supabaseAnonKey || 'configuration-manquante',
  {
    auth: {
      persistSession: true,
      autoRefreshToken: true,
      detectSessionInUrl: true,
      storageKey: 'mbn-admin-session',
    },
    global: { headers: { 'x-client-info': 'mbn-event-manager' } },
  },
);

export { isConfigured };
