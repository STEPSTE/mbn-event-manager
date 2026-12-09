// Format du contenu des QR codes : préfixe de version + jeton opaque révocable.
export const QR_PREFIX = 'MBNT1.';

export function ticketQrPayload(token: string): string {
  return QR_PREFIX + token;
}

export function ticketFileName(ticket: { reference: string }): string {
  return `billet-${ticket.reference}.pdf`;
}

/** Extrait le jeton d'un contenu scanné (QR « MBNT1.<jeton> » ou URL /billet/<jeton>). */
export function extractTicketToken(scanned: string): string {
  const raw = scanned.trim();
  const url = raw.match(/\/billet\/([A-Za-z0-9_-]+)/);
  if (url) return url[1];
  return raw.startsWith(QR_PREFIX) ? raw.slice(QR_PREFIX.length) : raw;
}
