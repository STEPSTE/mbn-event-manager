import { capitalize, formatDate, formatDateTime, formatTime } from '@shared/format.ts';
import type { PublicEventInfo } from '@/lib/types';

export function eventDateLabel(e: Pick<PublicEventInfo, 'starts_at' | 'timezone'>): string {
  return capitalize(formatDate(e.starts_at, e.timezone)) || 'Date à confirmer';
}

export function eventTimeLabel(e: Pick<PublicEventInfo, 'starts_at' | 'ends_at' | 'timezone'>): string | null {
  const start = formatTime(e.starts_at, e.timezone);
  if (!start) return null;
  const end = formatTime(e.ends_at, e.timezone);
  return end ? `${start} – ${end}` : `À partir de ${start}`;
}

export function bookingWindowText(state: string, e: PublicEventInfo): string {
  switch (state) {
    case 'not_yet_open':
      return e.booking_opens_at
        ? `Ouverture des réservations le ${formatDateTime(e.booking_opens_at, e.timezone)}.`
        : 'Les réservations ouvriront prochainement.';
    case 'closed':
      return 'Les réservations sont closes.';
    case 'unavailable':
      return 'La billetterie ouvrira prochainement.';
    default:
      return e.booking_closes_at ? `Réservations ouvertes jusqu’au ${formatDateTime(e.booking_closes_at, e.timezone)}.` : 'Réservations ouvertes.';
  }
}
