// Structures renvoyées par les fonctions SQL d'administration.
import type { PaymentMethod } from '@shared/types.ts';

export interface AdminEventRef {
  id: string;
  name: string;
  slug: string;
  status: string;
  is_demo: boolean;
  starts_at: string | null;
}

export interface AdminMe {
  id: string;
  email: string;
  full_name: string | null;
  is_active: boolean;
  roles: Array<{ code: string; name: string }>;
  permissions: string[];
  events: AdminEventRef[];
}

export interface Paged<T> {
  rows: T[];
  total: number;
}

export interface BookingRow {
  id: string;
  reference: string;
  status: string;
  source: string;
  is_demo: boolean;
  pass_code: string;
  pass_name: string;
  category_code: string;
  category_label: string;
  primary_name: string | null;
  primary_email: string | null;
  primary_phone: string | null;
  institution: string | null;
  seats_count: number;
  total_cents: number;
  amount_paid_cents: number;
  payment_method: PaymentMethod;
  payment_status: string;
  pending_proofs: number;
  tickets_active: number;
  needs_attention: boolean;
  attention_reason: string | null;
  placement: string | null;
  placement_status: string | null;
  rooms: string | null;
  category_verification: string;
  created_at: string;
  expires_at: string | null;
}

export interface Assignment {
  id: string;
  locked: boolean;
  method: string;
  status: string;
  room_id: string;
  seat_id: string;
  room_code: string;
  room_name: string;
  seat_code: string;
  seat_number: number;
  table_label: string;
}

export interface BookingParticipant {
  id: string;
  position: number;
  first_name: string;
  last_name: string;
  email: string | null;
  phone: string | null;
  institution: string | null;
  campus: string | null;
  class_name: string | null;
  job_title: string | null;
  category_code: string;
  category_label: string;
  assignment: Assignment | null;
  ticket: { id: string; reference: string; status: string; version: number; issued_at: string } | null;
  checkin: { id: string; checked_in_at: string; method: string } | null;
}

export interface PaymentRecord {
  id: string;
  kind: 'payment' | 'refund';
  status: string;
  method: PaymentMethod;
  amount_cents: number;
  transaction_reference: string | null;
  payer_comment: string | null;
  internal_note: string | null;
  rejection_reason: string | null;
  declared_at: string;
  validated_at: string | null;
  validated_by_name?: string | null;
}

export interface ProofRecord {
  id: string;
  payment_id: string | null;
  storage_path: string;
  mime_type: string;
  size_bytes?: number;
  original_name: string | null;
  status: string;
  uploaded_at: string;
  reviewed_at?: string | null;
  review_note?: string | null;
}

export interface BookingDetail extends BookingRow {
  event_id: string;
  user_comment: string | null;
  cancel_reason: string | null;
  confirmed_at: string | null;
  cancelled_at: string | null;
  expired_at: string | null;
  anonymized_at: string | null;
  consent_accepted_at: string | null;
  consent_version: string | null;
  amount_refunded_cents: number;
  ticket_type_snapshot: Record<string, unknown>;
  participants: BookingParticipant[];
  payments: PaymentRecord[] | null;
  proofs: ProofRecord[] | null;
  notes: Array<{ id: string; author_name: string | null; body: string; created_at: string }>;
  /** null si le rôle ne permet pas de consulter les e-mails */
  emails: null | Array<{ id: string; status: string; to_email: string; template_code: string; created_at: string; sent_at: string | null; attempts: number; last_error: string | null }>;
  /** null si le rôle ne permet pas de consulter l'historique */
  history: null | Array<{ actor: string; action: string; details: Record<string, unknown>; created_at: string }>;
  waitlist: { position: number; status: string; created_at: string } | null;
}

export interface PaymentRow extends PaymentRecord {
  booking_id: string;
  reference: string;
  primary_name: string | null;
  primary_email: string | null;
  total_cents: number;
  booking_status: string;
  booking_payment_status: string;
  proofs: ProofRecord[];
}

export interface ParticipantRow {
  id: string;
  booking_id: string;
  reference: string;
  position: number;
  first_name: string;
  last_name: string;
  email: string | null;
  phone: string | null;
  institution: string | null;
  campus: string | null;
  class_name: string | null;
  job_title: string | null;
  category_code: string;
  category_label: string;
  pass_name: string;
  booking_status: string;
  payment_status: string;
  room_id: string | null;
  room_code: string | null;
  room_name: string | null;
  table_label: string | null;
  seat_code: string | null;
  seat_number: number | null;
  assignment_status: string | null;
  locked: boolean | null;
  ticket_status: string | null;
  checked_in_at: string | null;
}

export interface TicketRow {
  id: string;
  reference: string;
  status: string;
  version: number;
  used: boolean;
  email: string | null;
  issued_at: string;
  revoked_at: string | null;
  revoke_reason: string | null;
  booking_id: string;
  booking_reference: string;
  participant_id: string;
  participant_name: string;
  snapshot: Record<string, unknown>;
}

export interface RoomStats {
  free: number;
  seats: number;
  staff: number;
  usable: number;
  blocked: number;
  present: number;
  disabled: number;
  confirmed: number;
  temporary: number;
  admin_zone: number;
  reserved_zone: number;
}

export interface RoomSummary {
  id: string;
  code: string;
  name: string;
  notes: string | null;
  capacity: number;
  is_active: boolean;
  fill_order: number;
  plan_width: number;
  plan_height: number;
  layout_validated: boolean;
  adjacency_distance: number;
  admin_priority_seats: number;
  stats: RoomStats;
}

