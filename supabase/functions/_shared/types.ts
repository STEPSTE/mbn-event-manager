// Types partagés entre les Edge Functions (Deno) et le frontend (Vite).
// Ces structures correspondent aux objets JSON renvoyés par les fonctions SQL
// get_ticket_document, email_job_context et payment_instructions.

export interface EventInfo {
  name: string;
  organization_name?: string | null;
  starts_at?: string | null;
  ends_at?: string | null;
  doors_open_at?: string | null;
  timezone?: string | null;
  venue_name?: string | null;
  address?: string | null;
  dress_code?: string | null;
  access_conditions?: string | null;
  contact_email?: string | null;
  contact_phone?: string | null;
  logo_url?: string | null;
  currency?: string | null;
  is_demo?: boolean | null;
}

export interface TicketSnapshot {
  participant_name?: string | null;
  category_code?: string | null;
  category_label?: string | null;
  pass_name?: string | null;
  pass_code?: string | null;
  booking_reference?: string | null;
  room_code?: string | null;
  room_name?: string | null;
  table_label?: string | null;
  table_kind?: string | null;
  seat_number?: number | null;
  seat_code?: string | null;
}

/** Billet prêt à être rendu (PDF, page publique, e-mail). */
export interface TicketDocument {
  token: string | null;
  reference: string;
  version: number;
  status: 'active' | 'revoked' | 'cancelled' | string;
  issued_at?: string | null;
  snapshot: TicketSnapshot;
  booking_reference?: string | null;
  event: EventInfo;
}

export type PaymentMethod = 'wero' | 'paypal' | 'bank_transfer' | 'cash';

/** Coordonnées de paiement configurées par l'organisation (aucune valeur inventée). */
export interface PaymentInstructions {
  method: PaymentMethod;
  label: string;
  enabled?: boolean;
  instructions?: string | null;
  beneficiary?: string | null;
  phone?: string | null;
  email?: string | null;
  link?: string | null;
  holder?: string | null;
  iban?: string | null;
  bic?: string | null;
  bank_name?: string | null;
  collector?: string | null;
  location?: string | null;
  hours?: string | null;
}

export interface EmailParticipant {
  participant_id: string;
  first_name: string;
  last_name: string;
  email?: string | null;
  position: number;
  category_code?: string | null;
  category_label?: string | null;
  pass_name?: string | null;
  room_name?: string | null;
  room_code?: string | null;
  table_label?: string | null;
  table_kind?: string | null;
  seat_number?: number | null;
  seat_code?: string | null;
}

export interface EmailBooking {
  id: string;
  reference: string;
  tracking_token?: string | null;
  status: 'pending' | 'confirmed' | 'expired' | 'cancelled' | 'waitlisted' | string;
  payment_status: string;
  total_cents: number;
  amount_paid_cents: number;
  amount_due_cents: number;
  currency: string;
  payment_method: PaymentMethod;
  payment_method_label: string;
  pass_name?: string | null;
  category_label?: string | null;
  seats_count: number;
  expires_at?: string | null;
  cancel_reason?: string | null;
  anonymized?: boolean;
}

export interface EmailTemplate {
  subject: string;
  body_html: string;
  attach_tickets: boolean;
  is_active: boolean;
}

export interface EmailJobInfo {
  id: string;
  template_code: string;
  to_email: string;
  to_name?: string | null;
  payload: Record<string, unknown>;
  attempts?: number;
}

/** Contexte complet renvoyé par email_job_context / admin_email_preview_context. */
export interface EmailContext {
  job?: EmailJobInfo;
  template: EmailTemplate | null;
  event: EventInfo;
  booking: EmailBooking | null;
  participants: EmailParticipant[];
  payment_instructions: PaymentInstructions | null;
  tickets: TicketDocument[];
}
