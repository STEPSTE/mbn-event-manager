// Messages d'erreur en français pour les codes métier renvoyés par l'API.
// Le détail fourni par le serveur est prioritaire lorsqu'il existe.
export const ERROR_MESSAGES: Record<string, string> = {
  NETWORK: 'Connexion impossible. Vérifiez votre connexion internet puis réessayez.',
  CONFIGURATION: "L'application n'est pas encore configurée. Contactez l'organisation.",
  PERMISSION_DENIED: "Vous n'avez pas les droits nécessaires pour cette action.",
  UNAUTHENTICATED: 'Votre session a expiré. Merci de vous reconnecter.',
  RATE_LIMITED: 'Trop de tentatives. Merci de patienter quelques minutes avant de réessayer.',
  SPAM_DETECTED: 'Votre demande a été bloquée. Merci de patienter quelques secondes puis de réessayer.',
  BOOKING_CLOSED: 'Les réservations ne sont pas ouvertes pour le moment.',
  NO_SEATS_AVAILABLE: 'Il ne reste plus de place compatible pour ce pass. Vous pouvez rejoindre la liste d’attente.',
  TOO_MANY_BOOKINGS: 'Cette adresse e-mail dispose déjà du nombre maximal de réservations actives.',
  CONSENT_REQUIRED: 'Vous devez accepter les conditions de participation et la politique de confidentialité.',
  BOOKING_NOT_FOUND: 'Réservation introuvable ou lien de suivi expiré.',
  TICKET_NOT_FOUND: 'Billet introuvable.',
  INVALID_BOOKING_STATE: "Cette action n'est pas possible dans l'état actuel de la réservation.",
  FILE_TOO_LARGE: 'Le fichier dépasse la taille maximale de 5 Mo.',
  INVALID_FILE_TYPE: 'Format non accepté. Formats autorisés : PDF, JPEG, PNG, WebP ou HEIC.',
  TOO_MANY_PROOFS: 'Nombre maximal de justificatifs atteint pour cette réservation.',
  UNKNOWN: 'Une erreur inattendue est survenue. Merci de réessayer.',
};

export class AppError extends Error {
  code: string;
  status?: number;
  constructor(code: string, message?: string | null, status?: number) {
    super(message || ERROR_MESSAGES[code] || ERROR_MESSAGES.UNKNOWN);
    this.code = code;
    this.status = status;
  }
}

export function errorMessage(e: unknown): string {
  if (e instanceof AppError) return e.message;
  if (e instanceof Error && e.message) return ERROR_MESSAGES.UNKNOWN;
  return ERROR_MESSAGES.UNKNOWN;
}

export function errorCode(e: unknown): string {
  return e instanceof AppError ? e.code : 'UNKNOWN';
}
