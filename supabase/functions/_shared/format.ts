// Mise en forme (français, fuseau de l'événement). Sans dépendance :
// utilisable dans Deno, Node (tests) et le navigateur.

export const DEFAULT_TIMEZONE = 'Europe/Paris';

const NARROW_SPACES = /[   ]/g;

/** 1234 → « 12,34 € » */
export function formatCents(cents: number | null | undefined, currency = 'EUR'): string {
  const value = (cents ?? 0) / 100;
  return new Intl.NumberFormat('fr-FR', { style: 'currency', currency: currency || 'EUR' })
    .format(value)
    .replace(NARROW_SPACES, ' ');
}

function toDate(value: string | Date | null | undefined): Date | null {
  if (!value) return null;
  const d = value instanceof Date ? value : new Date(value);
  return Number.isNaN(d.getTime()) ? null : d;
}

/** « samedi 19 décembre 2026 » */
export function formatDate(value: string | Date | null | undefined, timeZone = DEFAULT_TIMEZONE): string | null {
  const d = toDate(value);
  if (!d) return null;
  return new Intl.DateTimeFormat('fr-FR', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric', timeZone }).format(d);
}

/** « 19 déc. 2026 » */
export function formatShortDate(value: string | Date | null | undefined, timeZone = DEFAULT_TIMEZONE): string | null {
  const d = toDate(value);
  if (!d) return null;
  return new Intl.DateTimeFormat('fr-FR', { day: 'numeric', month: 'short', year: 'numeric', timeZone }).format(d);
}

/** « 19 h 30 » */
export function formatTime(value: string | Date | null | undefined, timeZone = DEFAULT_TIMEZONE): string | null {
  const d = toDate(value);
  if (!d) return null;
  const parts = new Intl.DateTimeFormat('fr-FR', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23', timeZone }).formatToParts(d);
  const h = parts.find((p) => p.type === 'hour')?.value ?? '00';
  const m = parts.find((p) => p.type === 'minute')?.value ?? '00';
  return `${Number(h)} h ${m}`;
}

/** « samedi 19 décembre 2026 à 19 h 30 » */
export function formatDateTime(value: string | Date | null | undefined, timeZone = DEFAULT_TIMEZONE): string | null {
  const date = formatDate(value, timeZone);
  const time = formatTime(value, timeZone);
  return date && time ? `${date} à ${time}` : null;
}

/** « 19/12/2026 19:30 » (exports, tableaux) */
export function formatCompactDateTime(value: string | Date | null | undefined, timeZone = DEFAULT_TIMEZONE): string {
  const d = toDate(value);
  if (!d) return '';
  return new Intl.DateTimeFormat('fr-FR', {
    day: '2-digit', month: '2-digit', year: 'numeric', hour: '2-digit', minute: '2-digit', hourCycle: 'h23', timeZone,
  }).format(d).replace(',', '');
}

export function capitalize(s: string | null | undefined): string {
  if (!s) return '';
  return s.charAt(0).toUpperCase() + s.slice(1);
}

/** Libellé de placement : « Salle 204 · Table T03 · Place 5 » */
export function placementLabel(p: {
  room_name?: string | null; table_label?: string | null; table_kind?: string | null; seat_number?: number | null;
}): string | null {
  if (!p.room_name) return null;
  const parts = [p.room_name];
  if (p.table_label) parts.push(`${p.table_kind === 'row' ? 'Rang' : 'Table'} ${p.table_label}`);
  if (p.seat_number != null) parts.push(`Place ${p.seat_number}`);
  return parts.join(' · ');
}

export function escapeHtml(value: unknown): string {
  return String(value ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

/** Encodage base64 d'un tableau d'octets (pièces jointes). */
export function bytesToBase64(bytes: Uint8Array): string {
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}
