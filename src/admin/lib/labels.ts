// Libellés et tonalités d'affichage des statuts (back-office).
import type { BadgeTone } from '@/components/ui';

type LabelMap = Record<string, { label: string; tone: BadgeTone }>;

export const BOOKING_STATUS: LabelMap = {
  pending: { label: 'En attente de paiement', tone: 'warning' },
  confirmed: { label: 'Confirmée', tone: 'success' },
  expired: { label: 'Expirée', tone: 'neutral' },
  cancelled: { label: 'Annulée', tone: 'danger' },
  waitlisted: { label: "Liste d'attente", tone: 'info' },
};

export const PAYMENT_STATUS: LabelMap = {
  unpaid: { label: 'Non payé', tone: 'neutral' },
  verifying: { label: 'À vérifier', tone: 'warning' },
  partially_paid: { label: 'Partiel', tone: 'warning' },
  paid: { label: 'Payé', tone: 'success' },
  refused: { label: 'Refusé', tone: 'danger' },
  refunded: { label: 'Remboursé', tone: 'info' },
};

export const PAYMENT_RECORD_STATUS: LabelMap = {
  declared: { label: 'Déclaré — à vérifier', tone: 'warning' },
  validated: { label: 'Validé', tone: 'success' },
  rejected: { label: 'Refusé', tone: 'danger' },
  correction_requested: { label: 'Correction demandée', tone: 'warning' },
};

export const PROOF_STATUS: LabelMap = {
  pending: { label: 'À examiner', tone: 'warning' },
  accepted: { label: 'Accepté', tone: 'success' },
  rejected: { label: 'Refusé', tone: 'danger' },
};

export const TICKET_STATUS: LabelMap = {
  active: { label: 'Actif', tone: 'success' },
  revoked: { label: 'Révoqué', tone: 'danger' },
  cancelled: { label: 'Annulé', tone: 'neutral' },
};

export const ASSIGNMENT_STATUS: LabelMap = {
  temporary: { label: 'Provisoire', tone: 'warning' },
  confirmed: { label: 'Confirmé', tone: 'success' },
  released: { label: 'Libéré', tone: 'neutral' },
};

export const VERIFICATION_STATUS: LabelMap = {
  not_required: { label: 'Non requise', tone: 'neutral' },
  pending: { label: 'À vérifier', tone: 'warning' },
  verified: { label: 'Vérifiée', tone: 'success' },
  rejected: { label: 'Refusée', tone: 'danger' },
};

export const EMAIL_STATUS: LabelMap = {
  pending: { label: 'En file', tone: 'info' },
  processing: { label: 'En cours', tone: 'info' },
  sent: { label: 'Envoyé', tone: 'success' },
  failed: { label: 'Échec', tone: 'danger' },
  cancelled: { label: 'Annulé', tone: 'neutral' },
};

export const EVENT_STATUS: LabelMap = {
  draft: { label: 'Brouillon', tone: 'neutral' },
  published: { label: 'Publié', tone: 'success' },
  closed: { label: 'Clôturé', tone: 'warning' },
  archived: { label: 'Archivé', tone: 'neutral' },
};

export const SEAT_ZONE: Record<string, string> = {
  general: 'Générale',
  admin: 'Prioritaire Administration',
  student: 'Réservée étudiants',
  reserved: 'Réservée (hors attribution)',
};

export const SEAT_STATE: Record<string, string> = {
  active: 'Disponible à l’attribution',
  blocked: 'Bloqué',
  disabled: 'Désactivé',
};

export const TABLE_KIND: Record<string, string> = {
  round: 'Table ronde',
  rect: 'Table rectangulaire',
  row: 'Rangée',
  chair: 'Chaise isolée',
};

export const METHOD_LABEL: Record<string, string> = {
  wero: 'Wero',
  paypal: 'PayPal',
  bank_transfer: 'Virement bancaire',
  cash: 'Espèces',
};

