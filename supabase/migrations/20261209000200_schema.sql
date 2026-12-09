-- =============================================================================
-- MBN Event Manager — Migration 002 : modèle de données
-- Toutes les tables sont rattachées à un événement (event_id) afin que la
-- plateforme soit réutilisable pour de futurs événements MBN.
-- Montants : centimes entiers. Identifiants : UUID.
-- =============================================================================

-- ------------------------------------------------------------ Événements ----
create table public.events (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique check (slug ~ '^[a-z0-9-]{3,60}$'),
  name text not null check (length(name) between 2 and 160),
  organization_name text not null default 'MBN Global Education',
  description text,
  status text not null default 'draft' check (status in ('draft', 'published', 'closed', 'archived')),
  timezone text not null default 'Europe/Paris',
  currency char(3) not null default 'EUR',
  starts_at timestamptz,
  ends_at timestamptz,
  doors_open_at timestamptz,
  venue_name text,
  address text,
  dress_code text,
  access_conditions text,
  participation_terms text,
  contact_email text,
  contact_phone text,
  logo_url text,
  poster_url text,
  booking_opens_at timestamptz,
  booking_closes_at timestamptz,
  -- Durée de blocage temporaire des places pour une réservation non payée
  hold_duration_hours int not null default 72 check (hold_duration_hours between 1 and 720),
  payment_reminder_hours_before_expiry int not null default 24 check (payment_reminder_hours_before_expiry between 0 and 720),
  event_reminder_hours_before int not null default 48 check (event_reminder_hours_before between 0 and 720),
  thank_you_delay_hours int not null default 24 check (thank_you_delay_hours between 0 and 720),
  max_active_bookings_per_email int not null default 2 check (max_active_bookings_per_email between 1 and 20),
  -- Placement : stratégie de répartition de l'administration entre les salles
  placement_strategy text not null default 'balanced' check (placement_strategy in ('balanced', 'fill_order')),
  admin_share_percent int not null default 20 check (admin_share_percent between 0 and 100),
  -- Date à partir de laquelle les places prioritaires inutilisées sont ouvertes aux étudiants
  admin_priority_release_at timestamptz,
  -- Proposer automatiquement les places libérées à la liste d'attente (ordre d'arrivée)
  waitlist_auto_offer boolean not null default true,
  data_retention_days int not null default 365 check (data_retention_days between 30 and 3650),
  terms_version text not null default '1',
  is_demo boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (ends_at is null or starts_at is null or ends_at > starts_at),
  check (booking_closes_at is null or booking_opens_at is null or booking_closes_at > booking_opens_at)
);
create trigger trg_events_touch before update on public.events for each row execute function public.touch_updated_at();

-- Paramètres clé/valeur (coordonnées de paiement, sécurité, etc.)
create table public.settings (
  id uuid primary key default gen_random_uuid(),
  event_id uuid references public.events(id) on delete cascade,
  key text not null check (key ~ '^[a-z0-9_.]{2,80}$'),
  value jsonb not null default '{}'::jsonb,
  is_public boolean not null default false,
  updated_at timestamptz not null default now(),
  updated_by uuid
);
create unique index settings_event_key_uidx on public.settings (coalesce(event_id, '00000000-0000-0000-0000-000000000000'::uuid), key);
create trigger trg_settings_touch before update on public.settings for each row execute function public.touch_updated_at();

-- -------------------------------------------------- Catégories et tarifs ----
create table public.participant_categories (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  -- 'guest' : invité(e) extérieur(e), uniquement pour le second participant d'un pass couple
  code text not null check (code in ('student', 'staff', 'guest')),
  label text not null,
  description text,
  requires_verification boolean not null default false,
  sort_order int not null default 0,
  is_active boolean not null default true,
  unique (event_id, code)
);

create table public.ticket_types (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  category_id uuid not null references public.participant_categories(id) on delete restrict,
  code text not null check (code in ('solo', 'couple')),
  name text not null,
  description text,
  price_cents int not null check (price_cents between 0 and 1000000),
  seats_count int not null check (seats_count in (1, 2)),
  is_active boolean not null default true,
  sort_order int not null default 0,
  updated_at timestamptz not null default now(),
  unique (event_id, category_id, code),
  check ((code = 'solo' and seats_count = 1) or (code = 'couple' and seats_count = 2))
);
create trigger trg_ticket_types_touch before update on public.ticket_types for each row execute function public.touch_updated_at();

