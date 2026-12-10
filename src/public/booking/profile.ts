// Profil connu grâce au QR code scanné : deux QR codes distincts sont affichés
// (un pour les étudiants, un pour l'administration), chacun pointant vers
// /reserver?profil=… . Le profil n'est donc pas demandé dans le formulaire.
// Il est gardé en sessionStorage (simple confort de navigation, jamais une
// source de vérité : la catégorie est revalidée côté serveur et le profil
// « Administration » reste soumis à vérification par un gestionnaire).

export type QrProfile = 'student' | 'staff';

export const PROFILE_PARAM = 'profil';
export const PROFILE_SLUGS: Record<QrProfile, string> = { student: 'etudiant', staff: 'administration' };
const STORAGE_KEY = 'mbn.profil';

const ALIASES: Record<string, QrProfile> = {
  etudiant: 'student', etudiants: 'student', student: 'student',
  administration: 'staff', admin: 'staff', personnel: 'staff', staff: 'staff',
};

export function parseProfile(raw: string | null | undefined): QrProfile | null {
  if (!raw) return null;
  const key = raw.normalize('NFD').replace(/[̀-ͯ]/g, '').trim().toLowerCase();
  return ALIASES[key] ?? null;
}

/** Profil issu de l'URL (prioritaire), sinon celui mémorisé pour la session. */
export function resolveProfile(search: URLSearchParams, storage: Pick<Storage, 'getItem' | 'setItem'> | null): QrProfile | null {
  const fromUrl = parseProfile(search.get(PROFILE_PARAM));
  try {
    if (fromUrl) { storage?.setItem(STORAGE_KEY, fromUrl); return fromUrl; }
    return parseProfile(storage?.getItem(STORAGE_KEY));
  } catch {
    return fromUrl;
  }
}

export function bookingUrl(siteUrl: string, profile: QrProfile): string {
  return `${siteUrl.replace(/\/+$/, '')}/reserver?${PROFILE_PARAM}=${PROFILE_SLUGS[profile]}`;
}

function safeSessionStorage(): Storage | null {
  try { return typeof window !== 'undefined' ? window.sessionStorage : null; } catch { return null; }
}
export { safeSessionStorage };
