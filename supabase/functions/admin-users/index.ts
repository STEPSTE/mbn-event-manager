// =============================================================================
// Edge Function « admin-users » — gestion des comptes du back-office
//   • invite     : invitation par e-mail (aucun mot de passe défini par l'équipe)
//   • send_reset : envoi d'un lien de réinitialisation du mot de passe
// L'appelant doit disposer de la permission « users.manage ». L'attribution des
// rôles est exécutée avec SON jeton (contrôles et journal d'audit en base).
// =============================================================================
import { adminClient, env, handler, HttpError, json, requireStaffPermission, rpcError } from '../_shared/server/http.ts';

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/;

Deno.serve(handler(async (req) => {
  const { client } = await requireStaffPermission(req, 'users.manage');
  const body = await req.json().catch(() => null) as Record<string, unknown> | null;
  if (!body) throw new HttpError(400, 'INVALID_PAYLOAD', 'Requête invalide.');
  const site = env('PUBLIC_SITE_URL').replace(/\/+$/, '');
  const db = adminClient();

  if (body.action === 'invite') {
    const email = String(body.email ?? '').trim().toLowerCase();
    const fullName = String(body.full_name ?? '').trim().slice(0, 120) || null;
    const roles = Array.isArray(body.roles) ? body.roles.map(String) : [];
    if (!EMAIL_RE.test(email)) throw new HttpError(400, 'INVALID_EMAIL', 'Adresse e-mail invalide.');
    if (roles.length === 0) throw new HttpError(400, 'INVALID_PAYLOAD', 'Sélectionnez au moins un rôle.');

    let userId: string | null = null;
    let invited = false;
    const { data, error } = await db.auth.admin.inviteUserByEmail(email, {
      data: fullName ? { full_name: fullName } : undefined,
      redirectTo: `${site}/admin/mot-de-passe`,
    });
    if (!error && data.user) {
      userId = data.user.id;
      invited = true;
    } else {
      // Compte déjà existant : on retrouve son profil
      const { data: profile } = await db.from('profiles').select('id').eq('email', email).maybeSingle();
      if (!profile) {
        console.error(`Invitation impossible : ${error?.message}`);
        throw new HttpError(502, 'INVITE_FAILED', 'L’invitation n’a pas pu être envoyée. Vérifiez la configuration SMTP de Supabase Auth.');
      }
      userId = profile.id;
    }

    const { error: rolesError } = await client.rpc('admin_set_user_roles', { p_user_id: userId, p_role_codes: roles });
    if (rolesError) throw rpcError(rolesError);
    if (fullName) {
      const { error: profileError } = await client.rpc('admin_update_profile', { p_user_id: userId, p_full_name: fullName });
      if (profileError) throw rpcError(profileError);
    }
    return json(req, 200, { ok: true, user_id: userId, invited });
  }

  if (body.action === 'send_reset') {
    const userId = String(body.user_id ?? '');
    const { data: profile } = await db.from('profiles').select('email, is_active').eq('id', userId).maybeSingle();
    if (!profile?.email) throw new HttpError(404, 'USER_NOT_FOUND', 'Compte introuvable.');
    if (!profile.is_active) throw new HttpError(409, 'USER_INACTIVE', 'Ce compte est désactivé.');
    const { error } = await db.auth.resetPasswordForEmail(profile.email, { redirectTo: `${site}/admin/mot-de-passe` });
    if (error) {
      console.error(`Réinitialisation impossible : ${error.message}`);
      throw new HttpError(502, 'RESET_FAILED', 'Le lien n’a pas pu être envoyé. Réessayez plus tard.');
    }
    return json(req, 200, { ok: true });
  }

  throw new HttpError(400, 'INVALID_ACTION', 'Action inconnue.');
}));