export const SOURCE_LABEL: Record<string, string> = {
  public: 'Site public',
  admin: 'Back-office',
};

export const CATEGORY_SHORT: Record<string, string> = {
  student: 'Étudiant',
  staff: 'Administration',
  guest: 'Invité',
};

export function labelOf(map: LabelMap, key: string | null | undefined): { label: string; tone: BadgeTone } {
  if (!key) return { label: '—', tone: 'neutral' };
  return map[key] ?? { label: key, tone: 'neutral' };
}

/** Libellés lisibles des actions du journal d'audit. */
export const AUDIT_ACTIONS: Record<string, string> = {
  'booking.created': 'Réservation créée',
  'booking.updated': 'Réservation modifiée',
  'booking.confirmed': 'Réservation confirmée',
  'booking.cancelled': 'Réservation annulée',
  'booking.expired': 'Réservation expirée',
  'booking.reactivated': 'Réservation réactivée',
  'booking.note_added': 'Note interne ajoutée',
  'booking.category_verified': 'Catégorie vérifiée',
  'booking.category_rejected': 'Catégorie refusée',
  'booking.tracking_link_requested': 'Nouveau lien de suivi demandé',
  'participant.updated': 'Participant modifié',
  'waitlist.offered': "Place proposée (liste d'attente)",
  'payment.declared': 'Paiement déclaré',
  'payment.validated': 'Paiement validé',
  'payment.rejected': 'Paiement refusé',
  'payment.recorded': 'Paiement enregistré',
  'payment.refunded': 'Remboursement enregistré',
  'payment.proof_uploaded': 'Justificatif déposé',
  'payment.proof_accepted': 'Justificatif accepté',
  'payment.proof_rejected': 'Justificatif refusé',
  'tickets.issued': 'Billets émis',
  'tickets.revoked': 'Billet révoqué',
  'tickets.resent': 'Billets renvoyés',
  'checkin.scan': 'Entrée validée (scan)',
  'checkin.manual': 'Entrée validée (manuelle)',
  'checkin.cancelled': 'Passage annulé',
  'placement.moved': 'Participant déplacé',
  'placement.swapped': 'Sièges échangés',
  'placement.couple_moved': 'Couple déplacé',
  'placement.released': 'Place libérée',
  'placement.locked': 'Placement verrouillé',
  'placement.unlocked': 'Placement déverrouillé',
  'placement.auto_place': 'Placement automatique',
  'placement.reorganized': 'Réorganisation appliquée',
  'placement.seats_state': 'État de sièges modifié',
  'placement.seats_zone': 'Zone de sièges modifiée',
  'placement.table_blocked': 'Table bloquée',
  'placement.table_unblocked': 'Table débloquée',
  'room.created': 'Salle créée',
  'room.updated': 'Salle modifiée',
  'room.layout_saved': 'Plan de salle enregistré',
  'room.admin_quota_applied': 'Quota Administration appliqué',
  'room.template_generated': 'Plan type généré',
  'event.updated': 'Événement modifié',
  'settings.updated': 'Paramètres modifiés',
  'pricing.updated': 'Tarif modifié',
  'category.updated': 'Catégorie modifiée',
  'communications.sent': 'Communication envoyée',
  'communications.retry': 'E-mail relancé',
  'communications.cancelled': 'E-mail annulé',
  'communications.template_updated': 'Modèle d’e-mail modifié',
  'reports.generated': 'Rapport généré',
  'users.roles_updated': 'Rôles modifiés',
  'users.activated': 'Compte activé',
  'users.deactivated': 'Compte désactivé',
  'users.invited': 'Utilisateur invité',
  'users.bootstrap_super_admin': 'Premier super administrateur créé',
  'users.role_permissions_updated': 'Permissions d’un rôle modifiées',
  'gdpr.export': 'Export de données personnelles',
  'gdpr.anonymized': 'Données anonymisées',
};

export function auditLabel(action: string): string {
  return AUDIT_ACTIONS[action] ?? action;
}