-- ----------------------------------------------------------------- Salles ---
create table public.rooms (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  code text not null check (code ~ '^[A-Z0-9]{1,10}$'),
  name text not null,
  capacity int not null check (capacity between 1 and 2000),
  fill_order int not null default 1 check (fill_order between 1 and 100),
  is_active boolean not null default true,
  -- Nombre cible de places prioritaires « Administration » dans la salle
  admin_priority_seats int not null default 0 check (admin_priority_seats >= 0),
  -- Distance maximale (unités du plan) entre deux sièges considérés comme adjacents
  adjacency_distance numeric not null default 70 check (adjacency_distance between 10 and 500),
  plan_width int not null default 1200 check (plan_width between 200 and 10000),
  plan_height int not null default 800 check (plan_height between 200 and 10000),
  -- Point de référence « avant de la salle » (scène) pour le calcul de proximité
  front_x numeric,
  front_y numeric,
  layout_validated boolean not null default false,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (event_id, code),
  check (admin_priority_seats <= capacity)
);
create trigger trg_rooms_touch before update on public.rooms for each row execute function public.touch_updated_at();

-- Versions des plans (éléments graphiques + instantané complet)
create table public.room_layouts (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  version int not null,
  elements jsonb not null default '[]'::jsonb,
  snapshot jsonb not null default '{}'::jsonb,
  comment text,
  is_current boolean not null default false,
  created_by uuid,
  created_at timestamptz not null default now(),
  unique (room_id, version)
);
create unique index room_layouts_current_uidx on public.room_layouts (room_id) where is_current;

-- Tables physiques, rangées ou chaises isolées
create table public.room_tables (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.rooms(id) on delete cascade,
  label text not null check (label ~ '^[A-Z0-9]{1,6}$'),
  kind text not null check (kind in ('round', 'rect', 'row', 'chair')),
  x numeric not null default 0,
  y numeric not null default 0,
  width numeric not null default 120 check (width > 0),
  height numeric not null default 120 check (height > 0),
  rotation numeric not null default 0,
  seat_count int not null check (seat_count between 1 and 40),
  zone public.seat_zone not null default 'general',
  is_blocked boolean not null default false,
  sort_order int not null default 0,
  unique (room_id, label)
);

create table public.seats (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  room_id uuid not null references public.rooms(id) on delete cascade,
  table_id uuid not null references public.room_tables(id) on delete cascade,
  seat_number int not null check (seat_number between 1 and 99),
  code text not null check (code ~ '^[A-Z0-9]{1,10}-[A-Z0-9]{1,6}-P[0-9]{2}$'),
  x numeric not null default 0,
  y numeric not null default 0,
  zone public.seat_zone not null default 'general',
  state public.seat_state not null default 'active',
  is_accessible boolean not null default false,
  block_reason text,
  -- Distance à l'avant de la salle (calculée), utilisée par le moteur de placement
  front_distance numeric not null default 0,
  unique (event_id, code),
  unique (table_id, seat_number)
);
create index seats_room_idx on public.seats (room_id);

-- Proximité réelle entre sièges (paire non orientée, seat_a < seat_b)
create table public.seat_adjacencies (
  seat_a uuid not null references public.seats(id) on delete cascade,
  seat_b uuid not null references public.seats(id) on delete cascade,
  room_id uuid not null references public.rooms(id) on delete cascade,
  primary key (seat_a, seat_b),
  check (seat_a < seat_b)
);
create index seat_adjacencies_b_idx on public.seat_adjacencies (seat_b);