export interface SeatOccupant {
  name: string;
  locked: boolean;
  method: string;
  present: boolean;
  position: number;
  pass_code: string;
  pass_name: string;
  reference: string;
  booking_id: string;
  assignment_id: string;
  category_code: string;
  category_label: string;
  ticket_status: string | null;
  booking_status: string;
  payment_status: string;
  participant_id: string;
  partner_seat_id: string | null;
  assignment_status: string;
}

export interface PlanSeat {
  id: string;
  code: string;
  x: number;
  y: number;
  zone: string;
  state: string;
  table_id: string;
  seat_number: number;
  block_reason: string | null;
  is_accessible: boolean;
  front_distance: number | null;
  occupant: SeatOccupant | null;
}

export interface PlanTable {
  id: string;
  label: string;
  kind: 'round' | 'rect' | 'row' | 'chair';
  x: number;
  y: number;
  width: number;
  height: number;
  rotation: number;
  zone: string;
  is_blocked: boolean;
  seat_count: number;
  sort_order: number;
}

export interface PlanElement {
  id: string;
  type: string;
  label?: string;
  x: number;
  y: number;
  width: number;
  height: number;
  rotation: number;
}

export interface RoomPlan {
  room: RoomSummary & { front_x: number; front_y: number; event_id: string };
  seats: PlanSeat[];
  tables: PlanTable[];
  layout: { version: number; comment: string | null; elements: PlanElement[]; created_at: string } | null;
  versions: Array<{ version: number; comment: string | null; created_at: string; is_current: boolean }>;
  adjacencies: Array<[string, string]>;
}

export interface EmailTemplateRow {
  id: string;
  code: string;
  name: string;
  description: string | null;
  subject: string;
  body_html: string;
  is_active: boolean;
  attach_tickets: boolean;
  updated_at: string;
}

export interface EmailJobRow {
  id: string;
  status: string;
  template_code: string;
  subject: string | null;
  to_email: string;
  to_name: string | null;
  reference: string | null;
  booking_id: string | null;
  attempts: number;
  max_attempts: number;
  last_error: string | null;
  created_at: string;
  sent_at: string | null;
  next_attempt_at: string | null;
}

export interface ReportResult {
  kind: string;
  title: string;
  columns: Array<{ key: string; label: string }>;
  rows: Array<Record<string, string | number | null>>;
  generated_at: string;
}

export interface AdminUser {
  id: string;
  email: string;
  full_name: string | null;
  is_active: boolean;
  created_at: string;
  last_seen_at: string | null;
  roles: string[];
}

export interface RoleInfo {
  code: string;
  name: string;
  description: string | null;
  is_system: boolean;
  permissions: string[];
}

export interface UsersPayload {
  users: AdminUser[];
  roles: RoleInfo[];
  permissions: Array<{ code: string; category: string; description: string }>;
}

export interface AuditRow {
  id: number;
  action: string;
  actor_label: string | null;
  entity_type: string | null;
  entity_id: string | null;
  booking_reference: string | null;
  details: Record<string, unknown> | null;
  created_at: string;
}

export interface CheckinPerson {
  participant_id: string;
  first_name: string;
  last_name: string;
  category_code: string;
  category_label: string;
  booking_reference: string;
  pass_name: string | null;
  room_id: string | null;
  room_name: string | null;
  room_code: string | null;
  table_label: string | null;
  table_kind: string | null;
  seat_number: number | null;
  seat_code: string | null;
}

export interface CheckinResult {
  result: 'valid' | 'already_used' | 'revoked' | 'cancelled' | 'not_confirmed' | 'unknown';
  message: string;
  participant?: CheckinPerson;
  ticket_reference?: string;
  checkin_id?: string;
  checked_in_at?: string;
  first_checkin_at?: string;
  first_checkin_by?: string | null;
}

export interface CheckinSearchRow extends CheckinPerson {
  ticket_status: string | null;
  booking_status: string;
  checkin: { id: string; checked_in_at: string; method: string } | null;
}

export interface CheckinStats {
  expected: number;
  present: number;
  by_room: Array<{ room_id: string; code: string; name: string; expected: number; present: number }>;
  recent: Array<{ id: string; name: string; checked_in_at: string; method: string; status: string; room_code: string | null; agent: string | null }>;
}

export interface DashboardData {
  kpi: Record<string, number> & { bookings_by_status: Record<string, number> };
  room_fill: Array<{ code: string; name: string; capacity: number; confirmed: number; temporary: number; present: number }>;
  pass_split: Array<{ code: string; name: string; bookings: number }>;
  method_split: Array<{ method: string; label: string; bookings: number }>;
  category_split: Array<{ code: string; label: string; participants: number }>;
  bookings_per_day: Array<{ day: string; bookings: number; participants: number }>;
  payments_per_day: Array<{ day: string; amount_cents: number }>;
  checkins_timeline: Array<{ t: string; count: number }>;
  financial_visible: boolean;
}

export interface EventSettings {
  event: Record<string, unknown> & { id: string; name: string; status: string; timezone: string; is_demo: boolean };
  settings: {
    faq?: Array<{ question: string; answer: string }>;
    legal?: Record<string, string>;
    'payment.methods'?: Record<string, Record<string, string | boolean>>;
  };
  categories: Array<{ id: string; code: string; label: string; description: string | null; is_active: boolean; requires_verification: boolean; sort_order: number }>;
  ticket_types: Array<{ id: string; code: string; name: string; description: string | null; price_cents: number; seats_count: number; is_active: boolean; sort_order: number; category_code: string; category_label: string }>;
}
