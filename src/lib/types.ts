import type { PaymentInstructions, PaymentMethod, TicketSnapshot } from '@shared/types.ts';

export type { PaymentInstructions, PaymentMethod };

export type BookingWindow = 'open' | 'not_yet_open' | 'closed' | 'unavailable';
export type CategoryCode = 'student' | 'staff' | 'guest';

export interface PublicPass {
  id: string;
  code: 'solo' | 'couple' | string;
  name: string;
  description: string | null;
  price_cents: number;
  seats_count: 1 | 2;
  available: boolean;
}

export interface PublicCategory {
  code: CategoryCode;
  label: string;
  description: string | null;
  requires_verification: boolean;
  passes: PublicPass[];
}

export interface PublicEventInfo {
  id: string;
  slug: string;
  name: string;
  organization_name: string | null;
  description: string | null;
  status: string;
  timezone: string;
  currency: string;
  starts_at: string | null;
  ends_at: string | null;
  doors_open_at: string | null;
  venue_name: string | null;
  address: string | null;
  dress_code: string | null;
  access_conditions: string | null;
  participation_terms: string | null;
  contact_email: string | null;
  contact_phone: string | null;
  logo_url: string | null;
  poster_url: string | null;
  booking_opens_at: string | null;
  booking_closes_at: string | null;
  hold_duration_hours: number | null;
  terms_version: string | null;
  data_retention_days: number;
  is_demo: boolean;
}

export interface LegalInfo {
  publisher_name?: string;
  publisher_address?: string;
  publisher_registration?: string;
  publication_director?: string;
  host_frontend?: string;
  host_backend?: string;
  dpo_contact?: string;
  privacy_extra?: string;
}

export interface FaqItem {
  question: string;
  answer: string;
}

export interface PublicEvent {
  event: PublicEventInfo;
  booking_state: BookingWindow;
  capacity: { total: number; available: number };
  availability: Record<'student' | 'staff', { free_seats: number; couple_available: boolean }>;
  categories: PublicCategory[];
  partner_categories: Array<{ code: CategoryCode; label: string }>;
  payment_methods: Array<PaymentInstructions & { code: PaymentMethod; enabled: boolean }>;
  legal: LegalInfo;
  faq: FaqItem[];
}

export interface CreateBookingResult {
  booking_id: string;
  reference: string;
  tracking_token: string;
  status: 'pending' | 'confirmed' | 'waitlisted';
  payment_status: string;
  total_cents: number;
  currency: string;
  payment_method: PaymentMethod;
  expires_at: string | null;
}

export interface TrackedBooking {
  booking: {
    id: string;
    reference: string;
    status: 'pending' | 'confirmed' | 'expired' | 'cancelled' | 'waitlisted';
    payment_status: 'unpaid' | 'verifying' | 'partially_paid' | 'paid' | 'refused' | 'refunded';
    category_verification: 'not_required' | 'pending' | 'verified' | 'rejected';
    created_at: string;
    expires_at: string | null;
    total_cents: number;
    amount_paid_cents: number;
    amount_due_cents: number;
    currency: string;
    payment_method: PaymentMethod;
    payment_method_label: string;
    pass_name: string;
    pass_code: string;
    category_label: string;
    seats_count: number;
    confirmed_at: string | null;
    cancelled_at: string | null;
    expired_at: string | null;
    cancel_reason: string | null;
  };
  participants: Array<{
    position: number;
    first_name: string;
    last_name: string;
    category_label: string;
    placement: null | {
      room_name: string; room_code: string; table_label: string | null; table_kind: string | null;
      seat_number: number | null; seat_code: string;
    };
  }>;
  payments: Array<{
    kind: 'payment' | 'refund';
    status: 'declared' | 'validated' | 'rejected' | 'correction_requested';
    method: PaymentMethod;
    amount_cents: number;
    transaction_reference: string | null;
    declared_at: string | null;
    validated_at: string | null;
    rejection_reason: string | null;
  }>;
  proofs: Array<{ status: 'pending' | 'accepted' | 'rejected'; uploaded_at: string; review_note: string | null }>;
  payment_instructions: PaymentInstructions;
  tickets: Array<{ token: string; reference: string; version: number; status: string; participant_name: string }>;
  event: {
    name: string; starts_at: string | null; ends_at: string | null; timezone: string;
    venue_name: string | null; address: string | null; contact_email: string | null;
  };
  can_upload_proof: boolean;
}

export interface PublicTicket {
  ticket: {
    token: string | null;
    reference: string;
    version: number;
    status: 'active' | 'revoked' | 'cancelled';
    issued_at: string;
    revoked_at: string | null;
    snapshot: TicketSnapshot;
    has_newer_version: boolean;
  };
  booking: { reference: string; status: string };
  event: {
    name: string; organization_name: string | null; starts_at: string | null; ends_at: string | null;
    doors_open_at: string | null; timezone: string; venue_name: string | null; address: string | null;
    access_conditions: string | null; dress_code: string | null; logo_url: string | null; contact_email: string | null;
  };
}