-- ----------------------------------------------------------- Réservations ---
create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete restrict,
  reference text not null unique check (reference ~ '^[A-Z0-9-]{6,24}$'),
  ticket_type_id uuid not null references public.ticket_types(id) on delete restrict,
  category_id uuid not null references public.participant_categories(id) on delete restrict,
  -- Instantané du pass au moment de la réservation (tarif figé)
  ticket_type_snapshot jsonb not null,
  seats_count int not null check (seats_count in (1, 2)),
  total_cents int not null check (total_cents >= 0),
  currency char(3) not null default 'EUR',
  payment_method public.payment_method not null,
  status public.booking_status not null default 'pending',
  payment_status public.payment_status not null default 'unpaid',
  category_verification public.category_verification not null default 'not_required',
  amount_paid_cents int not null default 0 check (amount_paid_cents >= 0),
  amount_refunded_cents int not null default 0 check (amount_refunded_cents >= 0),
  expires_at timestamptz,
  -- Jeton du lien de suivi (colonne non lisible via l'API, cf. migration sécurité)
  tracking_token text not null unique default public.gen_token(24),
  source text not null default 'public' check (source in ('public', 'admin')),
  created_by uuid,
  consent_accepted_at timestamptz,
  consent_version text,
  user_comment text,
  needs_attention boolean not null default false,
  attention_reason text,
  ip_hash text,
  confirmed_at timestamptz,
  cancelled_at timestamptz,
  cancel_reason text,
  expired_at timestamptz,
  anonymized_at timestamptz,
  is_demo boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index bookings_event_status_idx on public.bookings (event_id, status);
create index bookings_event_payment_idx on public.bookings (event_id, payment_status);
create index bookings_expiry_idx on public.bookings (expires_at) where status = 'pending';
create trigger trg_bookings_touch before update on public.bookings for each row execute function public.touch_updated_at();

create table public.participants (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete restrict,
  booking_id uuid not null references public.bookings(id) on delete cascade,
  position smallint not null check (position in (1, 2)),
  category_id uuid not null references public.participant_categories(id) on delete restrict,
  first_name text not null,
  last_name text not null,
  email text,
  phone text,
  institution text,
  campus text,
  class_name text,
  job_title text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (booking_id, position)
);
create index participants_event_idx on public.participants (event_id);
create index participants_email_idx on public.participants (lower(email));
create index participants_name_idx on public.participants (lower(last_name), lower(first_name));
create trigger trg_participants_touch before update on public.participants for each row execute function public.touch_updated_at();

-- Notes internes (jamais visibles par le participant)
create table public.booking_notes (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.bookings(id) on delete cascade,
  author_id uuid,
  author_name text,
  body text not null check (length(body) between 1 and 4000),
  created_at timestamptz not null default now()
);
create index booking_notes_booking_idx on public.booking_notes (booking_id);

create table public.waitlist (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  booking_id uuid not null unique references public.bookings(id) on delete cascade,
  status text not null default 'waiting' check (status in ('waiting', 'offered', 'converted', 'cancelled')),
  created_at timestamptz not null default now(),
  offered_at timestamptz,
  converted_at timestamptz
);
create index waitlist_event_idx on public.waitlist (event_id, status, created_at);

-- ------------------------------------------------------------- Placement ----
create table public.seat_assignments (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete restrict,
  -- seat_id devient NULL si le siège est supprimé du plan (historique conservé via seat_code)
  seat_id uuid references public.seats(id) on delete set null,
  seat_code text,
  participant_id uuid not null references public.participants(id) on delete cascade,
  booking_id uuid not null references public.bookings(id) on delete cascade,
  status public.assignment_status not null default 'temporary',
  locked boolean not null default false,
  method text not null default 'auto' check (method in ('auto', 'manual', 'reorg')),
  assigned_by uuid,
  created_at timestamptz not null default now(),
  confirmed_at timestamptz,
  released_at timestamptz,
  release_reason text,
  check ((status = 'released') = (released_at is not null)),
  check (status = 'released' or seat_id is not null)
);
-- Contraintes impératives : un siège = une attribution active ; un participant = un siège actif
create unique index seat_assignments_active_seat_uidx on public.seat_assignments (seat_id) where status <> 'released';
create unique index seat_assignments_active_participant_uidx on public.seat_assignments (participant_id) where status <> 'released';
create index seat_assignments_booking_idx on public.seat_assignments (booking_id);

-- ------------------------------------------------------------- Paiements ----
create table public.payments (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete restrict,
  booking_id uuid not null references public.bookings(id) on delete cascade,
  kind public.payment_kind not null default 'payment',
  status public.payment_record_status not null default 'declared',
  method public.payment_method not null,
  amount_cents int not null check (amount_cents > 0),
  transaction_reference text,
  payer_comment text,
  internal_note text,
  declared_at timestamptz not null default now(),
  recorded_by uuid,
  validated_by uuid,
  validated_at timestamptz,
  rejected_by uuid,
  rejected_at timestamptz,
  rejection_reason text,
  created_at timestamptz not null default now(),
  check (status <> 'validated' or (validated_by is not null or recorded_by is not null) and validated_at is not null)
);
create index payments_booking_idx on public.payments (booking_id);
create index payments_event_status_idx on public.payments (event_id, status);

create table public.payment_proofs (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.bookings(id) on delete cascade,
  payment_id uuid references public.payments(id) on delete set null,
  storage_path text not null unique,
  mime_type text not null check (mime_type in ('application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'image/heic')),
  size_bytes int not null check (size_bytes between 1 and 10485760),
  original_name text,
  status public.proof_status not null default 'pending',
  reviewed_by uuid,
  reviewed_at timestamptz,
  review_note text,
  uploaded_at timestamptz not null default now()
);
create index payment_proofs_booking_idx on public.payment_proofs (booking_id);

-- --------------------------------------------------------------- Billets ----
create table public.tickets (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete restrict,
  booking_id uuid not null references public.bookings(id) on delete cascade,
  participant_id uuid not null references public.participants(id) on delete cascade,
  seat_assignment_id uuid references public.seat_assignments(id) on delete set null,
  reference text not null unique,
  version int not null default 1 check (version >= 1),
  status public.ticket_status not null default 'active',
  -- Jeton opaque encodé dans le QR code (aucune donnée personnelle)
  qr_token text not null unique default public.gen_token(24),
  snapshot jsonb not null default '{}'::jsonb,
  supersedes_ticket_id uuid references public.tickets(id),
  issued_at timestamptz not null default now(),
  issued_by uuid,
  revoked_at timestamptz,
  revoked_by uuid,
  revoke_reason text,
  unique (participant_id, version)
);
create unique index tickets_active_participant_uidx on public.tickets (participant_id) where status = 'active';
create index tickets_booking_idx on public.tickets (booking_id);

-- ------------------------------------------------------- Contrôle d'accès ---
create table public.checkins (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete restrict,
  ticket_id uuid not null references public.tickets(id) on delete restrict,
  participant_id uuid not null references public.participants(id) on delete cascade,
  room_id uuid references public.rooms(id) on delete set null,
  method text not null default 'scan' check (method in ('scan', 'manual')),
  status public.checkin_status not null default 'active',
  checked_in_at timestamptz not null default now(),
  checked_in_by uuid,
  device_label text,
  cancelled_at timestamptz,
  cancelled_by uuid,
  cancel_reason text
);
create unique index checkins_active_ticket_uidx on public.checkins (ticket_id) where status = 'active';
create unique index checkins_active_participant_uidx on public.checkins (participant_id) where status = 'active';
create index checkins_event_time_idx on public.checkins (event_id, checked_in_at);

-- ------------------------------------------------------- Communications -----
create table public.email_templates (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  code text not null check (code ~ '^[a-z_]{3,40}$'),
  name text not null,
  description text,
  subject text not null check (length(subject) between 1 and 200),
  body_html text not null,
  attach_tickets boolean not null default false,
  is_active boolean not null default true,
  updated_at timestamptz not null default now(),
  updated_by uuid,
  unique (event_id, code)
);
create trigger trg_email_templates_touch before update on public.email_templates for each row execute function public.touch_updated_at();

create table public.email_jobs (
  id uuid primary key default gen_random_uuid(),
  event_id uuid not null references public.events(id) on delete cascade,
  template_code text not null,
  to_email text not null,
  to_name text,
  booking_id uuid references public.bookings(id) on delete set null,
  participant_id uuid references public.participants(id) on delete set null,
  payload jsonb not null default '{}'::jsonb,
  -- Clé d'idempotence : empêche tout doublon lors des relances
  idempotency_key text not null unique,
  status public.email_job_status not null default 'pending',
  attempts int not null default 0,
  max_attempts int not null default 5,
  next_attempt_at timestamptz not null default now(),
  locked_at timestamptz,
  last_error text,
  subject text,
  provider_message_id text,
  sent_at timestamptz,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index email_jobs_queue_idx on public.email_jobs (status, next_attempt_at);
create index email_jobs_booking_idx on public.email_jobs (booking_id);
create trigger trg_email_jobs_touch before update on public.email_jobs for each row execute function public.touch_updated_at();

create table public.email_logs (
  id uuid primary key default gen_random_uuid(),
  job_id uuid references public.email_jobs(id) on delete set null,
  event_id uuid references public.events(id) on delete cascade,
  template_code text,
  to_email text,
  subject text,
  status text not null check (status in ('sent', 'failed', 'skipped')),
  provider_message_id text,
  error text,
  created_at timestamptz not null default now()
);
create index email_logs_job_idx on public.email_logs (job_id);

-- ------------------------------------------------------------- Sécurité -----
create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text,
  full_name text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  last_seen_at timestamptz
);

create table public.roles (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[a-z_]{3,40}$'),
  name text not null,
  description text,
  is_system boolean not null default true,
  sort_order int not null default 0
);

create table public.permissions (
  code text primary key check (code ~ '^[a-z_]+\.[a-z_]+$'),
  description text not null,
  category text not null
);

create table public.role_permissions (
  role_id uuid not null references public.roles(id) on delete cascade,
  permission_code text not null references public.permissions(code) on delete cascade,
  primary key (role_id, permission_code)
);

create table public.user_roles (
  user_id uuid not null references public.profiles(id) on delete cascade,
  role_id uuid not null references public.roles(id) on delete cascade,
  granted_by uuid,
  granted_at timestamptz not null default now(),
  primary key (user_id, role_id)
);

create table public.audit_logs (
  id bigint generated always as identity primary key,
  event_id uuid references public.events(id) on delete set null,
  actor_id uuid,
  actor_label text,
  action text not null,
  entity_type text,
  entity_id uuid,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index audit_logs_event_time_idx on public.audit_logs (event_id, created_at desc);
create index audit_logs_entity_idx on public.audit_logs (entity_type, entity_id);

-- Limitation de débit des API publiques (clé pseudonymisée)
create table public.rate_limits (
  key text not null,
  window_start timestamptz not null,
  hits int not null default 0,
  primary key (key, window_start)
);
