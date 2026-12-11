-- MBN Event Manager — installation complète de la base (production)
-- À coller dans Supabase › SQL Editor › New query, puis Run. Une seule fois, sur un projet vide.
-- Contient uniquement le schéma et les données de référence : aucune donnée de démonstration, aucun compte, aucun mot de passe.
-- Fichier généré à partir de supabase/migrations/ (ne pas modifier à la main).

-- ==================================================================
-- 20261209000100_foundation.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 001 : fondations
-- Extensions, types énumérés et fonctions utilitaires génériques.
-- =============================================================================

create extension if not exists pgcrypto with schema extensions;

-- ----------------------------------------------------------------- Types -----
-- Cycle de vie d'une réservation (§17)
create type public.booking_status as enum ('pending', 'confirmed', 'expired', 'cancelled', 'waitlisted');
-- Statut financier, dérivé du registre des paiements (§17)
create type public.payment_status as enum ('unpaid', 'verifying', 'partially_paid', 'paid', 'refused', 'refunded');
-- Statut d'une attribution de siège (le verrouillage est porté par un booléen séparé)
create type public.assignment_status as enum ('temporary', 'confirmed', 'released');
-- Statut d'un billet (« non généré » = absence de billet)
create type public.ticket_status as enum ('active', 'revoked', 'cancelled');
create type public.payment_method as enum ('wero', 'paypal', 'bank_transfer', 'cash');
-- Statut d'une ligne du registre des paiements
create type public.payment_record_status as enum ('declared', 'validated', 'rejected', 'correction_requested');
create type public.payment_kind as enum ('payment', 'refund');
create type public.category_verification as enum ('not_required', 'pending', 'verified', 'rejected');
create type public.seat_state as enum ('active', 'blocked', 'disabled');
create type public.seat_zone as enum ('general', 'admin', 'student', 'reserved');
create type public.email_job_status as enum ('pending', 'processing', 'sent', 'failed', 'cancelled');
create type public.checkin_status as enum ('active', 'cancelled');
create type public.proof_status as enum ('pending', 'accepted', 'rejected');

-- ------------------------------------------------------------ Utilitaires ---

-- Jeton aléatoire URL-safe (192 bits par défaut) : QR codes, liens de suivi.
create or replace function public.gen_token(p_bytes int default 24)
returns text
language sql
volatile
set search_path = public, extensions
as $$
  select translate(rtrim(encode(extensions.gen_random_bytes(p_bytes), 'base64'), '='), '+/', '-_')
$$;

-- Code lisible sans caractères ambigus (pas de 0/O/1/I/L) pour les références.
create or replace function public.gen_code(p_length int default 6)
returns text
language plpgsql
volatile
set search_path = public, extensions
as $$
declare
  v_alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_bytes bytea := extensions.gen_random_bytes(p_length);
  v_out text := '';
begin
  for i in 0 .. p_length - 1 loop
    v_out := v_out || substr(v_alphabet, (get_byte(v_bytes, i) % length(v_alphabet)) + 1, 1);
  end loop;
  return v_out;
end;
$$;

-- Revendications JWT de la requête courante (PostgREST / Supabase)
create or replace function public.jwt_claims()
returns jsonb
language sql
stable
as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb
$$;

create or replace function public.request_role()
returns text
language sql
stable
as $$
  select coalesce(public.jwt_claims() ->> 'role', '')
$$;

-- Normalisation d'un e-mail
create or replace function public.normalize_email(p_email text)
returns text
language sql
immutable
as $$
  select nullif(lower(btrim(p_email)), '')
$$;

create or replace function public.is_valid_email(p_email text)
returns boolean
language sql
immutable
as $$
  select p_email is not null
     and length(p_email) <= 254
     and p_email ~* '^[A-Z0-9._%+''-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'
$$;

create or replace function public.is_valid_phone(p_phone text)
returns boolean
language sql
immutable
as $$
  select p_phone is not null and p_phone ~ '^\+?[0-9 ().-]{6,24}$'
     and length(regexp_replace(p_phone, '[^0-9]', '', 'g')) between 6 and 15
$$;

-- Nettoyage d'un texte libre : trim, longueur max, caractères de contrôle supprimés
create or replace function public.clean_text(p_value text, p_max int default 200)
returns text
language sql
immutable
as $$
  select nullif(left(btrim(regexp_replace(coalesce(p_value, ''), '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]', '', 'g')), p_max), '')
$$;

-- Lève une erreur métier normalisée : le message est un code stable exploité
-- par l'interface, le détail est un texte lisible en français.
create or replace function public.raise_app_error(p_code text, p_detail text default null, p_errcode text default 'P0001')
returns void
language plpgsql
as $$
begin
  raise exception using errcode = p_errcode, message = p_code, detail = coalesce(p_detail, p_code);
end;
$$;

-- Mise à jour automatique de updated_at
create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Montant en centimes -> texte « 8,00 € »
create or replace function public.format_cents(p_cents bigint, p_currency text default 'EUR')
returns text
language sql
immutable
as $$
  select replace(to_char(coalesce(p_cents, 0) / 100.0, 'FM999999990.00'), '.', ',') ||
         case upper(coalesce(p_currency, 'EUR')) when 'EUR' then ' €' else ' ' || upper(p_currency) end
$$;


-- ==================================================================
-- 20261209000200_schema.sql
-- ==================================================================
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


-- ==================================================================
-- 20261209000300_rbac_security.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 003 : RBAC, audit, limitation de débit, RLS
-- Les permissions sont vérifiées dans la base (fonctions SECURITY DEFINER)
-- et non uniquement dans l'interface.
-- =============================================================================

-- --------------------------------------------------------- Permissions ------
create or replace function public.current_user_permissions()
returns text[]
language sql
stable
security definer
set search_path = public, extensions
as $$
  select case
    when public.request_role() = 'service_role' then (select coalesce(array_agg(code order by code), '{}') from public.permissions)
    else coalesce((
      select array_agg(distinct rp.permission_code order by rp.permission_code)
      from public.user_roles ur
      join public.role_permissions rp on rp.role_id = ur.role_id
      join public.profiles pr on pr.id = ur.user_id
      where ur.user_id = auth.uid() and pr.is_active
    ), '{}')
  end
$$;

create or replace function public.has_permission(p_code text)
returns boolean
language sql
stable
security definer
set search_path = public, extensions
as $$
  select case
    when public.request_role() = 'service_role' then true
    when auth.uid() is null then false
    else exists (
      select 1
      from public.user_roles ur
      join public.role_permissions rp on rp.role_id = ur.role_id
      join public.profiles pr on pr.id = ur.user_id
      where ur.user_id = auth.uid() and pr.is_active and rp.permission_code = p_code
    )
  end
$$;

create or replace function public.has_any_permission(p_codes text[])
returns boolean
language sql
stable
security definer
set search_path = public, extensions
as $$
  select exists (select 1 from unnest(p_codes) c where public.has_permission(c))
$$;

-- Membre actif de l'équipe (au moins un rôle)
create or replace function public.is_staff()
returns boolean
language sql
stable
security definer
set search_path = public, extensions
as $$
  select public.request_role() = 'service_role' or exists (
    select 1 from public.user_roles ur join public.profiles pr on pr.id = ur.user_id
    where ur.user_id = auth.uid() and pr.is_active
  )
$$;

create or replace function public.require_permission(p_code text)
returns void
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  if not public.has_permission(p_code) then
    perform public.raise_app_error('PERMISSION_DENIED',
      format('Action non autorisée : la permission « %s » est requise.', p_code), '42501');
  end if;
end;
$$;

create or replace function public.require_any_permission(p_codes text[])
returns void
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  if not public.has_any_permission(p_codes) then
    perform public.raise_app_error('PERMISSION_DENIED',
      format('Action non autorisée : l''une des permissions %s est requise.', array_to_string(p_codes, ', ')), '42501');
  end if;
end;
$$;

-- Libellé lisible de l'acteur courant (pour l'audit et l'historique)
create or replace function public.actor_label()
returns text
language sql
stable
security definer
set search_path = public, extensions
as $$
  select case
    when public.request_role() = 'service_role' then 'Système'
    when auth.uid() is null then 'Public'
    else coalesce((select coalesce(full_name, email) from public.profiles where id = auth.uid()), 'Utilisateur')
  end
$$;

-- --------------------------------------------------------------- Audit ------
create or replace function public.log_audit(
  p_event_id uuid,
  p_action text,
  p_entity_type text,
  p_entity_id uuid,
  p_details jsonb default '{}'::jsonb
)
returns void
language sql
security definer
set search_path = public, extensions
as $$
  insert into public.audit_logs (event_id, actor_id, actor_label, action, entity_type, entity_id, details)
  values (p_event_id, auth.uid(), public.actor_label(), p_action, p_entity_type, p_entity_id, coalesce(p_details, '{}'::jsonb));
$$;

-- --------------------------------------------- Limitation de débit / IP -----
-- Empreinte pseudonymisée de l'adresse IP de la requête (jamais l'IP en clair)
create or replace function public.request_ip_hash()
returns text
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_headers jsonb := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  v_ip text;
  v_salt text;
begin
  v_ip := btrim(split_part(coalesce(v_headers ->> 'cf-connecting-ip', v_headers ->> 'x-real-ip', v_headers ->> 'x-forwarded-for', ''), ',', 1));
  if v_ip = '' then
    return null;
  end if;
  select value ->> 'salt' into v_salt from public.settings where event_id is null and key = 'security.ip_salt';
  return encode(extensions.digest(coalesce(v_salt, '') || v_ip, 'sha256'), 'hex');
end;
$$;

-- Incrémente un compteur par fenêtre glissante ; lève RATE_LIMITED si dépassé.
create or replace function public.check_rate_limit(p_key text, p_limit int, p_window_seconds int)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_window timestamptz := to_timestamp(floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds);
  v_hits int;
begin
  if p_key is null then
    return;
  end if;
  insert into public.rate_limits (key, window_start, hits)
  values (p_key, v_window, 1)
  on conflict (key, window_start) do update set hits = public.rate_limits.hits + 1
  returning hits into v_hits;
  if v_hits > p_limit then
    perform public.raise_app_error('RATE_LIMITED', 'Trop de tentatives. Merci de patienter quelques minutes avant de réessayer.');
  end if;
end;
$$;

-- -------------------------------------------- Profils administratifs --------
-- Chaque compte Auth reçoit un profil SANS rôle : aucun accès tant qu'un
-- super administrateur ne lui a pas attribué de rôle.
create or replace function public.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  insert into public.profiles (id, email, full_name)
  values (new.id, new.email, nullif(new.raw_user_meta_data ->> 'full_name', ''))
  on conflict (id) do update set email = excluded.email;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_auth_user();

-- Initialisation du tout premier super administrateur.
-- Exécutable uniquement depuis l'éditeur SQL Supabase (rôle postgres) et
-- seulement tant qu'aucun super administrateur n'existe.
create or replace function public.bootstrap_super_admin(p_email text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_user uuid;
  v_role uuid;
begin
  if exists (
    select 1 from public.user_roles ur join public.roles r on r.id = ur.role_id where r.code = 'super_admin'
  ) then
    perform public.raise_app_error('ALREADY_BOOTSTRAPPED', 'Un super administrateur existe déjà. Utilisez l''espace « Utilisateurs ».');
  end if;
  select id into v_user from auth.users where lower(email) = public.normalize_email(p_email);
  if v_user is null then
    perform public.raise_app_error('USER_NOT_FOUND', 'Aucun compte Auth avec cet e-mail. Invitez d''abord l''utilisateur depuis Supabase Auth.');
  end if;
  insert into public.profiles (id, email) select id, email from auth.users where id = v_user on conflict (id) do nothing;
  select id into v_role from public.roles where code = 'super_admin';
  insert into public.user_roles (user_id, role_id) values (v_user, v_role) on conflict do nothing;
  insert into public.audit_logs (action, entity_type, entity_id, actor_label, details)
  values ('users.bootstrap_super_admin', 'profile', v_user, 'Installation', '{}'::jsonb);
  return 'Super administrateur initialisé.';
end;
$$;

-- ------------------------------------------------- Row Level Security -------
-- Principe : aucune écriture directe via l'API. Toutes les modifications
-- passent par des fonctions RPC contrôlant les permissions. Les politiques
-- ci-dessous n'autorisent que la LECTURE par le personnel habilité
-- (nécessaire au temps réel Supabase Realtime).
alter table public.events enable row level security;
alter table public.settings enable row level security;
alter table public.participant_categories enable row level security;
alter table public.ticket_types enable row level security;
alter table public.rooms enable row level security;
alter table public.room_layouts enable row level security;
alter table public.room_tables enable row level security;
alter table public.seats enable row level security;
alter table public.seat_adjacencies enable row level security;
alter table public.bookings enable row level security;
alter table public.participants enable row level security;
alter table public.booking_notes enable row level security;
alter table public.waitlist enable row level security;
alter table public.seat_assignments enable row level security;
alter table public.payments enable row level security;
alter table public.payment_proofs enable row level security;
alter table public.tickets enable row level security;
alter table public.checkins enable row level security;
alter table public.email_templates enable row level security;
alter table public.email_jobs enable row level security;
alter table public.email_logs enable row level security;
alter table public.profiles enable row level security;
alter table public.roles enable row level security;
alter table public.permissions enable row level security;
alter table public.role_permissions enable row level security;
alter table public.user_roles enable row level security;
alter table public.audit_logs enable row level security;
alter table public.rate_limits enable row level security;

create policy staff_read_events on public.events for select to authenticated using (public.is_staff());
create policy manage_read_settings on public.settings for select to authenticated using (public.has_permission('event.manage'));
create policy staff_read_categories on public.participant_categories for select to authenticated using (public.is_staff());
create policy staff_read_ticket_types on public.ticket_types for select to authenticated using (public.is_staff());
create policy staff_read_rooms on public.rooms for select to authenticated using (public.is_staff());
create policy placement_read_layouts on public.room_layouts for select to authenticated using (public.has_permission('placement.read'));
create policy placement_read_tables on public.room_tables for select to authenticated using (public.has_permission('placement.read'));
create policy placement_read_seats on public.seats for select to authenticated using (public.has_permission('placement.read'));
create policy placement_read_adjacencies on public.seat_adjacencies for select to authenticated using (public.has_permission('placement.read'));
create policy bookings_read on public.bookings for select to authenticated using (public.has_permission('bookings.read'));
create policy participants_read on public.participants for select to authenticated using (public.has_any_permission(array['participants.read', 'bookings.read']));
create policy notes_read on public.booking_notes for select to authenticated using (public.has_permission('bookings.read'));
create policy waitlist_read on public.waitlist for select to authenticated using (public.has_permission('bookings.read'));
create policy assignments_read on public.seat_assignments for select to authenticated using (public.has_any_permission(array['placement.read', 'bookings.read']));
create policy payments_read on public.payments for select to authenticated using (public.has_permission('payments.read'));
create policy proofs_read on public.payment_proofs for select to authenticated using (public.has_permission('payments.read'));
create policy tickets_read on public.tickets for select to authenticated using (public.has_permission('tickets.read'));
create policy checkins_read on public.checkins for select to authenticated using (public.has_any_permission(array['checkin.scan', 'dashboard.read']));
create policy templates_read on public.email_templates for select to authenticated using (public.has_any_permission(array['communications.send', 'communications.templates']));
create policy email_jobs_read on public.email_jobs for select to authenticated using (public.has_permission('communications.send'));
create policy email_logs_read on public.email_logs for select to authenticated using (public.has_permission('communications.send'));
create policy profiles_read on public.profiles for select to authenticated using (id = auth.uid() or public.has_permission('users.manage'));
create policy roles_read on public.roles for select to authenticated using (public.is_staff());
create policy permissions_read on public.permissions for select to authenticated using (public.is_staff());
create policy role_permissions_read on public.role_permissions for select to authenticated using (public.is_staff());
create policy user_roles_read on public.user_roles for select to authenticated using (user_id = auth.uid() or public.has_permission('users.manage'));
create policy audit_read on public.audit_logs for select to authenticated using (public.has_permission('audit.read'));
-- rate_limits : aucune politique => inaccessible via l'API.


-- ==================================================================
-- 20261209000400_placement_engine.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 004 : moteur d'attribution automatique (§8)
--
-- Principes appliqués :
--  * le participant ne choisit jamais sa place ;
--  * l'administration est prioritaire sur les zones « admin » / l'avant ;
--  * l'administration est répartie entre les salles (stratégie « balanced »,
--    proportionnelle aux quotas de chaque salle) ;
--  * les étudiants suivent l'ordre de remplissage des salles ;
--  * un couple occupe deux sièges réellement adjacents (même table/rangée,
--    donc même salle) et n'est JAMAIS séparé automatiquement ;
--  * places bloquées, désactivées, zones réservées et tables bloquées exclues ;
--  * unicité garantie par index uniques partiels + verrou transactionnel.
-- =============================================================================

-- Verrou transactionnel de placement pour un événement (sérialise les attributions)
create or replace function public.lock_event_placement(p_event_id uuid)
returns void
language sql
as $$
  select pg_advisory_xact_lock(hashtextextended('mbn.placement:' || p_event_id::text, 0));
$$;

-- --------------------------------------- Capacité des salles (impérative) ---
create or replace function public.enforce_room_capacity()
returns trigger
language plpgsql
as $$
declare
  v_capacity int;
  v_count int;
begin
  select capacity into v_capacity from public.rooms where id = new.room_id;
  select count(*) into v_count from public.seats where room_id = new.room_id and state <> 'disabled';
  if v_count > v_capacity then
    perform public.raise_app_error('ROOM_CAPACITY_EXCEEDED',
      format('La salle ne peut pas contenir plus de %s places utilisables (%s demandées).', v_capacity, v_count));
  end if;
  return null;
end;
$$;

create constraint trigger trg_seats_capacity
  after insert or update of state, room_id on public.seats
  deferrable initially deferred
  for each row execute function public.enforce_room_capacity();

create or replace function public.enforce_room_capacity_on_room()
returns trigger
language plpgsql
as $$
declare
  v_count int;
begin
  select count(*) into v_count from public.seats where room_id = new.id and state <> 'disabled';
  if v_count > new.capacity then
    perform public.raise_app_error('ROOM_CAPACITY_EXCEEDED',
      format('Impossible de réduire la capacité à %s : %s places utilisables existent déjà dans la salle.', new.capacity, v_count));
  end if;
  return new;
end;
$$;

create trigger trg_rooms_capacity
  before update of capacity on public.rooms
  for each row execute function public.enforce_room_capacity_on_room();

-- Une attribution active ne peut viser qu'un siège actif ; cohérence événement.
create or replace function public.check_assignment_integrity()
returns trigger
language plpgsql
as $$
declare
  v_seat record;
  v_participant record;
begin
  if new.status = 'released' then
    return new;
  end if;
  select s.event_id, s.state, s.code into v_seat from public.seats s where s.id = new.seat_id;
  new.seat_code := v_seat.code;
  select p.event_id, p.booking_id into v_participant from public.participants p where p.id = new.participant_id;
  if v_seat.event_id <> new.event_id or v_participant.event_id <> new.event_id or v_participant.booking_id <> new.booking_id then
    perform public.raise_app_error('ASSIGNMENT_INCONSISTENT', 'Incohérence entre le siège, le participant et la réservation.');
  end if;
  if tg_op = 'INSERT' and v_seat.state <> 'active' then
    perform public.raise_app_error('SEAT_UNAVAILABLE', 'Ce siège est bloqué ou désactivé.');
  end if;
  return new;
end;
$$;

create trigger trg_assignment_integrity
  before insert or update on public.seat_assignments
  for each row execute function public.check_assignment_integrity();

-- ------------------------------------------------ Géométrie des salles ------
-- Recalcule la distance à l'avant de la salle et les adjacences réelles.
-- Deux sièges sont adjacents s'ils appartiennent à la même table/rangée et que
-- leur distance est inférieure au seuil de la salle (les sièges se faisant
-- face de part et d'autre d'une table rectangulaire ne sont donc pas adjacents).
create or replace function public.rebuild_room_geometry(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_room public.rooms%rowtype;
  v_fx numeric;
  v_fy numeric;
begin
  select * into v_room from public.rooms where id = p_room_id;
  if not found then
    return;
  end if;
  v_fx := coalesce(v_room.front_x, v_room.plan_width / 2.0);
  v_fy := coalesce(v_room.front_y, 0);

  update public.seats
     set front_distance = round(sqrt(power(x - v_fx, 2) + power(y - v_fy, 2))::numeric, 2)
   where room_id = p_room_id;

  delete from public.seat_adjacencies where room_id = p_room_id;
  insert into public.seat_adjacencies (seat_a, seat_b, room_id)
  select a.id, b.id, p_room_id
    from public.seats a
    join public.seats b on b.table_id = a.table_id and a.id < b.id
   where a.room_id = p_room_id
     and sqrt(power(a.x - b.x, 2) + power(a.y - b.y, 2)) <= v_room.adjacency_distance;
end;
$$;

-- ---------------------------------------------- Sièges libres et score ------
-- Retourne les sièges libres et éligibles pour une catégorie, avec un score
-- (plus il est bas, meilleur est le siège).
--   zone    : admin -> 0 pour l'administration ; 300 sinon (400 en zone étudiants)
--             étudiants : 0 en zone générale/étudiants ; 200 en zone admin libérée
--   salle   : administration « balanced » -> charge relative au quota ×1000
--             sinon -> ordre de remplissage ×1000
--   avant   : distance normalisée 0..100 (pondération 1 admin, 0,5 étudiants)
create or replace function public.placement_free_seats(
  p_event_id uuid,
  p_category text,
  p_room_ids uuid[] default null
)
returns table (seat_id uuid, room_id uuid, table_id uuid, seat_code text, score numeric)
language sql
stable
security definer
set search_path = public, extensions
as $$
  with ev as (
    select e.placement_strategy, e.admin_priority_release_at
    from public.events e where e.id = p_event_id
  ),
  rm as (
    select r.id, r.fill_order, r.admin_priority_seats,
      (select count(*) from public.seat_assignments sa
         join public.seats s2 on s2.id = sa.seat_id
         join public.bookings b on b.id = sa.booking_id
         join public.participant_categories pc on pc.id = b.category_id
        where s2.room_id = r.id and sa.status <> 'released' and pc.code = 'staff') as staff_count,
      greatest((select max(s3.front_distance) from public.seats s3 where s3.room_id = r.id), 1) as max_front
    from public.rooms r
    where r.event_id = p_event_id and r.is_active
      and (p_room_ids is null or r.id = any (p_room_ids))
  )
  select s.id, s.room_id, s.table_id, s.code,
    (
      case
        when p_category = 'staff' then case s.zone when 'admin' then 0 when 'student' then 400 else 300 end
        else case s.zone when 'admin' then 200 else 0 end
      end
      +
      case
        when p_category = 'staff' and ev.placement_strategy = 'balanced' then
          case when rm.admin_priority_seats > 0
               then (rm.staff_count::numeric / rm.admin_priority_seats) * 1000 + rm.fill_order * 10
               else 2000 + rm.staff_count * 10 + rm.fill_order * 10 end
        else rm.fill_order * 1000
      end
      +
      (s.front_distance / rm.max_front) * 100 * case when p_category = 'staff' then 1 else 0.5 end
    )::numeric(12, 4) as score
  from public.seats s
  join rm on rm.id = s.room_id
  join public.room_tables t on t.id = s.table_id
  cross join ev
  where s.state = 'active'
    and s.zone <> 'reserved'
    and not t.is_blocked
    and not exists (select 1 from public.seat_assignments sa where sa.seat_id = s.id and sa.status <> 'released')
    and not (
      p_category <> 'staff' and s.zone = 'admin'
      and (ev.admin_priority_release_at is null or now() < ev.admin_priority_release_at)
    )
$$;

-- Disponibilité par catégorie : nombre de sièges libres et existence d'une paire
create or replace function public.placement_availability(p_event_id uuid, p_category text)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  with f as (select * from public.placement_free_seats(p_event_id, p_category, null))
  select jsonb_build_object(
    'free_seats', (select count(*) from f),
    'couple_available', exists (
      select 1 from public.seat_adjacencies adj
      join f a on a.seat_id = adj.seat_a
      join f b on b.seat_id = adj.seat_b
    )
  )
$$;

-- --------------------------------------------- Attribution d'une réservation -
-- Place les participants non placés d'une réservation. Retourne true si tous
-- les participants disposent d'un siège actif à l'issue de l'appel.
-- Pour un couple, ne place jamais les deux membres séparément.
create or replace function public.allocate_booking_seats(
  p_booking_id uuid,
  p_room_ids uuid[] default null,
  p_method text default 'auto'
)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_booking public.bookings%rowtype;
  v_category text;
  v_unplaced uuid[];
  v_partner_seat uuid;
  v_seat uuid;
  v_s1 uuid;
  v_s2 uuid;
  v_status public.assignment_status;
begin
  select * into v_booking from public.bookings where id = p_booking_id for update;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  if v_booking.status in ('cancelled', 'expired') then
    return false;
  end if;

  perform public.lock_event_placement(v_booking.event_id);

  select pc.code into v_category from public.participant_categories pc where pc.id = v_booking.category_id;

  select array_agg(p.id order by p.position) into v_unplaced
    from public.participants p
   where p.booking_id = p_booking_id
     and not exists (select 1 from public.seat_assignments sa where sa.participant_id = p.id and sa.status <> 'released');

  if v_unplaced is null then
    return true;
  end if;

  v_status := case when v_booking.status = 'confirmed' then 'confirmed'::public.assignment_status else 'temporary'::public.assignment_status end;

  if array_length(v_unplaced, 1) = 1 then
    -- Partenaire déjà placé ? => uniquement un siège adjacent à son siège.
    select sa.seat_id into v_partner_seat
      from public.seat_assignments sa
     where sa.booking_id = p_booking_id and sa.status <> 'released' and sa.participant_id <> v_unplaced[1]
     limit 1;

    if v_partner_seat is not null then
      select f.seat_id into v_seat
        from public.placement_free_seats(v_booking.event_id, v_category, p_room_ids) f
        join public.seat_adjacencies adj
          on (adj.seat_a = v_partner_seat and adj.seat_b = f.seat_id)
          or (adj.seat_b = v_partner_seat and adj.seat_a = f.seat_id)
       order by f.score, f.seat_code
       limit 1;
    else
      -- Solo : on pénalise les sièges dont l'occupation casserait des paires libres
      with f as (select * from public.placement_free_seats(v_booking.event_id, v_category, p_room_ids))
      select f.seat_id into v_seat
        from f
       order by f.score + 15 * (
                select count(*) from public.seat_adjacencies adj
                  join f f2 on f2.seat_id = case when adj.seat_a = f.seat_id then adj.seat_b else adj.seat_a end
                 where adj.seat_a = f.seat_id or adj.seat_b = f.seat_id
              ), f.seat_code
       limit 1;
    end if;

    if v_seat is null then
      return false;
    end if;

    insert into public.seat_assignments (event_id, seat_id, participant_id, booking_id, status, method, assigned_by, confirmed_at)
    values (v_booking.event_id, v_seat, v_unplaced[1], p_booking_id, v_status, p_method, auth.uid(),
            case when v_status = 'confirmed' then now() end);
    return true;
  end if;

  -- Couple : meilleure paire de sièges adjacents libres
  with f as (select * from public.placement_free_seats(v_booking.event_id, v_category, p_room_ids))
  select a.seat_id, b.seat_id into v_s1, v_s2
    from public.seat_adjacencies adj
    join f a on a.seat_id = adj.seat_a
    join f b on b.seat_id = adj.seat_b
   order by a.score + b.score + 5 * (
              select count(*) from public.seat_adjacencies adj2
                join f f3 on f3.seat_id = case when adj2.seat_a in (a.seat_id, b.seat_id) then adj2.seat_b else adj2.seat_a end
               where (adj2.seat_a in (a.seat_id, b.seat_id) or adj2.seat_b in (a.seat_id, b.seat_id))
                 and f3.seat_id not in (a.seat_id, b.seat_id)
            ), least(a.seat_code, b.seat_code)
   limit 1;

  if v_s1 is null then
    return false; -- jamais de séparation automatique d'un couple
  end if;

  insert into public.seat_assignments (event_id, seat_id, participant_id, booking_id, status, method, assigned_by, confirmed_at)
  values
    (v_booking.event_id, v_s1, v_unplaced[1], p_booking_id, v_status, p_method, auth.uid(), case when v_status = 'confirmed' then now() end),
    (v_booking.event_id, v_s2, v_unplaced[2], p_booking_id, v_status, p_method, auth.uid(), case when v_status = 'confirmed' then now() end);
  return true;
end;
$$;

-- Libère les attributions actives d'une réservation
create or replace function public.release_booking_seats(p_booking_id uuid, p_reason text)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_count int;
begin
  update public.seat_assignments
     set status = 'released', released_at = now(), release_reason = p_reason
   where booking_id = p_booking_id and status <> 'released';
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Les deux sièges sont-ils adjacents ?
create or replace function public.seats_are_adjacent(p_a uuid, p_b uuid)
returns boolean
language sql
stable
set search_path = public, extensions
as $$
  select exists (
    select 1 from public.seat_adjacencies
    where seat_a = least(p_a, p_b) and seat_b = greatest(p_a, p_b)
  )
$$;

-- Vue de diagnostic : capacité globale = somme des capacités des salles actives
create or replace view public.event_capacity
with (security_invoker = true)
as
select e.id as event_id,
       coalesce(sum(r.capacity) filter (where r.is_active), 0)::int as configured_capacity,
       (select count(*) from public.seats s join public.rooms r2 on r2.id = s.room_id
         where s.event_id = e.id and r2.is_active and s.state = 'active')::int as active_seats
from public.events e
left join public.rooms r on r.event_id = e.id
group by e.id;


-- ==================================================================
-- 20261209000500_booking_lifecycle.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 005 : cycle de vie des réservations
-- File d'e-mails, émission/révocation des billets, statut de paiement dérivé,
-- confirmation automatique, annulation/expiration, liste d'attente.
-- Fonctions internes : non exposées à l'API (cf. migration des droits).
-- =============================================================================

-- ------------------------------------------------------ File des e-mails ----
-- Ajoute un message à la file. La clé d'idempotence empêche tout doublon.
create or replace function public.enqueue_email(
  p_event_id uuid,
  p_template_code text,
  p_to_email text,
  p_to_name text,
  p_booking_id uuid,
  p_participant_id uuid,
  p_payload jsonb,
  p_idempotency_key text
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_id uuid;
begin
  if public.normalize_email(p_to_email) is null then
    return null;
  end if;
  insert into public.email_jobs (event_id, template_code, to_email, to_name, booking_id, participant_id, payload, idempotency_key, created_by)
  values (p_event_id, p_template_code, public.normalize_email(p_to_email), p_to_name, p_booking_id, p_participant_id,
          coalesce(p_payload, '{}'::jsonb), p_idempotency_key, auth.uid())
  on conflict (idempotency_key) do nothing
  returning id into v_id;
  return v_id;
end;
$$;

-- E-mail lié à une réservation, envoyé au participant principal ;
-- p_include_secondary : copie au second participant s'il a fourni un e-mail
-- (il ne reçoit alors que son propre billet).
create or replace function public.enqueue_booking_email(
  p_booking_id uuid,
  p_template_code text,
  p_key text,
  p_payload jsonb default '{}'::jsonb,
  p_include_secondary boolean default false
)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_booking public.bookings%rowtype;
  v_participant record;
  v_count int := 0;
  v_id uuid;
begin
  select * into v_booking from public.bookings where id = p_booking_id;
  if not found or v_booking.anonymized_at is not null then
    return 0;
  end if;
  for v_participant in
    select p.* from public.participants p where p.booking_id = p_booking_id order by p.position
  loop
    if v_participant.position = 1 then
      v_id := public.enqueue_email(v_booking.event_id, p_template_code, v_participant.email,
        v_participant.first_name || ' ' || v_participant.last_name, p_booking_id, v_participant.id,
        coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('scope', 'booking'),
        p_key || ':p1');
    elsif p_include_secondary and v_participant.email is not null
          and public.normalize_email(v_participant.email) is distinct from (
            select public.normalize_email(email) from public.participants where booking_id = p_booking_id and position = 1) then
      v_id := public.enqueue_email(v_booking.event_id, p_template_code, v_participant.email,
        v_participant.first_name || ' ' || v_participant.last_name, p_booking_id, v_participant.id,
        coalesce(p_payload, '{}'::jsonb) || jsonb_build_object('scope', 'participant', 'participant_ids', jsonb_build_array(v_participant.id)),
        p_key || ':p2');
    else
      continue;
    end if;
    if v_id is not null then
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;

-- ------------------------------------------------------------- Billets ------
create or replace function public.participant_ticket_snapshot(p_participant_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_build_object(
    'participant_name', p.first_name || ' ' || p.last_name,
    'category_code', bc.code,
    'category_label', bc.label,
    'pass_name', b.ticket_type_snapshot ->> 'name',
    'pass_code', b.ticket_type_snapshot ->> 'code',
    'booking_reference', b.reference,
    'room_code', r.code,
    'room_name', r.name,
    'table_label', t.label,
    'table_kind', t.kind,
    'seat_number', s.seat_number,
    'seat_code', s.code
  )
  from public.participants p
  join public.bookings b on b.id = p.booking_id
  join public.participant_categories bc on bc.id = b.category_id
  left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
  left join public.seats s on s.id = sa.seat_id
  left join public.room_tables t on t.id = s.table_id
  left join public.rooms r on r.id = s.room_id
  where p.id = p_participant_id
$$;

-- Émet un billet (nouvelle version si un billet a déjà existé)
create or replace function public.issue_participant_ticket(p_participant_id uuid, p_supersedes uuid default null)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_p record;
  v_assignment uuid;
  v_version int;
  v_ref text;
  v_id uuid;
begin
  select p.id, p.booking_id, p.event_id into v_p from public.participants p where p.id = p_participant_id;
  select id into v_assignment from public.seat_assignments where participant_id = p_participant_id and status = 'confirmed';
  if v_assignment is null then
    perform public.raise_app_error('NO_CONFIRMED_SEAT', 'Le participant ne dispose pas d''un placement confirmé : billet impossible à émettre.');
  end if;
  select coalesce(max(version), 0) + 1 into v_version from public.tickets where participant_id = p_participant_id;
  loop
    v_ref := 'TKT-' || public.gen_code(8);
    exit when not exists (select 1 from public.tickets where reference = v_ref);
  end loop;
  insert into public.tickets (event_id, booking_id, participant_id, seat_assignment_id, reference, version, snapshot, supersedes_ticket_id, issued_by)
  values (v_p.event_id, v_p.booking_id, p_participant_id, v_assignment, v_ref, v_version,
          public.participant_ticket_snapshot(p_participant_id), p_supersedes, auth.uid())
  returning id into v_id;
  return v_id;
end;
$$;

-- Émet les billets manquants d'une réservation confirmée ; retourne le nombre émis
create or replace function public.issue_tickets_for_booking(p_booking_id uuid)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_p record;
  v_count int := 0;
begin
  if (select status from public.bookings where id = p_booking_id) <> 'confirmed' then
    perform public.raise_app_error('BOOKING_NOT_CONFIRMED', 'Les billets ne sont émis que pour une réservation confirmée (paiement validé et placement confirmé).');
  end if;
  for v_p in
    select p.id from public.participants p
     where p.booking_id = p_booking_id
       and not exists (select 1 from public.tickets t where t.participant_id = p.id and t.status = 'active')
     order by p.position
  loop
    perform public.issue_participant_ticket(v_p.id, (
      select id from public.tickets where participant_id = v_p.id order by version desc limit 1));
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

-- Révoque le billet actif d'un participant (nouvelle version à suivre, ou annulation)
create or replace function public.revoke_participant_ticket(
  p_participant_id uuid,
  p_reason text,
  p_status public.ticket_status default 'revoked'
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_id uuid;
begin
  update public.tickets
     set status = p_status, revoked_at = now(), revoked_by = auth.uid(), revoke_reason = p_reason
   where participant_id = p_participant_id and status = 'active'
  returning id into v_id;
  return v_id;
end;
$$;

-- Réémet le billet d'un participant après modification de placement
create or replace function public.reissue_participant_ticket(p_participant_id uuid, p_reason text)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_old uuid;
begin
  v_old := public.revoke_participant_ticket(p_participant_id, p_reason, 'revoked');
  if v_old is null then
    return null;
  end if;
  return public.issue_participant_ticket(p_participant_id, v_old);
end;
$$;

-- ----------------------------------------------------- Statut de paiement ---
create or replace function public.recompute_payment_status(p_booking_id uuid)
returns public.payment_status
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_total int;
  v_paid int;
  v_refunded int;
  v_net int;
  v_has_pending boolean;
  v_last_problem boolean;
  v_status public.payment_status;
begin
  select total_cents into v_total from public.bookings where id = p_booking_id;
  select coalesce(sum(amount_cents) filter (where kind = 'payment' and status = 'validated'), 0),
         coalesce(sum(amount_cents) filter (where kind = 'refund' and status = 'validated'), 0),
         coalesce(bool_or(kind = 'payment' and status = 'declared'), false)
    into v_paid, v_refunded, v_has_pending
    from public.payments where booking_id = p_booking_id;
  v_has_pending := v_has_pending or exists (select 1 from public.payment_proofs where booking_id = p_booking_id and status = 'pending');
  select status in ('rejected', 'correction_requested') into v_last_problem
    from public.payments where booking_id = p_booking_id and kind = 'payment'
   order by created_at desc limit 1;
  v_net := v_paid - v_refunded;

  v_status := case
    when v_refunded > 0 and v_net <= 0 then 'refunded'
    when v_net >= v_total then 'paid'
    when v_has_pending then 'verifying'
    when v_net > 0 then 'partially_paid'
    when coalesce(v_last_problem, false) then 'refused'
    else 'unpaid'
  end;

  update public.bookings
     set payment_status = v_status, amount_paid_cents = v_paid, amount_refunded_cents = v_refunded
   where id = p_booking_id;
  return v_status;
end;
$$;

-- -------------------------------------------------- Confirmation auto -------
-- Recalcule l'état d'une réservation. Confirme automatiquement lorsque :
-- paiement complet validé + catégorie vérifiée (si requis) + placement complet.
-- Émet alors les billets et programme l'e-mail « Paiement validé ».
create or replace function public.refresh_booking_state(p_booking_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_booking public.bookings%rowtype;
  v_payment public.payment_status;
  v_placed boolean;
  v_issued int := 0;
begin
  select * into v_booking from public.bookings where id = p_booking_id for update;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  v_payment := public.recompute_payment_status(p_booking_id);

  if v_booking.status = 'pending' and v_payment = 'paid' then
    if v_booking.category_verification not in ('not_required', 'verified') then
      update public.bookings set needs_attention = true,
             attention_reason = 'Paiement complet : catégorie Administration à vérifier avant confirmation.'
       where id = p_booking_id;
      return jsonb_build_object('status', v_booking.status, 'payment_status', v_payment, 'confirmed', false, 'reason', 'CATEGORY_VERIFICATION_REQUIRED');
    end if;

    v_placed := public.allocate_booking_seats(p_booking_id);
    if not v_placed then
      update public.bookings set needs_attention = true,
             attention_reason = 'Paiement complet mais aucun placement compatible : intervention requise.'
       where id = p_booking_id;
      return jsonb_build_object('status', v_booking.status, 'payment_status', v_payment, 'confirmed', false, 'reason', 'NO_COMPATIBLE_PLACEMENT');
    end if;

    update public.seat_assignments set status = 'confirmed', confirmed_at = now()
     where booking_id = p_booking_id and status = 'temporary';
    update public.bookings
       set status = 'confirmed', confirmed_at = now(), expires_at = null,
           needs_attention = false, attention_reason = null
     where id = p_booking_id;
    update public.waitlist set status = 'converted', converted_at = now() where booking_id = p_booking_id and status <> 'converted';

    v_issued := public.issue_tickets_for_booking(p_booking_id);
    perform public.enqueue_booking_email(p_booking_id, 'payment_validated', 'payment_validated:' || p_booking_id, '{}'::jsonb, true);
    perform public.log_audit(v_booking.event_id, 'booking.confirmed', 'booking', p_booking_id,
      jsonb_build_object('tickets_issued', v_issued));
    return jsonb_build_object('status', 'confirmed', 'payment_status', v_payment, 'confirmed', true, 'tickets_issued', v_issued);
  end if;

  if v_booking.status = 'pending' and v_booking.needs_attention and v_payment <> 'paid'
     and v_booking.attention_reason like 'Paiement complet%' then
    update public.bookings set needs_attention = false, attention_reason = null where id = p_booking_id;
  end if;

  return jsonb_build_object('status', v_booking.status, 'payment_status', v_payment, 'confirmed', v_booking.status = 'confirmed');
end;
$$;

-- ------------------------------------------------ Annulation / expiration ---
create or replace function public.close_booking(
  p_booking_id uuid,
  p_kind public.booking_status,
  p_reason text,
  p_notify boolean default true
)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_booking public.bookings%rowtype;
  v_p record;
  v_released int;
begin
  if p_kind not in ('cancelled', 'expired') then
    perform public.raise_app_error('INVALID_TRANSITION', 'Transition de statut invalide.');
  end if;
  select * into v_booking from public.bookings where id = p_booking_id for update;
  if v_booking.status in ('cancelled', 'expired') then
    return; -- idempotent
  end if;

  perform public.lock_event_placement(v_booking.event_id);
  v_released := public.release_booking_seats(p_booking_id, case p_kind when 'expired' then 'expired' else 'cancelled' end);
  for v_p in select id from public.participants where booking_id = p_booking_id loop
    perform public.revoke_participant_ticket(v_p.id, coalesce(p_reason, p_kind::text), 'cancelled');
  end loop;

  update public.bookings
     set status = p_kind,
         cancelled_at = case when p_kind = 'cancelled' then now() end,
         expired_at = case when p_kind = 'expired' then now() end,
         cancel_reason = p_reason,
         expires_at = null,
         needs_attention = false,
         attention_reason = null
   where id = p_booking_id;
  update public.waitlist set status = 'cancelled' where booking_id = p_booking_id and status in ('waiting', 'offered');
  -- Les rappels encore en file n'ont plus lieu d'être
  update public.email_jobs set status = 'cancelled', last_error = 'Réservation ' || p_kind::text
   where booking_id = p_booking_id and status = 'pending' and template_code in ('payment_reminder', 'event_reminder');

  if p_notify then
    perform public.enqueue_booking_email(p_booking_id,
      case p_kind when 'expired' then 'booking_expired' else 'booking_cancelled' end,
      'booking_closed:' || p_booking_id, jsonb_build_object('reason', coalesce(p_reason, '')), true);
  end if;

  perform public.log_audit(v_booking.event_id, 'booking.' || p_kind::text, 'booking', p_booking_id,
    jsonb_build_object('reason', p_reason, 'seats_released', v_released));

  if v_released > 0 then
    perform public.process_waitlist(v_booking.event_id);
  end if;
end;
$$;

-- --------------------------------------------------------- Liste d'attente --
-- Propose les places libérées aux réservations en liste d'attente (FIFO).
-- Une réservation placée repasse « en attente de paiement » avec un délai.
create or replace function public.offer_waitlisted_booking(p_booking_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_booking public.bookings%rowtype;
  v_hours int;
begin
  select * into v_booking from public.bookings where id = p_booking_id for update;
  if v_booking.status <> 'waitlisted' then
    return false;
  end if;
  if not public.allocate_booking_seats(p_booking_id) then
    return false;
  end if;
  select hold_duration_hours into v_hours from public.events where id = v_booking.event_id;
  update public.bookings set status = 'pending', expires_at = now() + make_interval(hours => v_hours)
   where id = p_booking_id;
  update public.waitlist set status = 'offered', offered_at = now() where booking_id = p_booking_id;
  perform public.recompute_payment_status(p_booking_id);
  perform public.enqueue_booking_email(p_booking_id, 'waitlist_offer', 'waitlist_offer:' || p_booking_id);
  perform public.log_audit(v_booking.event_id, 'waitlist.offered', 'booking', p_booking_id, '{}'::jsonb);
  return true;
end;
$$;

create or replace function public.process_waitlist(p_event_id uuid)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_row record;
  v_count int := 0;
begin
  if not coalesce((select waitlist_auto_offer from public.events where id = p_event_id), false) then
    return 0;
  end if;
  for v_row in
    select w.booking_id from public.waitlist w
     join public.bookings b on b.id = w.booking_id
    where w.event_id = p_event_id and w.status = 'waiting' and b.status = 'waitlisted'
    order by w.created_at
  loop
    if public.offer_waitlisted_booking(v_row.booking_id) then
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;

-- --------------------------------------------- Instructions de paiement -----
create or replace function public.payment_method_label(p_method public.payment_method)
returns text
language sql
immutable
as $$
  select case p_method
    when 'wero' then 'Wero'
    when 'paypal' then 'PayPal'
    when 'bank_transfer' then 'Virement bancaire'
    when 'cash' then 'Espèces'
  end
$$;

create or replace function public.payment_instructions(p_event_id uuid, p_method public.payment_method)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select coalesce((
    select value -> p_method::text from public.settings
     where event_id = p_event_id and key = 'payment.methods'
  ), '{}'::jsonb) || jsonb_build_object('method', p_method, 'label', public.payment_method_label(p_method))
$$;


-- ==================================================================
-- 20261209000600_public_api.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 006 : API publique (sans compte)
-- Toutes les données sont validées côté serveur. Les participants ne
-- choisissent jamais leur place. Aucune table n'est accessible directement.
-- =============================================================================

-- Événement public courant (par slug, sinon le plus récent publié)
create or replace function public.resolve_public_event(p_slug text default null)
returns public.events
language sql
stable
security definer
set search_path = public, extensions
as $$
  select e.* from public.events e
   where (p_slug is null or e.slug = p_slug)
     and e.status in ('published', 'closed')
   order by e.starts_at desc nulls last, e.created_at desc
   limit 1
$$;

create or replace function public.booking_window_state(p_event public.events)
returns text
language sql
stable
as $$
  select case
    when p_event.id is null then 'unavailable'
    when p_event.status <> 'published' then 'closed'
    when p_event.booking_opens_at is not null and now() < p_event.booking_opens_at then 'not_yet_open'
    when p_event.booking_closes_at is not null and now() >= p_event.booking_closes_at then 'closed'
    when p_event.starts_at is not null and now() >= p_event.starts_at then 'closed'
    else 'open'
  end
$$;

-- --------------------------------------------------------- Infos publiques --
create or replace function public.get_public_event(p_slug text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_event public.events;
  v_avail_student jsonb;
  v_avail_staff jsonb;
  v_methods jsonb;
begin
  v_event := public.resolve_public_event(p_slug);
  if v_event.id is null then
    return null;
  end if;

  v_avail_student := public.placement_availability(v_event.id, 'student');
  v_avail_staff := public.placement_availability(v_event.id, 'staff');

  select coalesce(jsonb_agg(m.value || jsonb_build_object('code', m.key, 'method', m.key, 'label', public.payment_method_label(m.key::public.payment_method))
                            order by array_position(array['wero', 'paypal', 'bank_transfer', 'cash'], m.key)), '[]'::jsonb)
    into v_methods
    from public.settings s, jsonb_each(s.value) m
   where s.event_id = v_event.id and s.key = 'payment.methods' and coalesce((m.value ->> 'enabled')::boolean, false);

  return jsonb_build_object(
    'event', jsonb_build_object(
      'id', v_event.id, 'slug', v_event.slug, 'name', v_event.name,
      'organization_name', v_event.organization_name, 'description', v_event.description,
      'status', v_event.status, 'timezone', v_event.timezone, 'currency', v_event.currency,
      'starts_at', v_event.starts_at, 'ends_at', v_event.ends_at, 'doors_open_at', v_event.doors_open_at,
      'venue_name', v_event.venue_name, 'address', v_event.address, 'dress_code', v_event.dress_code,
      'access_conditions', v_event.access_conditions, 'participation_terms', v_event.participation_terms,
      'contact_email', v_event.contact_email, 'contact_phone', v_event.contact_phone,
      'logo_url', v_event.logo_url, 'poster_url', v_event.poster_url,
      'booking_opens_at', v_event.booking_opens_at, 'booking_closes_at', v_event.booking_closes_at,
      'hold_duration_hours', v_event.hold_duration_hours, 'terms_version', v_event.terms_version,
      'data_retention_days', v_event.data_retention_days,
      'is_demo', v_event.is_demo
    ),
    'booking_state', public.booking_window_state(v_event),
    'capacity', jsonb_build_object(
      'total', (select coalesce(sum(capacity), 0) from public.rooms where event_id = v_event.id and is_active),
      'available', (select count(*) from public.seats s join public.rooms r on r.id = s.room_id
                     left join public.room_tables t on t.id = s.table_id
                    where s.event_id = v_event.id and r.is_active and s.state = 'active' and s.zone <> 'reserved'
                      and not coalesce(t.is_blocked, false)
                      and not exists (select 1 from public.seat_assignments sa where sa.seat_id = s.id and sa.status <> 'released'))
    ),
    'availability', jsonb_build_object('student', v_avail_student, 'staff', v_avail_staff),
    'categories', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'code', c.code, 'label', c.label, 'description', c.description,
        'requires_verification', c.requires_verification,
        'passes', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'id', tt.id, 'code', tt.code, 'name', tt.name, 'description', tt.description,
            'price_cents', tt.price_cents, 'seats_count', tt.seats_count,
            'available', case when tt.seats_count = 2
                              then coalesce(((case c.code when 'staff' then v_avail_staff else v_avail_student end) ->> 'couple_available')::boolean, false)
                              else coalesce(((case c.code when 'staff' then v_avail_staff else v_avail_student end) ->> 'free_seats')::int, 0) >= 1 end
          ) order by tt.sort_order, tt.seats_count), '[]'::jsonb)
          from public.ticket_types tt where tt.category_id = c.id and tt.is_active
        )
      ) order by c.sort_order), '[]'::jsonb)
      from public.participant_categories c
      where c.event_id = v_event.id and c.is_active and c.code in ('student', 'staff')
    ),
    'partner_categories', (
      select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'label', c.label) order by c.sort_order), '[]'::jsonb)
      from public.participant_categories c where c.event_id = v_event.id and c.is_active
    ),
    'payment_methods', v_methods,
    'legal', coalesce((select value from public.settings where event_id = v_event.id and key = 'legal' and is_public), '{}'::jsonb),
    'faq', coalesce((select value from public.settings where event_id = v_event.id and key = 'faq' and is_public), '[]'::jsonb)
  );
end;
$$;

-- ----------------------------------------------------- Création publique ----
-- Validation et normalisation d'un participant ; retourne l'objet nettoyé.
create or replace function public.validate_participant(p_data jsonb, p_position int, p_category text)
returns jsonb
language plpgsql
stable
as $$
declare
  v jsonb;
  v_first text := public.clean_text(p_data ->> 'first_name', 80);
  v_last text := public.clean_text(p_data ->> 'last_name', 80);
  v_email text := public.normalize_email(p_data ->> 'email');
  v_phone text := public.clean_text(p_data ->> 'phone', 24);
  v_inst text := public.clean_text(p_data ->> 'institution', 120);
  v_campus text := public.clean_text(p_data ->> 'campus', 120);
  v_class text := public.clean_text(p_data ->> 'class_name', 120);
  v_job text := public.clean_text(p_data ->> 'job_title', 120);
  v_label text := case p_position when 1 then 'participant principal' else 'second participant' end;
begin
  if v_first is null or v_last is null then
    perform public.raise_app_error('INVALID_PARTICIPANT', format('Nom et prénom du %s obligatoires.', v_label));
  end if;
  if v_first !~ '^[[:alpha:][:space:]''’.-]+$' or v_last !~ '^[[:alpha:][:space:]''’.-]+$' then
    perform public.raise_app_error('INVALID_PARTICIPANT', format('Nom ou prénom du %s invalide.', v_label));
  end if;
  if p_position = 1 then
    if not public.is_valid_email(v_email) then
      perform public.raise_app_error('INVALID_EMAIL', 'Adresse e-mail du participant principal invalide.');
    end if;
    if not public.is_valid_phone(v_phone) then
      perform public.raise_app_error('INVALID_PHONE', 'Numéro de téléphone invalide.');
    end if;
    if v_inst is null then
      perform public.raise_app_error('INVALID_PARTICIPANT', 'L''école ou l''établissement est obligatoire.');
    end if;
    if p_category = 'student' and v_class is null then
      perform public.raise_app_error('INVALID_PARTICIPANT', 'La classe ou formation est obligatoire pour un étudiant.');
    end if;
    if p_category = 'staff' and v_job is null then
      perform public.raise_app_error('INVALID_PARTICIPANT', 'La fonction ou le service est obligatoire pour un membre de l''administration.');
    end if;
  else
    if v_email is not null and not public.is_valid_email(v_email) then
      perform public.raise_app_error('INVALID_EMAIL', 'Adresse e-mail du second participant invalide.');
    end if;
    v_phone := null; -- non collecté pour le second participant (minimisation)
  end if;
  v := jsonb_build_object(
    'first_name', v_first, 'last_name', v_last, 'email', v_email, 'phone', v_phone,
    'institution', v_inst, 'campus', v_campus,
    'class_name', case when p_category = 'student' then v_class end,
    'job_title', case when p_category = 'staff' then v_job end
  );
  return v;
end;
$$;

-- Cœur de création d'une réservation (public ou back-office)
create or replace function public.create_booking_internal(
  p_event public.events,
  p_payload jsonb,
  p_source text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_category public.participant_categories%rowtype;
  v_type public.ticket_types%rowtype;
  v_method public.payment_method;
  v_methods jsonb;
  v_parts jsonb := coalesce(p_payload -> 'participants', '[]'::jsonb);
  v_p1 jsonb;
  v_p2 jsonb;
  v_p2_category public.participant_categories%rowtype;
  v_booking_id uuid := gen_random_uuid();
  v_reference text;
  v_placed boolean;
  v_status public.booking_status := 'pending';
  v_tx_ref text := public.clean_text(p_payload ->> 'transaction_reference', 120);
  v_comment text := public.clean_text(p_payload ->> 'comment', 1000);
  v_active_count int;
  v_token text;
  v_expires timestamptz;
begin
  -- Catégorie et pass
  select * into v_category from public.participant_categories
   where event_id = p_event.id and code = p_payload ->> 'category' and is_active and code in ('student', 'staff');
  if not found then
    perform public.raise_app_error('INVALID_CATEGORY', 'Catégorie de participant invalide.');
  end if;
  begin
    select * into v_type from public.ticket_types
     where id = (p_payload ->> 'ticket_type_id')::uuid and event_id = p_event.id and category_id = v_category.id
       and (is_active or p_source = 'admin');
  exception when invalid_text_representation then
    perform public.raise_app_error('INVALID_TICKET_TYPE', 'Pass invalide.');
  end;
  if v_type.id is null then
    perform public.raise_app_error('INVALID_TICKET_TYPE', 'Ce pass n''est pas disponible pour la catégorie choisie.');
  end if;

  -- Moyen de paiement activé
  begin
    v_method := (p_payload ->> 'payment_method')::public.payment_method;
  exception when invalid_text_representation then
    perform public.raise_app_error('INVALID_PAYMENT_METHOD', 'Moyen de paiement invalide.');
  end;
  if v_method is null then
    perform public.raise_app_error('INVALID_PAYMENT_METHOD', 'Moyen de paiement obligatoire.');
  end if;
  select value into v_methods from public.settings where event_id = p_event.id and key = 'payment.methods';
  if p_source = 'public' and not coalesce((v_methods -> v_method::text ->> 'enabled')::boolean, false) then
    perform public.raise_app_error('INVALID_PAYMENT_METHOD', 'Ce moyen de paiement n''est pas proposé.');
  end if;

  -- Participants
  if jsonb_typeof(v_parts) <> 'array' or jsonb_array_length(v_parts) <> v_type.seats_count then
    perform public.raise_app_error('INVALID_PARTICIPANT_COUNT',
      format('Ce pass nécessite exactement %s participant(s).', v_type.seats_count));
  end if;
  v_p1 := public.validate_participant(v_parts -> 0, 1, v_category.code);
  if v_type.seats_count = 2 then
    select * into v_p2_category from public.participant_categories
     where event_id = p_event.id and code = coalesce(v_parts -> 1 ->> 'category', v_category.code) and is_active;
    if not found then
      perform public.raise_app_error('INVALID_CATEGORY', 'Catégorie du second participant invalide.');
    end if;
    v_p2 := public.validate_participant(v_parts -> 1, 2, v_p2_category.code);
  end if;

  -- Protection contre les réservations multiples abusives
  select count(*) into v_active_count
    from public.bookings b join public.participants p on p.booking_id = b.id and p.position = 1
   where b.event_id = p_event.id and b.status in ('pending', 'confirmed', 'waitlisted')
     and lower(p.email) = v_p1 ->> 'email';
  if p_source = 'public' and v_active_count >= p_event.max_active_bookings_per_email then
    perform public.raise_app_error('TOO_MANY_BOOKINGS',
      format('Cette adresse e-mail dispose déjà de %s réservation(s) active(s). Contactez l''organisation si besoin.', v_active_count));
  end if;

  if p_source = 'public' and not coalesce((p_payload ->> 'consent')::boolean, false) then
    perform public.raise_app_error('CONSENT_REQUIRED', 'Vous devez accepter les conditions de participation et la politique de confidentialité.');
  end if;

  loop
    v_reference := 'GALA-' || public.gen_code(6);
    exit when not exists (select 1 from public.bookings where reference = v_reference);
  end loop;

  v_expires := now() + make_interval(hours => p_event.hold_duration_hours);
  v_token := public.gen_token(24);

  insert into public.bookings (
    id, event_id, reference, ticket_type_id, category_id, ticket_type_snapshot, seats_count, total_cents, currency,
    payment_method, status, payment_status, category_verification, expires_at, tracking_token, source, created_by,
    consent_accepted_at, consent_version, user_comment, ip_hash, is_demo
  ) values (
    v_booking_id, p_event.id, v_reference, v_type.id, v_category.id,
    jsonb_build_object('id', v_type.id, 'code', v_type.code, 'name', v_type.name, 'price_cents', v_type.price_cents,
                       'seats_count', v_type.seats_count, 'category_code', v_category.code, 'category_label', v_category.label),
    v_type.seats_count, v_type.price_cents, p_event.currency,
    v_method, 'pending', 'unpaid',
    case when v_category.requires_verification then 'pending' else 'not_required' end::public.category_verification,
    v_expires, v_token, p_source, auth.uid(),
    case when coalesce((p_payload ->> 'consent')::boolean, false) then now() end, p_event.terms_version,
    v_comment, case when p_source = 'public' then public.request_ip_hash() end, p_event.is_demo
  );

  insert into public.participants (event_id, booking_id, position, category_id, first_name, last_name, email, phone, institution, campus, class_name, job_title)
  values (p_event.id, v_booking_id, 1, v_category.id, v_p1 ->> 'first_name', v_p1 ->> 'last_name', v_p1 ->> 'email', v_p1 ->> 'phone',
          v_p1 ->> 'institution', v_p1 ->> 'campus', v_p1 ->> 'class_name', v_p1 ->> 'job_title');
  if v_p2 is not null then
    insert into public.participants (event_id, booking_id, position, category_id, first_name, last_name, email, phone, institution, campus, class_name, job_title)
    values (p_event.id, v_booking_id, 2, v_p2_category.id, v_p2 ->> 'first_name', v_p2 ->> 'last_name', v_p2 ->> 'email', null,
            v_p2 ->> 'institution', v_p2 ->> 'campus', v_p2 ->> 'class_name', v_p2 ->> 'job_title');
  end if;

  -- Attribution automatique et blocage temporaire des places
  v_placed := public.allocate_booking_seats(v_booking_id);
  if not v_placed then
    if coalesce((p_payload ->> 'accept_waitlist')::boolean, false) then
      v_status := 'waitlisted';
      perform public.release_booking_seats(v_booking_id, 'waitlist');
      update public.bookings set status = 'waitlisted', expires_at = null where id = v_booking_id;
      insert into public.waitlist (event_id, booking_id) values (p_event.id, v_booking_id);
    else
      perform public.raise_app_error('NO_SEATS_AVAILABLE',
        case when v_type.seats_count = 2
             then 'Il ne reste plus deux places adjacentes disponibles pour un pass couple. Vous pouvez rejoindre la liste d''attente.'
             else 'Il ne reste plus de place disponible pour cette catégorie. Vous pouvez rejoindre la liste d''attente.' end);
    end if;
  end if;

  -- Déclaration de paiement (référence de transaction fournie)
  if v_status = 'pending' and v_tx_ref is not null then
    insert into public.payments (event_id, booking_id, kind, status, method, amount_cents, transaction_reference, payer_comment)
    values (p_event.id, v_booking_id, 'payment', 'declared', v_method, greatest(v_type.price_cents, 1), v_tx_ref, v_comment);
  end if;
  if v_status = 'pending' then
    perform public.refresh_booking_state(v_booking_id); -- confirme immédiatement un pass gratuit
  else
    perform public.recompute_payment_status(v_booking_id);
  end if;

  perform public.enqueue_booking_email(v_booking_id,
    case when v_status = 'waitlisted' then 'waitlist_joined' else 'booking_confirmation' end,
    'booking_created:' || v_booking_id);

  perform public.log_audit(p_event.id, 'booking.created', 'booking', v_booking_id,
    jsonb_build_object('source', p_source, 'status', v_status, 'pass', v_type.code, 'category', v_category.code,
                       'total_cents', v_type.price_cents, 'method', v_method));

  return jsonb_build_object(
    'booking_id', v_booking_id,
    'reference', v_reference,
    'tracking_token', v_token,
    'status', (select status from public.bookings where id = v_booking_id),
    'payment_status', (select payment_status from public.bookings where id = v_booking_id),
    'total_cents', v_type.price_cents,
    'currency', p_event.currency,
    'payment_method', v_method,
    'expires_at', case when v_status = 'pending' then v_expires end
  );
end;
$$;

create or replace function public.create_booking(p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_event public.events;
  v_ip text := public.request_ip_hash();
  v_started bigint;
begin
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Requête invalide.');
  end if;
  -- Anti-spam : champ piège et délai minimal de saisie
  if coalesce(p_payload ->> 'website', '') <> '' then
    perform public.raise_app_error('SPAM_DETECTED', 'Requête refusée.');
  end if;
  begin
    v_started := (p_payload ->> 'started_at')::bigint;
  exception when others then
    v_started := null;
  end;
  if v_started is not null and (extract(epoch from now()) * 1000 - v_started) < 3000 then
    perform public.raise_app_error('SPAM_DETECTED', 'Formulaire envoyé trop rapidement. Merci de réessayer.');
  end if;

  perform public.check_rate_limit('booking:ip:' || v_ip, 6, 600);
  perform public.check_rate_limit('booking:ipday:' || v_ip, 30, 86400);
  perform public.check_rate_limit('booking:email:' || public.normalize_email(p_payload -> 'participants' -> 0 ->> 'email'), 6, 3600);

  v_event := public.resolve_public_event(nullif(p_payload ->> 'event_slug', ''));
  if public.booking_window_state(v_event) <> 'open' then
    perform public.raise_app_error('BOOKING_CLOSED', 'Les réservations ne sont pas ouvertes pour le moment.');
  end if;

  return public.create_booking_internal(v_event, p_payload, 'public');
end;
$$;

-- --------------------------------------------------------- Suivi sécurisé ---
create or replace function public.find_booking_by_token(p_reference text, p_token text)
returns public.bookings
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_booking public.bookings;
begin
  if p_reference is null or p_token is null or length(p_token) < 20 then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Lien de suivi invalide ou expiré.');
  end if;
  select * into v_booking from public.bookings
   where reference = upper(btrim(p_reference)) and tracking_token = btrim(p_token) and anonymized_at is null;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Lien de suivi invalide ou expiré.');
  end if;
  return v_booking;
end;
$$;

create or replace function public.get_booking_by_token(p_reference text, p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_event public.events;
begin
  perform public.check_rate_limit('track:ip:' || public.request_ip_hash(), 60, 600);
  v_b := public.find_booking_by_token(p_reference, p_token);
  select * into v_event from public.events where id = v_b.event_id;

  return jsonb_build_object(
    'booking', jsonb_build_object(
      'id', v_b.id, 'reference', v_b.reference, 'status', v_b.status, 'payment_status', v_b.payment_status,
      'category_verification', v_b.category_verification, 'created_at', v_b.created_at, 'expires_at', v_b.expires_at,
      'total_cents', v_b.total_cents, 'amount_paid_cents', greatest(v_b.amount_paid_cents - v_b.amount_refunded_cents, 0),
      'amount_due_cents', greatest(v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents), 0),
      'currency', v_b.currency, 'payment_method', v_b.payment_method,
      'payment_method_label', public.payment_method_label(v_b.payment_method),
      'pass_name', v_b.ticket_type_snapshot ->> 'name', 'pass_code', v_b.ticket_type_snapshot ->> 'code',
      'category_label', v_b.ticket_type_snapshot ->> 'category_label', 'seats_count', v_b.seats_count,
      'confirmed_at', v_b.confirmed_at, 'cancelled_at', v_b.cancelled_at, 'expired_at', v_b.expired_at,
      'cancel_reason', v_b.cancel_reason
    ),
    'participants', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'position', p.position, 'first_name', p.first_name, 'last_name', p.last_name,
        'category_label', c.label,
        'placement', case when v_b.status = 'confirmed' and s.id is not null then jsonb_build_object(
          'room_name', r.name, 'room_code', r.code, 'table_label', t.label, 'table_kind', t.kind,
          'seat_number', s.seat_number, 'seat_code', s.code) end
      ) order by p.position), '[]'::jsonb)
      from public.participants p
      join public.participant_categories c on c.id = p.category_id
      left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
      left join public.seats s on s.id = sa.seat_id
      left join public.room_tables t on t.id = s.table_id
      left join public.rooms r on r.id = s.room_id
      where p.booking_id = v_b.id
    ),
    'payments', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'kind', pay.kind, 'status', pay.status, 'method', pay.method, 'amount_cents', pay.amount_cents,
        'transaction_reference', pay.transaction_reference, 'declared_at', pay.declared_at,
        'validated_at', pay.validated_at, 'rejection_reason', pay.rejection_reason
      ) order by pay.created_at), '[]'::jsonb)
      from public.payments pay where pay.booking_id = v_b.id
    ),
    'proofs', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'status', pp.status, 'uploaded_at', pp.uploaded_at,
        'review_note', case when pp.status = 'rejected' then pp.review_note end
      ) order by pp.uploaded_at), '[]'::jsonb)
      from public.payment_proofs pp where pp.booking_id = v_b.id
    ),
    'payment_instructions', public.payment_instructions(v_b.event_id, v_b.payment_method),
    'tickets', case when v_b.status = 'confirmed' then (
      select coalesce(jsonb_agg(jsonb_build_object(
        'token', tk.qr_token, 'reference', tk.reference, 'version', tk.version, 'status', tk.status,
        'participant_name', p.first_name || ' ' || p.last_name
      ) order by p.position), '[]'::jsonb)
      from public.tickets tk join public.participants p on p.id = tk.participant_id
      where tk.booking_id = v_b.id and tk.status = 'active') else '[]'::jsonb end,
    'event', jsonb_build_object(
      'name', v_event.name, 'starts_at', v_event.starts_at, 'ends_at', v_event.ends_at, 'timezone', v_event.timezone,
      'venue_name', v_event.venue_name, 'address', v_event.address, 'contact_email', v_event.contact_email
    ),
    'can_upload_proof', v_b.status = 'pending' and v_b.payment_status <> 'paid'
      and (select count(*) from public.payment_proofs where booking_id = v_b.id) < 5
  );
end;
$$;

-- Déclaration d'un paiement effectué hors plateforme (sans fichier)
create or replace function public.declare_payment(
  p_reference text,
  p_token text,
  p_transaction_reference text,
  p_comment text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_tx text := public.clean_text(p_transaction_reference, 120);
  v_payment uuid;
begin
  perform public.check_rate_limit('declare:ip:' || public.request_ip_hash(), 10, 3600);
  v_b := public.find_booking_by_token(p_reference, p_token);
  if v_b.status <> 'pending' or v_b.payment_status = 'paid' then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Cette réservation n''attend pas de paiement.');
  end if;
  if v_tx is null then
    perform public.raise_app_error('INVALID_PAYLOAD', 'La référence de transaction est obligatoire.');
  end if;
  select id into v_payment from public.payments
   where booking_id = v_b.id and kind = 'payment' and status = 'declared' order by created_at desc limit 1;
  if v_payment is null then
    insert into public.payments (event_id, booking_id, kind, status, method, amount_cents, transaction_reference, payer_comment)
    values (v_b.event_id, v_b.id, 'payment', 'declared', v_b.payment_method,
            greatest(v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents), 1), v_tx, public.clean_text(p_comment, 1000))
    returning id into v_payment;
  else
    update public.payments set transaction_reference = v_tx, payer_comment = coalesce(public.clean_text(p_comment, 1000), payer_comment), declared_at = now()
     where id = v_payment;
  end if;
  perform public.recompute_payment_status(v_b.id);
  perform public.enqueue_booking_email(v_b.id, 'proof_received', 'proof_received:payment:' || v_payment || ':' || md5(v_tx));
  perform public.log_audit(v_b.event_id, 'payment.declared', 'booking', v_b.id, jsonb_build_object('payment_id', v_payment));
  return jsonb_build_object('ok', true, 'payment_status', (select payment_status from public.bookings where id = v_b.id));
end;
$$;

-- Vérification du jeton par l'Edge Function de téléversement (service_role)
create or replace function public.verify_booking_token(p_reference text, p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
begin
  v_b := public.find_booking_by_token(p_reference, p_token);
  return jsonb_build_object(
    'booking_id', v_b.id, 'event_id', v_b.event_id, 'status', v_b.status, 'payment_status', v_b.payment_status,
    'proof_count', (select count(*) from public.payment_proofs where booking_id = v_b.id),
    'can_upload', v_b.status = 'pending' and v_b.payment_status <> 'paid'
      and (select count(*) from public.payment_proofs where booking_id = v_b.id) < 5
  );
end;
$$;

-- Enregistrement d'un justificatif déjà stocké (appelé par l'Edge Function)
-- Un justificatif ne valide JAMAIS automatiquement un paiement.
create or replace function public.register_payment_proof(
  p_reference text,
  p_token text,
  p_storage_path text,
  p_mime_type text,
  p_size_bytes int,
  p_original_name text,
  p_transaction_reference text default null,
  p_comment text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_payment uuid;
  v_proof uuid;
  v_tx text := public.clean_text(p_transaction_reference, 120);
begin
  v_b := public.find_booking_by_token(p_reference, p_token);
  if v_b.status <> 'pending' or v_b.payment_status = 'paid' then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Cette réservation n''attend pas de justificatif.');
  end if;
  if (select count(*) from public.payment_proofs where booking_id = v_b.id) >= 5 then
    perform public.raise_app_error('TOO_MANY_PROOFS', 'Nombre maximal de justificatifs atteint pour cette réservation.');
  end if;
  if p_storage_path is null or p_storage_path not like v_b.id::text || '/%' then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Chemin de stockage invalide.');
  end if;

  select id into v_payment from public.payments
   where booking_id = v_b.id and kind = 'payment' and status = 'declared' order by created_at desc limit 1;
  if v_payment is null then
    insert into public.payments (event_id, booking_id, kind, status, method, amount_cents, transaction_reference, payer_comment)
    values (v_b.event_id, v_b.id, 'payment', 'declared', v_b.payment_method,
            greatest(v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents), 1), v_tx, public.clean_text(p_comment, 1000))
    returning id into v_payment;
  elsif v_tx is not null then
    update public.payments set transaction_reference = v_tx where id = v_payment;
  end if;

  insert into public.payment_proofs (booking_id, payment_id, storage_path, mime_type, size_bytes, original_name)
  values (v_b.id, v_payment, p_storage_path, p_mime_type, p_size_bytes, public.clean_text(p_original_name, 160))
  returning id into v_proof;

  perform public.recompute_payment_status(v_b.id);
  perform public.enqueue_booking_email(v_b.id, 'proof_received', 'proof_received:proof:' || v_proof);
  perform public.log_audit(v_b.event_id, 'payment.proof_uploaded', 'booking', v_b.id, jsonb_build_object('proof_id', v_proof));
  return jsonb_build_object('ok', true, 'proof_id', v_proof, 'payment_status', (select payment_status from public.bookings where id = v_b.id));
end;
$$;

-- -------------------------------------------------------- Billet public -----
create or replace function public.get_ticket_by_token(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_t public.tickets;
  v_e public.events;
  v_b public.bookings;
  v_token text := regexp_replace(btrim(coalesce(p_token, '')), '^(MBNT1\.)', '');
begin
  perform public.check_rate_limit('ticket:ip:' || public.request_ip_hash(), 120, 600);
  if length(v_token) < 20 then
    perform public.raise_app_error('TICKET_NOT_FOUND', 'Billet introuvable.');
  end if;
  select * into v_t from public.tickets where qr_token = v_token;
  if not found then
    perform public.raise_app_error('TICKET_NOT_FOUND', 'Billet introuvable.');
  end if;
  select * into v_e from public.events where id = v_t.event_id;
  select * into v_b from public.bookings where id = v_t.booking_id;
  if v_b.anonymized_at is not null then
    perform public.raise_app_error('TICKET_NOT_FOUND', 'Billet introuvable.');
  end if;
  return jsonb_build_object(
    'ticket', jsonb_build_object(
      'token', case when v_t.status = 'active' then v_t.qr_token end,
      'reference', v_t.reference, 'version', v_t.version, 'status', v_t.status,
      'issued_at', v_t.issued_at, 'revoked_at', v_t.revoked_at,
      'snapshot', v_t.snapshot,
      'has_newer_version', exists (select 1 from public.tickets x where x.participant_id = v_t.participant_id and x.version > v_t.version)
    ),
    'booking', jsonb_build_object('reference', v_b.reference, 'status', v_b.status),
    'event', jsonb_build_object(
      'name', v_e.name, 'organization_name', v_e.organization_name, 'starts_at', v_e.starts_at, 'ends_at', v_e.ends_at,
      'doors_open_at', v_e.doors_open_at, 'timezone', v_e.timezone, 'venue_name', v_e.venue_name, 'address', v_e.address,
      'access_conditions', v_e.access_conditions, 'dress_code', v_e.dress_code, 'logo_url', v_e.logo_url,
      'contact_email', v_e.contact_email
    )
  );
end;
$$;

-- Renvoi du lien de suivi : réponse identique que la réservation existe ou non
-- (aucune énumération possible). Le jeton est renouvelé et envoyé par e-mail.
create or replace function public.request_tracking_link(p_reference text, p_email text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_token text;
begin
  perform public.check_rate_limit('tracklink:ip:' || public.request_ip_hash(), 5, 3600);
  select b.* into v_b from public.bookings b
    join public.participants p on p.booking_id = b.id and p.position = 1
   where b.reference = upper(btrim(coalesce(p_reference, ''))) and lower(p.email) = public.normalize_email(p_email)
     and b.anonymized_at is null;
  if found then
    perform public.check_rate_limit('tracklink:booking:' || v_b.id, 3, 3600);
    v_token := public.gen_token(24);
    update public.bookings set tracking_token = v_token where id = v_b.id;
    perform public.enqueue_booking_email(v_b.id, 'tracking_link', 'tracking_link:' || v_b.id || ':' || md5(v_token));
    perform public.log_audit(v_b.event_id, 'booking.tracking_link_requested', 'booking', v_b.id, '{}'::jsonb);
  end if;
  return jsonb_build_object('ok', true);
end;
$$;


-- ==================================================================
-- 20261209000700_admin_bookings_payments.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 007 : back-office réservations, participants,
-- paiements (validation manuelle, refus, remboursements, notes).
-- Chaque fonction vérifie la permission requise côté serveur.
-- =============================================================================

-- Profil, rôles et permissions de l'utilisateur connecté
create or replace function public.admin_me()
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_profile public.profiles;
begin
  if auth.uid() is null then
    return null;
  end if;
  select * into v_profile from public.profiles where id = auth.uid();
  if not found then
    return null;
  end if;
  update public.profiles set last_seen_at = now() where id = auth.uid()
    and (last_seen_at is null or last_seen_at < now() - interval '5 minutes');
  return jsonb_build_object(
    'id', v_profile.id, 'email', v_profile.email, 'full_name', v_profile.full_name, 'is_active', v_profile.is_active,
    'roles', (select coalesce(jsonb_agg(jsonb_build_object('code', r.code, 'name', r.name) order by r.sort_order), '[]'::jsonb)
                from public.user_roles ur join public.roles r on r.id = ur.role_id where ur.user_id = v_profile.id),
    'permissions', to_jsonb(public.current_user_permissions()),
    'events', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'slug', e.slug, 'name', e.name, 'status', e.status,
                                                            'starts_at', e.starts_at, 'is_demo', e.is_demo)
                                         order by e.created_at desc), '[]'::jsonb)
                 from public.events e where public.is_staff())
  );
end;
$$;

-- Résumé d'une réservation (ligne de tableau)
create or replace function public.booking_row(p_booking_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_build_object(
    'id', b.id, 'reference', b.reference, 'created_at', b.created_at, 'status', b.status,
    'payment_status', b.payment_status, 'payment_method', b.payment_method,
    'category_code', b.ticket_type_snapshot ->> 'category_code', 'category_label', b.ticket_type_snapshot ->> 'category_label',
    'pass_code', b.ticket_type_snapshot ->> 'code', 'pass_name', b.ticket_type_snapshot ->> 'name',
    'seats_count', b.seats_count, 'total_cents', b.total_cents,
    'amount_paid_cents', b.amount_paid_cents - b.amount_refunded_cents,
    'category_verification', b.category_verification, 'needs_attention', b.needs_attention,
    'attention_reason', b.attention_reason, 'expires_at', b.expires_at, 'source', b.source, 'is_demo', b.is_demo,
    'primary_name', p1.first_name || ' ' || p1.last_name, 'primary_email', p1.email, 'primary_phone', p1.phone,
    'institution', p1.institution,
    'rooms', (select string_agg(distinct r.code, ', ') from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
               join public.rooms r on r.id = s.room_id where sa.booking_id = b.id and sa.status <> 'released'),
    'placement', (select string_agg(s.code, ', ' order by s.code) from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                   where sa.booking_id = b.id and sa.status <> 'released'),
    'placement_status', (select case when count(*) = 0 then 'unassigned'
                                     when bool_and(sa.status = 'confirmed') then 'confirmed' else 'temporary' end
                           from public.seat_assignments sa where sa.booking_id = b.id and sa.status <> 'released'),
    'tickets_active', (select count(*) from public.tickets t where t.booking_id = b.id and t.status = 'active'),
    'pending_proofs', (select count(*) from public.payment_proofs pp where pp.booking_id = b.id and pp.status = 'pending')
  )
  from public.bookings b
  left join public.participants p1 on p1.booking_id = b.id and p1.position = 1
  where b.id = p_booking_id
$$;

-- --------------------------------------------------------- Liste filtrée ----
create or replace function public.admin_list_bookings(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := nullif(btrim(p_params ->> 'search'), '');
  v_limit int := least(greatest(coalesce((p_params ->> 'limit')::int, 25), 1), 500);
  v_offset int := greatest(coalesce((p_params ->> 'offset')::int, 0), 0);
  v_sort text := coalesce(p_params ->> 'sort', 'created_at');
  v_desc boolean := coalesce(p_params ->> 'dir', 'desc') = 'desc';
  v_total int;
  v_rows jsonb;
begin
  perform public.require_permission('bookings.read');

  with base as (
    select b.*, p1.last_name as p_last
      from public.bookings b
      left join public.participants p1 on p1.booking_id = b.id and p1.position = 1
     where b.event_id = p_event_id
       and (p_params ->> 'status' is null or b.status::text = p_params ->> 'status')
       and (p_params ->> 'payment_status' is null or b.payment_status::text = p_params ->> 'payment_status')
       and (p_params ->> 'category' is null or b.ticket_type_snapshot ->> 'category_code' = p_params ->> 'category')
       and (p_params ->> 'pass' is null or b.ticket_type_snapshot ->> 'code' = p_params ->> 'pass')
       and (p_params ->> 'method' is null or b.payment_method::text = p_params ->> 'method')
       and (p_params ->> 'verification' is null or b.category_verification::text = p_params ->> 'verification')
       and (coalesce((p_params ->> 'needs_attention')::boolean, false) = false or b.needs_attention)
       and (p_params ->> 'room_id' is null or exists (
             select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
              where sa.booking_id = b.id and sa.status <> 'released' and s.room_id = (p_params ->> 'room_id')::uuid))
       and (p_params ->> 'ids' is null or b.id = any (select (jsonb_array_elements_text(p_params -> 'ids'))::uuid))
       and (v_search is null or b.reference ilike '%' || v_search || '%' or exists (
             select 1 from public.participants p where p.booking_id = b.id and (
               (p.first_name || ' ' || p.last_name) ilike '%' || v_search || '%'
               or (p.last_name || ' ' || p.first_name) ilike '%' || v_search || '%'
               or p.email ilike '%' || v_search || '%'
               or p.institution ilike '%' || v_search || '%'
               or p.phone ilike '%' || v_search || '%')))
  ),
  counted as (select count(*)::int as n from base),
  ordered as (
    select base.id, row_number() over (
     order by
       case when not v_desc then case v_sort when 'reference' then base.reference when 'last_name' then lower(base.p_last)
                                              when 'status' then base.status::text when 'payment_status' then base.payment_status::text end end asc nulls last,
       case when v_desc then case v_sort when 'reference' then base.reference when 'last_name' then lower(base.p_last)
                                          when 'status' then base.status::text when 'payment_status' then base.payment_status::text end end desc nulls last,
       case when not v_desc and v_sort = 'total_cents' then base.total_cents end asc,
       case when v_desc and v_sort = 'total_cents' then base.total_cents end desc,
       case when not v_desc and v_sort = 'created_at' then base.created_at end asc,
       case when v_desc then base.created_at end desc,
       base.created_at asc, base.id
    ) as rn from base
  ),
  page as (select id, rn from ordered where rn > v_offset and rn <= v_offset + v_limit)
  select (select n from counted),
         coalesce((select jsonb_agg(public.booking_row(page.id) order by page.rn) from page), '[]'::jsonb)
    into v_total, v_rows;

  return jsonb_build_object('total', v_total, 'rows', v_rows);
end;
$$;

-- ------------------------------------------------------- Détail complet -----
create or replace function public.admin_get_booking(p_booking_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
begin
  perform public.require_permission('bookings.read');
  select * into v_b from public.bookings where id = p_booking_id;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  return public.booking_row(p_booking_id) || jsonb_build_object(
    'event_id', v_b.event_id,
    'ticket_type_snapshot', v_b.ticket_type_snapshot,
    'user_comment', v_b.user_comment,
    'consent_accepted_at', v_b.consent_accepted_at, 'consent_version', v_b.consent_version,
    'confirmed_at', v_b.confirmed_at, 'cancelled_at', v_b.cancelled_at, 'expired_at', v_b.expired_at,
    'cancel_reason', v_b.cancel_reason, 'anonymized_at', v_b.anonymized_at,
    'amount_refunded_cents', v_b.amount_refunded_cents,
    'participants', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', p.id, 'position', p.position, 'first_name', p.first_name, 'last_name', p.last_name,
        'email', p.email, 'phone', p.phone, 'institution', p.institution, 'campus', p.campus,
        'class_name', p.class_name, 'job_title', p.job_title, 'category_code', c.code, 'category_label', c.label,
        'assignment', case when sa.id is not null then jsonb_build_object(
            'id', sa.id, 'status', sa.status, 'locked', sa.locked, 'method', sa.method, 'seat_id', s.id,
            'seat_code', s.code, 'seat_number', s.seat_number, 'table_label', t.label, 'room_id', r.id,
            'room_code', r.code, 'room_name', r.name) end,
        'ticket', (select jsonb_build_object('id', tk.id, 'reference', tk.reference, 'status', tk.status, 'version', tk.version,
                                             'issued_at', tk.issued_at)
                     from public.tickets tk where tk.participant_id = p.id order by tk.version desc limit 1),
        'checkin', (select jsonb_build_object('id', ci.id, 'checked_in_at', ci.checked_in_at, 'method', ci.method)
                      from public.checkins ci where ci.participant_id = p.id and ci.status = 'active')
      ) order by p.position), '[]'::jsonb)
      from public.participants p
      join public.participant_categories c on c.id = p.category_id
      left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
      left join public.seats s on s.id = sa.seat_id
      left join public.room_tables t on t.id = s.table_id
      left join public.rooms r on r.id = s.room_id
      where p.booking_id = p_booking_id
    ),
    'payments', case when public.has_permission('payments.read') then (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', pay.id, 'kind', pay.kind, 'status', pay.status, 'method', pay.method, 'amount_cents', pay.amount_cents,
        'transaction_reference', pay.transaction_reference, 'payer_comment', pay.payer_comment, 'internal_note', pay.internal_note,
        'declared_at', pay.declared_at, 'validated_at', pay.validated_at,
        'validated_by_name', (select coalesce(full_name, email) from public.profiles where id = coalesce(pay.validated_by, pay.recorded_by)),
        'rejected_at', pay.rejected_at, 'rejection_reason', pay.rejection_reason
      ) order by pay.created_at), '[]'::jsonb) from public.payments pay where pay.booking_id = p_booking_id) end,
    'proofs', case when public.has_permission('payments.read') then (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', pp.id, 'payment_id', pp.payment_id, 'storage_path', pp.storage_path, 'mime_type', pp.mime_type,
        'size_bytes', pp.size_bytes, 'original_name', pp.original_name, 'status', pp.status,
        'uploaded_at', pp.uploaded_at, 'reviewed_at', pp.reviewed_at, 'review_note', pp.review_note
      ) order by pp.uploaded_at), '[]'::jsonb) from public.payment_proofs pp where pp.booking_id = p_booking_id) end,
    'notes', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'author_name', n.author_name, 'body', n.body,
                                                           'created_at', n.created_at) order by n.created_at desc), '[]'::jsonb)
                from public.booking_notes n where n.booking_id = p_booking_id),
    'emails', case when public.has_permission('communications.send') then (
      select coalesce(jsonb_agg(jsonb_build_object('id', j.id, 'template_code', j.template_code, 'to_email', j.to_email,
                                                   'status', j.status, 'attempts', j.attempts, 'sent_at', j.sent_at,
                                                   'last_error', j.last_error, 'created_at', j.created_at)
                                order by j.created_at desc), '[]'::jsonb)
        from public.email_jobs j where j.booking_id = p_booking_id) end,
    'history', case when public.has_permission('audit.read') or public.has_permission('bookings.write') then (
      select coalesce(jsonb_agg(jsonb_build_object('action', a.action, 'actor', a.actor_label, 'details', a.details,
                                                   'created_at', a.created_at) order by a.created_at desc), '[]'::jsonb)
        from (select * from public.audit_logs where entity_id = p_booking_id order by created_at desc limit 100) a) end,
    'waitlist', (select jsonb_build_object('status', w.status, 'created_at', w.created_at,
                                           'position', (select count(*) from public.waitlist w2 where w2.event_id = w.event_id
                                                          and w2.status = 'waiting' and w2.created_at <= w.created_at))
                   from public.waitlist w where w.booking_id = p_booking_id)
  );
end;
$$;

-- ------------------------------------------------------ Réservation manuelle
create or replace function public.admin_create_booking(p_event_id uuid, p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_event public.events;
  v_result jsonb;
  v_booking uuid;
  v_amount int;
begin
  perform public.require_permission('bookings.write');
  select * into v_event from public.events where id = p_event_id;
  if not found then
    perform public.raise_app_error('EVENT_NOT_FOUND', 'Événement introuvable.');
  end if;
  v_result := public.create_booking_internal(v_event, p_payload, 'admin');
  v_booking := (v_result ->> 'booking_id')::uuid;

  -- Vérification de catégorie faite par le gestionnaire lors de la saisie
  if coalesce((p_payload ->> 'category_verified')::boolean, false) then
    update public.bookings set category_verification = 'verified'
     where id = v_booking and category_verification = 'pending';
  end if;

  -- Paiement encaissé immédiatement (ex. espèces au guichet)
  if coalesce((p_payload ->> 'mark_paid')::boolean, false) and (v_result ->> 'status') = 'pending' then
    perform public.require_permission('payments.validate');
    select total_cents into v_amount from public.bookings where id = v_booking;
    if v_amount > 0 then
      insert into public.payments (event_id, booking_id, kind, status, method, amount_cents, transaction_reference,
                                   internal_note, recorded_by, validated_by, validated_at)
      values (p_event_id, v_booking, 'payment', 'validated', (p_payload ->> 'payment_method')::public.payment_method, v_amount,
              public.clean_text(p_payload ->> 'transaction_reference', 120), 'Encaissé lors de la réservation manuelle',
              auth.uid(), auth.uid(), now());
    end if;
    perform public.refresh_booking_state(v_booking);
  end if;
  return v_result || jsonb_build_object('booking', public.booking_row(v_booking));
end;
$$;

create or replace function public.admin_update_participant(p_participant_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_p public.participants;
  v_cat text;
  v_clean jsonb;
  v_name_changed boolean;
  v_new_ticket uuid;
begin
  perform public.require_any_permission(array['participants.write', 'bookings.write']);
  select * into v_p from public.participants where id = p_participant_id for update;
  if not found then
    perform public.raise_app_error('PARTICIPANT_NOT_FOUND', 'Participant introuvable.');
  end if;
  select code into v_cat from public.participant_categories where id = v_p.category_id;
  v_clean := public.validate_participant(to_jsonb(v_p) || p_data, v_p.position, v_cat);
  v_name_changed := (v_clean ->> 'first_name') <> v_p.first_name or (v_clean ->> 'last_name') <> v_p.last_name;
  update public.participants set
    first_name = v_clean ->> 'first_name', last_name = v_clean ->> 'last_name', email = v_clean ->> 'email',
    phone = case when v_p.position = 1 then v_clean ->> 'phone' else null end,
    institution = v_clean ->> 'institution', campus = v_clean ->> 'campus',
    class_name = v_clean ->> 'class_name', job_title = v_clean ->> 'job_title'
  where id = p_participant_id;
  -- Le nom figure sur le billet : nouvelle version si nécessaire
  if v_name_changed then
    v_new_ticket := public.reissue_participant_ticket(p_participant_id, 'Correction de l''identité du participant');
    if v_new_ticket is not null then
      perform public.enqueue_booking_email(v_p.booking_id, 'tickets_resend', 'tickets_resend:ticket:' || v_new_ticket, '{}'::jsonb, true);
    end if;
  end if;
  perform public.log_audit(v_p.event_id, 'participant.updated', 'booking', v_p.booking_id,
    jsonb_build_object('participant_id', p_participant_id, 'fields', (select jsonb_agg(k) from jsonb_object_keys(p_data) k),
                       'ticket_reissued', v_new_ticket is not null));
  return jsonb_build_object('ok', true, 'ticket_reissued', v_new_ticket is not null);
end;
$$;

-- Modifications administratives simples d'une réservation
create or replace function public.admin_update_booking(p_booking_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
begin
  perform public.require_permission('bookings.write');
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  if p_data ? 'payment_method' then
    update public.bookings set payment_method = (p_data ->> 'payment_method')::public.payment_method where id = p_booking_id;
  end if;
  if p_data ? 'expires_at' then
    if v_b.status <> 'pending' then
      perform public.raise_app_error('INVALID_BOOKING_STATE', 'Seule une réservation en attente possède une date d''expiration.');
    end if;
    if (p_data ->> 'expires_at')::timestamptz <= now() then
      perform public.raise_app_error('INVALID_PAYLOAD', 'La nouvelle échéance doit être dans le futur.');
    end if;
    update public.bookings set expires_at = (p_data ->> 'expires_at')::timestamptz where id = p_booking_id;
  end if;
  if p_data ? 'needs_attention' then
    update public.bookings set needs_attention = (p_data ->> 'needs_attention')::boolean,
           attention_reason = case when (p_data ->> 'needs_attention')::boolean then public.clean_text(p_data ->> 'attention_reason', 300) end
     where id = p_booking_id;
  end if;
  perform public.log_audit(v_b.event_id, 'booking.updated', 'booking', p_booking_id, p_data - 'attention_reason');
  return public.booking_row(p_booking_id);
end;
$$;

create or replace function public.admin_cancel_booking(p_booking_id uuid, p_reason text, p_notify boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_reason text := public.clean_text(p_reason, 500);
begin
  perform public.require_permission('bookings.write');
  if v_reason is null then
    perform public.raise_app_error('REASON_REQUIRED', 'Le motif d''annulation est obligatoire.');
  end if;
  if not exists (select 1 from public.bookings where id = p_booking_id) then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  perform public.close_booking(p_booking_id, 'cancelled', v_reason, coalesce(p_notify, true));
  return public.booking_row(p_booking_id);
end;
$$;

-- Réactive une réservation expirée ou annulée si des places compatibles existent
create or replace function public.admin_reactivate_booking(p_booking_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_hours int;
begin
  perform public.require_permission('bookings.write');
  select * into v_b from public.bookings where id = p_booking_id for update;
  if v_b.status not in ('expired', 'cancelled') then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Seule une réservation expirée ou annulée peut être réactivée.');
  end if;
  if v_b.anonymized_at is not null then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Réservation anonymisée : réactivation impossible.');
  end if;
  select hold_duration_hours into v_hours from public.events where id = v_b.event_id;
  update public.bookings set status = 'pending', cancelled_at = null, expired_at = null, cancel_reason = null,
         expires_at = now() + make_interval(hours => v_hours)
   where id = p_booking_id;
  if not public.allocate_booking_seats(p_booking_id) then
    perform public.raise_app_error('NO_SEATS_AVAILABLE', 'Aucun placement compatible disponible pour réactiver cette réservation.');
  end if;
  perform public.log_audit(v_b.event_id, 'booking.reactivated', 'booking', p_booking_id, jsonb_build_object('from', v_b.status));
  perform public.refresh_booking_state(p_booking_id);
  return public.booking_row(p_booking_id);
end;
$$;

-- Vérification de l'appartenance déclarée à l'administration
create or replace function public.admin_verify_category(p_booking_id uuid, p_verified boolean, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
begin
  perform public.require_any_permission(array['bookings.write', 'payments.validate']);
  select * into v_b from public.bookings where id = p_booking_id for update;
  if v_b.category_verification = 'not_required' then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Cette catégorie ne nécessite pas de vérification.');
  end if;
  update public.bookings set category_verification = case when p_verified then 'verified' else 'rejected' end::public.category_verification,
         needs_attention = case when p_verified then needs_attention else true end,
         attention_reason = case when p_verified then attention_reason
                                 else 'Appartenance à l''administration non confirmée : changer de pass ou annuler.' end
   where id = p_booking_id;
  if public.clean_text(p_note, 2000) is not null then
    insert into public.booking_notes (booking_id, author_id, author_name, body)
    values (p_booking_id, auth.uid(), public.actor_label(), 'Vérification de catégorie : ' || public.clean_text(p_note, 2000));
  end if;
  perform public.log_audit(v_b.event_id, case when p_verified then 'booking.category_verified' else 'booking.category_rejected' end,
                           'booking', p_booking_id, '{}'::jsonb);
  perform public.refresh_booking_state(p_booking_id);
  return public.booking_row(p_booking_id);
end;
$$;

-- ------------------------------------------------------------- Paiements ----
-- Enregistre un paiement reçu (complet ou partiel), validé par le gestionnaire
create or replace function public.admin_record_payment(
  p_booking_id uuid,
  p_amount_cents int,
  p_method public.payment_method,
  p_transaction_reference text default null,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_id uuid;
  v_state jsonb;
begin
  perform public.require_permission('payments.validate');
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  if v_b.status not in ('pending', 'confirmed') then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Réactivez la réservation avant d''enregistrer un paiement.');
  end if;
  if coalesce(p_amount_cents, 0) <= 0 then
    perform public.raise_app_error('INVALID_AMOUNT', 'Le montant doit être positif.');
  end if;
  if p_amount_cents > v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents) then
    perform public.raise_app_error('INVALID_AMOUNT', 'Le montant dépasse le reste à payer.');
  end if;
  insert into public.payments (event_id, booking_id, kind, status, method, amount_cents, transaction_reference, internal_note,
                               recorded_by, validated_by, validated_at)
  values (v_b.event_id, p_booking_id, 'payment', 'validated', p_method, p_amount_cents,
          public.clean_text(p_transaction_reference, 120), public.clean_text(p_note, 1000), auth.uid(), auth.uid(), now())
  returning id into v_id;
  perform public.log_audit(v_b.event_id, 'payment.recorded', 'booking', p_booking_id,
    jsonb_build_object('payment_id', v_id, 'amount_cents', p_amount_cents, 'method', p_method));
  v_state := public.refresh_booking_state(p_booking_id);
  return jsonb_build_object('payment_id', v_id, 'state', v_state, 'booking', public.booking_row(p_booking_id));
end;
$$;

-- Valide un paiement déclaré par le participant (montant ajustable)
create or replace function public.admin_validate_payment(p_payment_id uuid, p_amount_cents int default null, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_pay public.payments;
  v_b public.bookings;
  v_amount int;
  v_state jsonb;
begin
  perform public.require_permission('payments.validate');
  select * into v_pay from public.payments where id = p_payment_id for update;
  if not found or v_pay.kind <> 'payment' then
    perform public.raise_app_error('PAYMENT_NOT_FOUND', 'Paiement introuvable.');
  end if;
  if v_pay.status not in ('declared', 'correction_requested') then
    perform public.raise_app_error('INVALID_PAYMENT_STATE', 'Ce paiement a déjà été traité.');
  end if;
  select * into v_b from public.bookings where id = v_pay.booking_id for update;
  if v_b.status not in ('pending', 'confirmed') then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Réactivez la réservation avant de valider un paiement.');
  end if;
  v_amount := coalesce(p_amount_cents, v_pay.amount_cents);
  if v_amount <= 0 or v_amount > v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents) then
    perform public.raise_app_error('INVALID_AMOUNT', 'Montant validé incohérent avec le reste à payer.');
  end if;
  update public.payments set status = 'validated', amount_cents = v_amount, validated_by = auth.uid(), validated_at = now(),
         internal_note = coalesce(public.clean_text(p_note, 1000), internal_note)
   where id = p_payment_id;
  update public.payment_proofs set status = 'accepted', reviewed_by = auth.uid(), reviewed_at = now()
   where payment_id = p_payment_id and status = 'pending';
  perform public.log_audit(v_b.event_id, 'payment.validated', 'booking', v_b.id,
    jsonb_build_object('payment_id', p_payment_id, 'amount_cents', v_amount));
  v_state := public.refresh_booking_state(v_b.id);
  return jsonb_build_object('state', v_state, 'booking', public.booking_row(v_b.id));
end;
$$;

-- Refuse un paiement déclaré / demande une correction (e-mail 4)
create or replace function public.admin_reject_payment(p_payment_id uuid, p_reason text, p_request_correction boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_pay public.payments;
  v_reason text := public.clean_text(p_reason, 1000);
begin
  perform public.require_permission('payments.validate');
  if v_reason is null then
    perform public.raise_app_error('REASON_REQUIRED', 'Indiquez au participant ce qui doit être corrigé.');
  end if;
  select * into v_pay from public.payments where id = p_payment_id for update;
  if not found or v_pay.status not in ('declared', 'correction_requested') then
    perform public.raise_app_error('INVALID_PAYMENT_STATE', 'Ce paiement ne peut pas être refusé.');
  end if;
  update public.payments set status = case when p_request_correction then 'correction_requested' else 'rejected' end::public.payment_record_status,
         rejected_by = auth.uid(), rejected_at = now(), rejection_reason = v_reason
   where id = p_payment_id;
  update public.payment_proofs set status = 'rejected', reviewed_by = auth.uid(), reviewed_at = now(), review_note = v_reason
   where payment_id = p_payment_id and status = 'pending';
  perform public.recompute_payment_status(v_pay.booking_id);
  perform public.enqueue_booking_email(v_pay.booking_id, 'payment_correction', 'payment_correction:' || p_payment_id || ':' || md5(v_reason),
    jsonb_build_object('reason', v_reason));
  perform public.log_audit(v_pay.event_id, 'payment.rejected', 'booking', v_pay.booking_id,
    jsonb_build_object('payment_id', p_payment_id, 'correction_requested', p_request_correction));
  return public.booking_row(v_pay.booking_id);
end;
$$;

-- Revue d'un justificatif isolé (sans valider le paiement)
create or replace function public.admin_review_proof(p_proof_id uuid, p_accept boolean, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_proof public.payment_proofs;
  v_b public.bookings;
  v_note text := public.clean_text(p_note, 1000);
begin
  perform public.require_permission('payments.validate');
  select * into v_proof from public.payment_proofs where id = p_proof_id for update;
  if not found then
    perform public.raise_app_error('PROOF_NOT_FOUND', 'Justificatif introuvable.');
  end if;
  if not p_accept and v_note is null then
    perform public.raise_app_error('REASON_REQUIRED', 'Le motif de refus est obligatoire.');
  end if;
  select * into v_b from public.bookings where id = v_proof.booking_id;
  update public.payment_proofs set status = case when p_accept then 'accepted' else 'rejected' end::public.proof_status,
         reviewed_by = auth.uid(), reviewed_at = now(), review_note = v_note
   where id = p_proof_id;
  if not p_accept then
    perform public.enqueue_booking_email(v_b.id, 'payment_correction', 'payment_correction:proof:' || p_proof_id,
      jsonb_build_object('reason', v_note));
  end if;
  perform public.recompute_payment_status(v_b.id);
  perform public.log_audit(v_b.event_id, case when p_accept then 'payment.proof_accepted' else 'payment.proof_rejected' end,
                           'booking', v_b.id, jsonb_build_object('proof_id', p_proof_id));
  return public.booking_row(v_b.id);
end;
$$;

-- Remboursement effectué hors plateforme
create or replace function public.admin_record_refund(
  p_booking_id uuid,
  p_amount_cents int,
  p_method public.payment_method,
  p_note text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_id uuid;
begin
  perform public.require_permission('payments.refund');
  select * into v_b from public.bookings where id = p_booking_id for update;
  if coalesce(p_amount_cents, 0) <= 0 or p_amount_cents > v_b.amount_paid_cents - v_b.amount_refunded_cents then
    perform public.raise_app_error('INVALID_AMOUNT', 'Le remboursement ne peut excéder le montant encaissé.');
  end if;
  if public.clean_text(p_note, 1000) is null then
    perform public.raise_app_error('REASON_REQUIRED', 'Précisez le motif et les modalités du remboursement.');
  end if;
  insert into public.payments (event_id, booking_id, kind, status, method, amount_cents, internal_note, recorded_by, validated_by, validated_at)
  values (v_b.event_id, p_booking_id, 'refund', 'validated', p_method, p_amount_cents, public.clean_text(p_note, 1000),
          auth.uid(), auth.uid(), now())
  returning id into v_id;
  perform public.recompute_payment_status(p_booking_id);
  perform public.log_audit(v_b.event_id, 'payment.refunded', 'booking', p_booking_id,
    jsonb_build_object('payment_id', v_id, 'amount_cents', p_amount_cents));
  return public.booking_row(p_booking_id);
end;
$$;

create or replace function public.admin_add_note(p_booking_id uuid, p_body text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_body text := public.clean_text(p_body, 4000);
  v_event uuid;
begin
  perform public.require_any_permission(array['bookings.write', 'payments.validate', 'placement.write']);
  if v_body is null then
    perform public.raise_app_error('INVALID_PAYLOAD', 'La note est vide.');
  end if;
  select event_id into v_event from public.bookings where id = p_booking_id;
  insert into public.booking_notes (booking_id, author_id, author_name, body) values (p_booking_id, auth.uid(), public.actor_label(), v_body);
  perform public.log_audit(v_event, 'booking.note_added', 'booking', p_booking_id, '{}'::jsonb);
  return jsonb_build_object('ok', true);
end;
$$;

-- --------------------------------------------------- Listes Paiements -------
create or replace function public.admin_list_payments(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := nullif(btrim(p_params ->> 'search'), '');
  v_limit int := least(greatest(coalesce((p_params ->> 'limit')::int, 50), 1), 500);
  v_offset int := greatest(coalesce((p_params ->> 'offset')::int, 0), 0);
  v_result jsonb;
begin
  perform public.require_permission('payments.read');
  with base as (
    select pay.*, b.reference, b.total_cents, b.payment_status as booking_payment_status, b.status as booking_status,
           p1.first_name || ' ' || p1.last_name as primary_name, p1.email as primary_email
      from public.payments pay
      join public.bookings b on b.id = pay.booking_id
      left join public.participants p1 on p1.booking_id = b.id and p1.position = 1
     where pay.event_id = p_event_id
       and (p_params ->> 'status' is null or pay.status::text = p_params ->> 'status')
       and (p_params ->> 'kind' is null or pay.kind::text = p_params ->> 'kind')
       and (p_params ->> 'method' is null or pay.method::text = p_params ->> 'method')
       and (v_search is null or b.reference ilike '%' || v_search || '%' or pay.transaction_reference ilike '%' || v_search || '%'
            or (p1.first_name || ' ' || p1.last_name) ilike '%' || v_search || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
      'id', x.id, 'booking_id', x.booking_id, 'reference', x.reference, 'primary_name', x.primary_name,
      'primary_email', x.primary_email, 'kind', x.kind, 'status', x.status, 'method', x.method,
      'amount_cents', x.amount_cents, 'total_cents', x.total_cents, 'transaction_reference', x.transaction_reference,
      'payer_comment', x.payer_comment, 'internal_note', x.internal_note, 'declared_at', x.declared_at,
      'validated_at', x.validated_at, 'rejection_reason', x.rejection_reason,
      'booking_status', x.booking_status, 'booking_payment_status', x.booking_payment_status,
      'validated_by_name', (select coalesce(full_name, email) from public.profiles where id = coalesce(x.validated_by, x.recorded_by)),
      'proofs', (select coalesce(jsonb_agg(jsonb_build_object('id', pp.id, 'storage_path', pp.storage_path, 'mime_type', pp.mime_type,
                                                             'status', pp.status, 'uploaded_at', pp.uploaded_at, 'original_name', pp.original_name)
                                          order by pp.uploaded_at), '[]'::jsonb)
                   from public.payment_proofs pp where pp.payment_id = x.id)
    ) order by case when x.status = 'declared' then 0 else 1 end, x.declared_at desc) from (select * from base order by case when status = 'declared' then 0 else 1 end, declared_at desc limit v_limit offset v_offset) x), '[]'::jsonb),
    'summary', (select jsonb_build_object(
      'declared_count', count(*) filter (where status = 'declared'),
      'validated_cents', coalesce(sum(amount_cents) filter (where status = 'validated' and kind = 'payment'), 0),
      'refunded_cents', coalesce(sum(amount_cents) filter (where status = 'validated' and kind = 'refund'), 0))
      from public.payments where event_id = p_event_id)
  ) into v_result;
  return v_result;
end;
$$;

-- ------------------------------------------------- Liste Participants -------
create or replace function public.admin_list_participants(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := nullif(btrim(p_params ->> 'search'), '');
  v_limit int := least(greatest(coalesce((p_params ->> 'limit')::int, 50), 1), 1000);
  v_offset int := greatest(coalesce((p_params ->> 'offset')::int, 0), 0);
  v_result jsonb;
begin
  perform public.require_any_permission(array['participants.read', 'bookings.read']);
  with base as (
    select p.*, c.code as category_code, c.label as category_label, b.reference, b.status as booking_status,
           b.payment_status, b.ticket_type_snapshot ->> 'name' as pass_name,
           s.code as seat_code, s.seat_number, t.label as table_label, r.id as room_id, r.code as room_code, r.name as room_name,
           sa.status as assignment_status, sa.locked,
           (select tk.status from public.tickets tk where tk.participant_id = p.id order by tk.version desc limit 1) as ticket_status,
           (select ci.checked_in_at from public.checkins ci where ci.participant_id = p.id and ci.status = 'active') as checked_in_at
      from public.participants p
      join public.participant_categories c on c.id = p.category_id
      join public.bookings b on b.id = p.booking_id
      left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
      left join public.seats s on s.id = sa.seat_id
      left join public.room_tables t on t.id = s.table_id
      left join public.rooms r on r.id = s.room_id
     where p.event_id = p_event_id
       and (coalesce((p_params ->> 'include_inactive')::boolean, false) or b.status in ('pending', 'confirmed', 'waitlisted'))
       and (p_params ->> 'booking_status' is null or b.status::text = p_params ->> 'booking_status')
       and (p_params ->> 'category' is null or c.code = p_params ->> 'category')
       and (p_params ->> 'room_id' is null or r.id = (p_params ->> 'room_id')::uuid)
       and (p_params ->> 'placement' is null
            or (p_params ->> 'placement' = 'unassigned' and sa.id is null)
            or (p_params ->> 'placement' = 'assigned' and sa.id is not null))
       and (v_search is null or (p.first_name || ' ' || p.last_name) ilike '%' || v_search || '%'
            or (p.last_name || ' ' || p.first_name) ilike '%' || v_search || '%'
            or p.email ilike '%' || v_search || '%' or b.reference ilike '%' || v_search || '%'
            or p.institution ilike '%' || v_search || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
      'id', x.id, 'booking_id', x.booking_id, 'reference', x.reference, 'position', x.position,
      'first_name', x.first_name, 'last_name', x.last_name, 'email', x.email, 'phone', x.phone,
      'institution', x.institution, 'campus', x.campus, 'class_name', x.class_name, 'job_title', x.job_title,
      'category_code', x.category_code, 'category_label', x.category_label, 'pass_name', x.pass_name,
      'booking_status', x.booking_status, 'payment_status', x.payment_status,
      'room_id', x.room_id, 'room_code', x.room_code, 'room_name', x.room_name, 'table_label', x.table_label,
      'seat_number', x.seat_number, 'seat_code', x.seat_code, 'assignment_status', x.assignment_status, 'locked', x.locked,
      'ticket_status', x.ticket_status, 'checked_in_at', x.checked_in_at
    ) order by lower(x.last_name), lower(x.first_name)) from (select * from base order by lower(last_name), lower(first_name) limit v_limit offset v_offset) x), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$$;

-- --------------------------------------------------- Actions groupées -------
create or replace function public.admin_bulk_bookings(p_booking_ids uuid[], p_action text, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_id uuid;
  v_ok int := 0;
  v_errors jsonb := '[]'::jsonb;
  v_batch text := public.gen_code(8);
begin
  if p_booking_ids is null or array_length(p_booking_ids, 1) is null then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Aucune réservation sélectionnée.');
  end if;
  if array_length(p_booking_ids, 1) > 500 then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Sélection trop importante (500 maximum).');
  end if;
  foreach v_id in array p_booking_ids loop
    begin
      case p_action
        when 'cancel' then
          perform public.admin_cancel_booking(v_id, p_params ->> 'reason', coalesce((p_params ->> 'notify')::boolean, true));
        when 'resend_tickets' then
          perform public.admin_resend_tickets(v_id);
        when 'payment_reminder' then
          perform public.require_permission('communications.send');
          if (select status from public.bookings where id = v_id) <> 'pending' then
            perform public.raise_app_error('INVALID_BOOKING_STATE', 'Réservation non en attente de paiement.');
          end if;
          perform public.enqueue_booking_email(v_id, 'payment_reminder', 'payment_reminder:manual:' || v_batch || ':' || v_id);
        when 'verify_category' then
          perform public.admin_verify_category(v_id, true, p_params ->> 'note');
        else
          perform public.raise_app_error('INVALID_PAYLOAD', 'Action groupée inconnue.');
      end case;
      v_ok := v_ok + 1;
    exception when others then
      v_errors := v_errors || jsonb_build_object('booking_id', v_id, 'error', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('ok', v_ok, 'errors', v_errors);
end;
$$;


-- ==================================================================
-- 20261209000800_admin_placement_rooms.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 008 : salles, éditeur de plans et placement
-- manuel (déplacement, échange, couple, attribution, libération, blocage,
-- verrouillage), placement automatique et réorganisation prévisualisée.
-- =============================================================================

-- --------------------------------------------------------------- Lecture ----
create or replace function public.admin_list_rooms(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  if not public.is_staff() then
    perform public.raise_app_error('PERMISSION_DENIED', 'Accès réservé à l''équipe.', '42501');
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id, 'code', r.code, 'name', r.name, 'capacity', r.capacity, 'fill_order', r.fill_order,
      'is_active', r.is_active, 'admin_priority_seats', r.admin_priority_seats, 'adjacency_distance', r.adjacency_distance,
      'plan_width', r.plan_width, 'plan_height', r.plan_height, 'layout_validated', r.layout_validated, 'notes', r.notes,
      'stats', (select jsonb_build_object(
          'seats', count(*),
          'usable', count(*) filter (where s.state = 'active'),
          'blocked', count(*) filter (where s.state = 'blocked'),
          'disabled', count(*) filter (where s.state = 'disabled'),
          'admin_zone', count(*) filter (where s.zone = 'admin' and s.state = 'active'),
          'reserved_zone', count(*) filter (where s.zone = 'reserved' and s.state = 'active'),
          'temporary', count(*) filter (where sa.status = 'temporary'),
          'confirmed', count(*) filter (where sa.status = 'confirmed'),
          'staff', count(*) filter (where sa.id is not null and pc.code = 'staff'),
          'present', count(*) filter (where ci.id is not null),
          'free', count(*) filter (where s.state = 'active' and sa.id is null and s.zone <> 'reserved' and not t.is_blocked))
        from public.seats s
        join public.room_tables t on t.id = s.table_id
        left join public.seat_assignments sa on sa.seat_id = s.id and sa.status <> 'released'
        left join public.bookings b on b.id = sa.booking_id
        left join public.participant_categories pc on pc.id = b.category_id
        left join public.checkins ci on ci.participant_id = sa.participant_id and ci.status = 'active'
        where s.room_id = r.id)
    ) order by r.fill_order, r.code), '[]'::jsonb)
    from public.rooms r where r.event_id = p_event_id
  );
end;
$$;

-- Plan complet d'une salle avec l'état de chaque siège
create or replace function public.admin_room_plan(p_room_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_room public.rooms;
  v_with_people boolean;
begin
  perform public.require_any_permission(array['placement.read', 'rooms.manage']);
  v_with_people := public.has_any_permission(array['placement.read', 'participants.read', 'bookings.read']);
  select * into v_room from public.rooms where id = p_room_id;
  if not found then
    perform public.raise_app_error('ROOM_NOT_FOUND', 'Salle introuvable.');
  end if;
  return jsonb_build_object(
    'room', to_jsonb(v_room),
    'layout', (select jsonb_build_object('version', l.version, 'elements', l.elements, 'created_at', l.created_at, 'comment', l.comment)
                 from public.room_layouts l where l.room_id = p_room_id and l.is_current),
    'versions', (select coalesce(jsonb_agg(jsonb_build_object('version', l.version, 'created_at', l.created_at, 'comment', l.comment,
                                                              'is_current', l.is_current) order by l.version desc), '[]'::jsonb)
                   from public.room_layouts l where l.room_id = p_room_id),
    'tables', (select coalesce(jsonb_agg(to_jsonb(t) order by t.sort_order, t.label), '[]'::jsonb)
                 from public.room_tables t where t.room_id = p_room_id),
    'seats', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'code', s.code, 'table_id', s.table_id, 'seat_number', s.seat_number, 'x', s.x, 'y', s.y,
        'zone', s.zone, 'state', s.state, 'is_accessible', s.is_accessible, 'block_reason', s.block_reason,
        'front_distance', s.front_distance,
        'occupant', case when sa.id is not null then jsonb_build_object(
          'assignment_id', sa.id, 'participant_id', p.id, 'booking_id', b.id, 'position', p.position,
          'name', case when v_with_people then p.first_name || ' ' || p.last_name else 'Participant' end,
          'category_code', pc.code, 'category_label', pc.label,
          'reference', b.reference, 'pass_name', b.ticket_type_snapshot ->> 'name', 'pass_code', b.ticket_type_snapshot ->> 'code',
          'booking_status', b.status, 'payment_status', b.payment_status,
          'assignment_status', sa.status, 'locked', sa.locked, 'method', sa.method,
          'ticket_status', (select tk.status from public.tickets tk where tk.participant_id = p.id order by tk.version desc limit 1),
          'present', exists (select 1 from public.checkins ci where ci.participant_id = p.id and ci.status = 'active'),
          'partner_seat_id', (select sa2.seat_id from public.seat_assignments sa2 where sa2.booking_id = b.id
                               and sa2.participant_id <> p.id and sa2.status <> 'released')
        ) end
      ) order by s.code), '[]'::jsonb)
      from public.seats s
      left join public.seat_assignments sa on sa.seat_id = s.id and sa.status <> 'released'
      left join public.participants p on p.id = sa.participant_id
      left join public.bookings b on b.id = sa.booking_id
      left join public.participant_categories pc on pc.id = b.category_id
      where s.room_id = p_room_id),
    'adjacencies', (select coalesce(jsonb_agg(jsonb_build_array(a.seat_a, a.seat_b)), '[]'::jsonb)
                      from public.seat_adjacencies a where a.room_id = p_room_id)
  );
end;
$$;

-- ---------------------------------------------------- Gestion des salles ----
create or replace function public.admin_upsert_room(p_event_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_id uuid := nullif(p_data ->> 'id', '')::uuid;
  v_room public.rooms;
  v_code text := upper(btrim(coalesce(p_data ->> 'code', '')));
begin
  perform public.require_permission('rooms.manage');
  perform public.lock_event_placement(p_event_id);
  if v_id is null then
    insert into public.rooms (event_id, code, name, capacity, fill_order, is_active, admin_priority_seats, adjacency_distance,
                              plan_width, plan_height, notes)
    values (p_event_id, v_code, coalesce(public.clean_text(p_data ->> 'name', 80), 'Salle ' || v_code),
            (p_data ->> 'capacity')::int, coalesce((p_data ->> 'fill_order')::int, 1), coalesce((p_data ->> 'is_active')::boolean, true),
            coalesce((p_data ->> 'admin_priority_seats')::int, 0), coalesce((p_data ->> 'adjacency_distance')::numeric, 70),
            coalesce((p_data ->> 'plan_width')::int, 1200), coalesce((p_data ->> 'plan_height')::int, 800),
            public.clean_text(p_data ->> 'notes', 2000))
    returning * into v_room;
    perform public.log_audit(p_event_id, 'room.created', 'room', v_room.id, jsonb_build_object('code', v_code));
    return to_jsonb(v_room);
  end if;

  select * into v_room from public.rooms where id = v_id and event_id = p_event_id for update;
  if not found then
    perform public.raise_app_error('ROOM_NOT_FOUND', 'Salle introuvable.');
  end if;
  if p_data ? 'code' and v_code <> v_room.code and exists (select 1 from public.seats where room_id = v_id) then
    perform public.raise_app_error('ROOM_CODE_LOCKED', 'Le code d''une salle disposant déjà de sièges ne peut pas être modifié (identifiants des places).');
  end if;
  if p_data ? 'is_active' and not (p_data ->> 'is_active')::boolean and exists (
       select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
        where s.room_id = v_id and sa.status <> 'released') then
    perform public.raise_app_error('ROOM_OCCUPIED', 'Des participants sont placés dans cette salle : déplacez-les avant de la désactiver.');
  end if;
  update public.rooms set
    code = case when p_data ? 'code' then v_code else code end,
    name = coalesce(public.clean_text(p_data ->> 'name', 80), name),
    capacity = coalesce((p_data ->> 'capacity')::int, capacity),
    fill_order = coalesce((p_data ->> 'fill_order')::int, fill_order),
    is_active = coalesce((p_data ->> 'is_active')::boolean, is_active),
    admin_priority_seats = coalesce((p_data ->> 'admin_priority_seats')::int, admin_priority_seats),
    adjacency_distance = coalesce((p_data ->> 'adjacency_distance')::numeric, adjacency_distance),
    plan_width = coalesce((p_data ->> 'plan_width')::int, plan_width),
    plan_height = coalesce((p_data ->> 'plan_height')::int, plan_height),
    notes = case when p_data ? 'notes' then public.clean_text(p_data ->> 'notes', 2000) else notes end,
    layout_validated = coalesce((p_data ->> 'layout_validated')::boolean, layout_validated)
  where id = v_id
  returning * into v_room;
  if p_data ? 'adjacency_distance' then
    perform public.rebuild_room_geometry(v_id);
  end if;
  perform public.log_audit(p_event_id, 'room.updated', 'room', v_id, p_data - 'notes');
  return to_jsonb(v_room);
end;
$$;

-- Enregistre un plan issu de l'éditeur (tables, sièges, éléments graphiques)
-- et en conserve une version. Refuse toute opération qui supprimerait ou
-- bloquerait une place occupée, ou dépasserait la capacité.
create or replace function public.admin_save_room_layout(p_room_id uuid, p_layout jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_room public.rooms;
  v_t jsonb;
  v_s jsonb;
  v_table_id uuid;
  v_label text;
  v_kept_tables uuid[] := '{}';
  v_seat public.seats;
  v_code text;
  v_state public.seat_state;
  v_version int;
  v_count int;
  v_labels text[] := '{}';
  v_orig_labels jsonb;
begin
  perform public.require_permission('rooms.manage');
  select * into v_room from public.rooms where id = p_room_id for update;
  if not found then
    perform public.raise_app_error('ROOM_NOT_FOUND', 'Salle introuvable.');
  end if;
  perform public.lock_event_placement(v_room.event_id);
  -- Libellés avant modification (détection des renommages de tables billetées)
  select coalesce(jsonb_object_agg(id::text, label), '{}'::jsonb) into v_orig_labels
    from public.room_tables where room_id = p_room_id;

  if jsonb_typeof(p_layout -> 'tables') <> 'array' then
    perform public.raise_app_error('INVALID_LAYOUT', 'Plan invalide : liste des tables manquante.');
  end if;

  select count(*) into v_count
    from jsonb_array_elements(p_layout -> 'tables') t, jsonb_array_elements(t -> 'seats') s
   where coalesce(s ->> 'state', 'active') <> 'disabled';
  if v_count > v_room.capacity then
    perform public.raise_app_error('ROOM_CAPACITY_EXCEEDED',
      format('Le plan comporte %s places utilisables pour une capacité de %s.', v_count, v_room.capacity));
  end if;

  update public.rooms set
    plan_width = coalesce((p_layout ->> 'plan_width')::int, plan_width),
    plan_height = coalesce((p_layout ->> 'plan_height')::int, plan_height),
    front_x = coalesce((p_layout -> 'front' ->> 'x')::numeric, front_x),
    front_y = coalesce((p_layout -> 'front' ->> 'y')::numeric, front_y),
    layout_validated = coalesce((p_layout ->> 'validated')::boolean, false)
  where id = p_room_id;

  for v_t in select * from jsonb_array_elements(p_layout -> 'tables') loop
    v_label := upper(btrim(v_t ->> 'label'));
    if v_label = any (v_labels) then
      perform public.raise_app_error('INVALID_LAYOUT', format('Le libellé de table %s est utilisé plusieurs fois.', v_label));
    end if;
    v_labels := v_labels || v_label;
    if jsonb_array_length(coalesce(v_t -> 'seats', '[]'::jsonb)) <> (v_t ->> 'seat_count')::int then
      perform public.raise_app_error('INVALID_LAYOUT', format('Table %s : nombre de sièges incohérent.', v_label));
    end if;

    v_table_id := null;
    if nullif(v_t ->> 'id', '') is not null then
      select id into v_table_id from public.room_tables where id = (v_t ->> 'id')::uuid and room_id = p_room_id;
    end if;
    -- Libellé (et codes de sièges) temporairement libérés pour éviter les
    -- collisions lors d'un renommage croisé de tables
    with freed as (
      update public.room_tables set label = 'Z' || upper(substr(md5(id::text), 1, 5))
       where room_id = p_room_id and (id = v_table_id or (label = v_label and id is distinct from v_table_id))
      returning id, label)
    update public.seats s set code = v_room.code || '-' || f.label || '-P' || lpad(s.seat_number::text, 2, '0')
      from freed f where s.table_id = f.id;

    if v_table_id is null then
      insert into public.room_tables (room_id, label, kind, x, y, width, height, rotation, seat_count, zone, is_blocked, sort_order)
      values (p_room_id, v_label, v_t ->> 'kind', (v_t ->> 'x')::numeric, (v_t ->> 'y')::numeric,
              (v_t ->> 'width')::numeric, (v_t ->> 'height')::numeric, coalesce((v_t ->> 'rotation')::numeric, 0),
              (v_t ->> 'seat_count')::int, coalesce(v_t ->> 'zone', 'general')::public.seat_zone,
              coalesce((v_t ->> 'is_blocked')::boolean, false), coalesce((v_t ->> 'sort_order')::int, 0))
      returning id into v_table_id;
    else
      update public.room_tables set label = v_label, kind = v_t ->> 'kind', x = (v_t ->> 'x')::numeric, y = (v_t ->> 'y')::numeric,
             width = (v_t ->> 'width')::numeric, height = (v_t ->> 'height')::numeric,
             rotation = coalesce((v_t ->> 'rotation')::numeric, 0), seat_count = (v_t ->> 'seat_count')::int,
             zone = coalesce(v_t ->> 'zone', 'general')::public.seat_zone,
             is_blocked = coalesce((v_t ->> 'is_blocked')::boolean, false), sort_order = coalesce((v_t ->> 'sort_order')::int, 0)
       where id = v_table_id;
    end if;
    v_kept_tables := v_kept_tables || v_table_id;

    -- Sièges retirés de la table : uniquement s'ils sont libres
    if exists (select 1 from public.seats s join public.seat_assignments sa on sa.seat_id = s.id and sa.status <> 'released'
                where s.table_id = v_table_id and s.seat_number > (v_t ->> 'seat_count')::int) then
      perform public.raise_app_error('SEAT_OCCUPIED', format('Table %s : impossible de retirer des sièges occupés.', v_label));
    end if;
    delete from public.seats where table_id = v_table_id and seat_number > (v_t ->> 'seat_count')::int;

    for v_s in select * from jsonb_array_elements(v_t -> 'seats') loop
      v_code := v_room.code || '-' || v_label || '-P' || lpad((v_s ->> 'seat_number')::int::text, 2, '0');
      v_state := coalesce(v_s ->> 'state', 'active')::public.seat_state;
      select * into v_seat from public.seats where table_id = v_table_id and seat_number = (v_s ->> 'seat_number')::int;
      if v_seat.id is null then
        insert into public.seats (event_id, room_id, table_id, seat_number, code, x, y, zone, state, is_accessible)
        values (v_room.event_id, p_room_id, v_table_id, (v_s ->> 'seat_number')::int, v_code,
                (v_s ->> 'x')::numeric, (v_s ->> 'y')::numeric,
                coalesce(v_s ->> 'zone', v_t ->> 'zone', 'general')::public.seat_zone, v_state,
                coalesce((v_s ->> 'is_accessible')::boolean, false));
      else
        if exists (select 1 from public.seat_assignments sa where sa.seat_id = v_seat.id and sa.status <> 'released') then
          if v_state <> 'active' then
            perform public.raise_app_error('SEAT_OCCUPIED', format('Le siège %s est occupé : il ne peut pas être bloqué ou désactivé.', v_seat.code));
          end if;
          if v_label is distinct from (v_orig_labels ->> v_table_id::text) and exists (
               select 1 from public.seat_assignments sa join public.tickets tk on tk.participant_id = sa.participant_id and tk.status = 'active'
                where sa.seat_id = v_seat.id and sa.status <> 'released') then
            perform public.raise_app_error('TICKETED_SEAT_RENAMED',
              format('La table %s porte des sièges figurant sur des billets émis : renommer la table est impossible.', v_orig_labels ->> v_table_id::text));
          end if;
        end if;
        update public.seats set code = v_code, x = (v_s ->> 'x')::numeric, y = (v_s ->> 'y')::numeric,
               zone = coalesce(v_s ->> 'zone', v_t ->> 'zone', 'general')::public.seat_zone,
               state = v_state, is_accessible = coalesce((v_s ->> 'is_accessible')::boolean, false)
         where id = v_seat.id;
      end if;
      v_seat := null;
    end loop;
  end loop;

  -- Tables supprimées du plan
  if exists (select 1 from public.room_tables t join public.seats s on s.table_id = t.id
               join public.seat_assignments sa on sa.seat_id = s.id and sa.status <> 'released'
              where t.room_id = p_room_id and not (t.id = any (v_kept_tables))) then
    perform public.raise_app_error('TABLE_OCCUPIED', 'Une table supprimée comporte des participants placés : déplacez-les d''abord.');
  end if;
  delete from public.room_tables where room_id = p_room_id and not (id = any (v_kept_tables));

  perform public.rebuild_room_geometry(p_room_id);

  select coalesce(max(version), 0) + 1 into v_version from public.room_layouts where room_id = p_room_id;
  update public.room_layouts set is_current = false where room_id = p_room_id and is_current;
  insert into public.room_layouts (room_id, version, elements, snapshot, comment, is_current, created_by)
  values (p_room_id, v_version, coalesce(p_layout -> 'elements', '[]'::jsonb),
          jsonb_build_object('tables', (select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) from public.room_tables t where t.room_id = p_room_id),
                             'seats', (select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'x', s.x, 'y', s.y, 'zone', s.zone,
                                                                                    'state', s.state, 'is_accessible', s.is_accessible)), '[]'::jsonb)
                                         from public.seats s where s.room_id = p_room_id),
                             'front', jsonb_build_object('x', (select front_x from public.rooms where id = p_room_id),
                                                         'y', (select front_y from public.rooms where id = p_room_id))),
          public.clean_text(p_layout ->> 'comment', 300), true, auth.uid());

  perform public.log_audit(v_room.event_id, 'room.layout_saved', 'room', p_room_id,
    jsonb_build_object('version', v_version, 'tables', jsonb_array_length(p_layout -> 'tables'), 'usable_seats', v_count));
  return jsonb_build_object('version', v_version, 'usable_seats', v_count);
end;
$$;

-- Définit les places prioritaires « Administration » : les N places les plus
-- proches de l'avant (tables entières en priorité).
create or replace function public.apply_admin_quota(p_room_id uuid, p_count int)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_room public.rooms;
  v_marked int := 0;
  v_table record;
  v_seat record;
begin
  select * into v_room from public.rooms where id = p_room_id for update;
  if p_count < 0 or p_count > v_room.capacity then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Quota de places prioritaires invalide.');
  end if;
  perform public.lock_event_placement(v_room.event_id);
  update public.seats set zone = 'general' where room_id = p_room_id and zone = 'admin';
  update public.room_tables set zone = 'general' where room_id = p_room_id and zone = 'admin';

  for v_table in
    select t.id, count(s.id) as n, avg(s.front_distance) as d
      from public.room_tables t join public.seats s on s.table_id = t.id and s.state = 'active' and s.zone = 'general'
     where t.room_id = p_room_id and t.zone = 'general' and not t.is_blocked
     group by t.id order by avg(s.front_distance), t.label
  loop
    exit when v_marked >= p_count;
    if v_marked + v_table.n <= p_count then
      update public.room_tables set zone = 'admin' where id = v_table.id;
      update public.seats set zone = 'admin' where table_id = v_table.id and state = 'active' and zone = 'general';
      v_marked := v_marked + v_table.n;
    else
      for v_seat in
        select s.id from public.seats s where s.table_id = v_table.id and s.state = 'active' and s.zone = 'general'
         order by s.front_distance, s.seat_number limit p_count - v_marked
      loop
        update public.seats set zone = 'admin' where id = v_seat.id;
        v_marked := v_marked + 1;
      end loop;
    end if;
  end loop;

  update public.rooms set admin_priority_seats = v_marked where id = p_room_id;
  perform public.log_audit(v_room.event_id, 'room.admin_quota_applied', 'room', p_room_id, jsonb_build_object('requested', p_count, 'marked', v_marked));
  return jsonb_build_object('marked', v_marked);
end;
$$;

create or replace function public.admin_apply_admin_quota(p_room_id uuid, p_count int)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('rooms.manage');
  return public.apply_admin_quota(p_room_id, p_count);
end;
$$;

-- Génère un plan type provisoire (tables rondes ou rangées) — à valider.
create or replace function public.generate_room_template(
  p_room_id uuid,
  p_kind text,
  p_units int,
  p_seats_per_unit int,
  p_columns int default 5
)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_room public.rooms;
  v_table_id uuid;
  v_i int;
  v_j int;
  v_cx numeric;
  v_cy numeric;
  v_w numeric;
  v_h numeric;
  v_r numeric;
  v_angle numeric;
  v_col int;
  v_row int;
  v_rows int;
  v_spacing_x numeric;
  v_spacing_y numeric;
begin
  select * into v_room from public.rooms where id = p_room_id;
  if exists (select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
              where s.room_id = p_room_id and sa.status <> 'released') then
    perform public.raise_app_error('ROOM_OCCUPIED', 'La salle contient des participants placés.');
  end if;
  if p_units * p_seats_per_unit > v_room.capacity then
    perform public.raise_app_error('ROOM_CAPACITY_EXCEEDED', 'Le modèle dépasse la capacité de la salle.');
  end if;
  delete from public.room_tables where room_id = p_room_id;
  v_rows := ceil(p_units::numeric / p_columns);
  v_spacing_x := v_room.plan_width::numeric / p_columns;
  v_spacing_y := (v_room.plan_height - 220)::numeric / greatest(v_rows, 1);

  for v_i in 0 .. p_units - 1 loop
    v_col := v_i % p_columns;
    v_row := v_i / p_columns;
    v_cx := round(v_spacing_x * (v_col + 0.5));
    v_cy := round(200 + v_spacing_y * (v_row + 0.5));
    if p_kind = 'round' then
      v_w := case when p_seats_per_unit <= 6 then 90 else 120 end;
      v_h := v_w;
    else
      v_w := least(p_seats_per_unit * 46, v_room.plan_width - 80);
      v_h := 20;
      v_cx := round(v_room.plan_width / 2.0);
      v_cy := round(200 + v_i * 70);
    end if;
    insert into public.room_tables (room_id, label, kind, x, y, width, height, rotation, seat_count, sort_order)
    values (p_room_id, case when p_kind = 'round' then 'T' else 'R' end || lpad((v_i + 1)::text, 2, '0'),
            p_kind, v_cx, v_cy, v_w, v_h, 0, p_seats_per_unit, v_i)
    returning id into v_table_id;
    for v_j in 0 .. p_seats_per_unit - 1 loop
      if p_kind = 'round' then
        v_r := v_w / 2 + 22;
        v_angle := 2 * pi() * v_j / p_seats_per_unit - pi() / 2;
        insert into public.seats (event_id, room_id, table_id, seat_number, code, x, y)
        values (v_room.event_id, p_room_id, v_table_id, v_j + 1,
                v_room.code || '-T' || lpad((v_i + 1)::text, 2, '0') || '-P' || lpad((v_j + 1)::text, 2, '0'),
                round((v_cx + v_r * cos(v_angle))::numeric, 2), round((v_cy + v_r * sin(v_angle))::numeric, 2));
      else
        insert into public.seats (event_id, room_id, table_id, seat_number, code, x, y)
        values (v_room.event_id, p_room_id, v_table_id, v_j + 1,
                v_room.code || '-R' || lpad((v_i + 1)::text, 2, '0') || '-P' || lpad((v_j + 1)::text, 2, '0'),
                round((v_cx - v_w / 2 + v_w * (v_j + 0.5) / p_seats_per_unit)::numeric, 2), v_cy);
      end if;
    end loop;
  end loop;

  update public.rooms set front_x = round(plan_width / 2.0), front_y = 60, layout_validated = false where id = p_room_id;
  perform public.rebuild_room_geometry(p_room_id);
  update public.room_layouts set is_current = false where room_id = p_room_id and is_current;
  insert into public.room_layouts (room_id, version, elements, snapshot, comment, is_current, created_by)
  values (p_room_id, coalesce((select max(version) from public.room_layouts where room_id = p_room_id), 0) + 1,
          jsonb_build_array(
            jsonb_build_object('id', 'stage', 'type', 'stage', 'x', round(v_room.plan_width / 2.0), 'y', 60,
                               'width', least(500, v_room.plan_width - 100), 'height', 70, 'rotation', 0, 'label', 'Scène'),
            jsonb_build_object('id', 'entrance', 'type', 'entrance', 'x', round(v_room.plan_width / 2.0), 'y', v_room.plan_height - 25,
                               'width', 140, 'height', 30, 'rotation', 0, 'label', 'Entrée')),
          '{}'::jsonb, 'Plan type provisoire généré automatiquement — à valider', true, auth.uid());
end;
$$;

create or replace function public.admin_generate_room_template(p_room_id uuid, p_kind text, p_units int, p_seats_per_unit int, p_columns int default 5)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_event uuid;
begin
  perform public.require_permission('rooms.manage');
  if p_kind not in ('round', 'row') or p_units not between 1 and 60 or p_seats_per_unit not between 1 and 40 or p_columns not between 1 and 12 then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Paramètres du modèle invalides.');
  end if;
  select event_id into v_event from public.rooms where id = p_room_id;
  perform public.lock_event_placement(v_event);
  perform public.generate_room_template(p_room_id, p_kind, p_units, p_seats_per_unit, p_columns);
  perform public.log_audit(v_event, 'room.template_generated', 'room', p_room_id,
    jsonb_build_object('kind', p_kind, 'units', p_units, 'seats_per_unit', p_seats_per_unit));
  return public.admin_room_plan(p_room_id);
end;
$$;

-- ------------------------------------------------- Placement manuel ---------
-- Contexte d'un participant : réservation, partenaire, siège actuel
create or replace function public.participant_context(p_participant_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_build_object(
    'participant_id', p.id, 'booking_id', b.id, 'event_id', b.event_id, 'booking_status', b.status,
    'seats_count', b.seats_count,
    'assignment_id', sa.id, 'seat_id', sa.seat_id, 'assignment_status', sa.status, 'locked', sa.locked,
    'partner_id', (select p2.id from public.participants p2 where p2.booking_id = b.id and p2.id <> p.id),
    'partner_seat_id', (select sa2.seat_id from public.seat_assignments sa2 where sa2.booking_id = b.id
                          and sa2.participant_id <> p.id and sa2.status <> 'released'),
    'has_active_ticket', exists (select 1 from public.tickets tk where tk.participant_id = p.id and tk.status = 'active')
  )
  from public.participants p
  join public.bookings b on b.id = p.booking_id
  left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
  where p.id = p_participant_id
$$;

-- Siège libre et utilisable pour une attribution manuelle ?
create or replace function public.assert_seat_free(p_seat_id uuid, p_event_id uuid, p_allowed_participants uuid[] default '{}')
returns void
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_seat record;
begin
  select s.*, r.is_active as room_active into v_seat from public.seats s join public.rooms r on r.id = s.room_id where s.id = p_seat_id;
  if not found or v_seat.event_id <> p_event_id then
    perform public.raise_app_error('SEAT_NOT_FOUND', 'Siège introuvable.');
  end if;
  if v_seat.state <> 'active' or not v_seat.room_active then
    perform public.raise_app_error('SEAT_UNAVAILABLE', format('Le siège %s est bloqué, désactivé ou dans une salle inactive.', v_seat.code));
  end if;
  if exists (select 1 from public.seat_assignments sa where sa.seat_id = p_seat_id and sa.status <> 'released'
               and not (sa.participant_id = any (coalesce(p_allowed_participants, '{}')))) then
    perform public.raise_app_error('SEAT_OCCUPIED', format('Le siège %s est déjà attribué.', v_seat.code));
  end if;
end;
$$;

-- Place (ou déplace) un participant sur un siège ; réémet le billet si besoin.
-- Retourne l'identifiant du nouveau billet éventuel.
create or replace function public.place_participant(
  p_participant_id uuid,
  p_seat_id uuid,
  p_method text,
  p_locked boolean,
  p_reason text
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_ctx jsonb := public.participant_context(p_participant_id);
  v_status public.assignment_status;
begin
  if (v_ctx ->> 'seat_id')::uuid = p_seat_id then
    update public.seat_assignments set locked = p_locked where id = (v_ctx ->> 'assignment_id')::uuid;
    return null;
  end if;
  v_status := case when v_ctx ->> 'booking_status' = 'confirmed' then 'confirmed' else 'temporary' end;
  update public.seat_assignments set status = 'released', released_at = now(), release_reason = p_reason
   where participant_id = p_participant_id and status <> 'released';
  insert into public.seat_assignments (event_id, seat_id, participant_id, booking_id, status, locked, method, assigned_by, confirmed_at)
  values ((v_ctx ->> 'event_id')::uuid, p_seat_id, p_participant_id, (v_ctx ->> 'booking_id')::uuid, v_status, p_locked,
          p_method, auth.uid(), case when v_status = 'confirmed' then now() end);
  if (v_ctx ->> 'has_active_ticket')::boolean then
    return public.reissue_participant_ticket(p_participant_id, p_reason);
  end if;
  return null;
end;
$$;

-- Notification et suivi après une modification de placement
create or replace function public.after_manual_placement(p_booking_id uuid, p_new_tickets uuid[], p_notify boolean)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
begin
  select * into v_b from public.bookings where id = p_booking_id;
  -- Réservation en liste d'attente entièrement placée : elle passe en attente de paiement
  if v_b.status = 'waitlisted' and not exists (
      select 1 from public.participants p where p.booking_id = p_booking_id
         and not exists (select 1 from public.seat_assignments sa where sa.participant_id = p.id and sa.status <> 'released')) then
    update public.bookings set status = 'pending',
           expires_at = now() + make_interval(hours => (select hold_duration_hours from public.events where id = v_b.event_id))
     where id = p_booking_id;
    update public.waitlist set status = 'offered', offered_at = now() where booking_id = p_booking_id;
    perform public.enqueue_booking_email(p_booking_id, 'waitlist_offer', 'waitlist_offer:' || p_booking_id);
  end if;
  if v_b.status = 'confirmed' then
    perform public.issue_tickets_for_booking(p_booking_id);
    update public.bookings set needs_attention = false, attention_reason = null
     where id = p_booking_id and attention_reason like 'Placement%';
  end if;
  if p_notify and coalesce(array_length(p_new_tickets, 1), 0) > 0 then
    perform public.enqueue_booking_email(p_booking_id, 'placement_changed',
      'placement_changed:' || array_to_string(array(select unnest(p_new_tickets)::text order by 1), ','), '{}'::jsonb, true);
  end if;
end;
$$;

create or replace function public.admin_move_participant(p_participant_id uuid, p_target_seat_id uuid, p_options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_ctx jsonb;
  v_force boolean := coalesce((p_options ->> 'force')::boolean, false);
  v_ticket uuid;
  v_event uuid;
begin
  perform public.require_permission('placement.write');
  select event_id into v_event from public.participants where id = p_participant_id;
  if v_event is null then
    perform public.raise_app_error('PARTICIPANT_NOT_FOUND', 'Participant introuvable.');
  end if;
  perform public.lock_event_placement(v_event);
  v_ctx := public.participant_context(p_participant_id);
  if v_ctx ->> 'booking_status' not in ('pending', 'confirmed', 'waitlisted') then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Réservation annulée ou expirée : placement impossible.');
  end if;
  perform public.assert_seat_free(p_target_seat_id, v_event, array[p_participant_id]);
  if not v_force and v_ctx ->> 'partner_seat_id' is not null
     and not public.seats_are_adjacent((v_ctx ->> 'partner_seat_id')::uuid, p_target_seat_id) then
    perform public.raise_app_error('COUPLE_WOULD_BE_SEPARATED',
      'Ce siège n''est pas adjacent à celui du partenaire : déplacez le couple ensemble ou confirmez explicitement la séparation.');
  end if;
  v_ticket := public.place_participant(p_participant_id, p_target_seat_id, 'manual',
                                       coalesce((p_options ->> 'lock')::boolean, true), 'Déplacement manuel');
  perform public.after_manual_placement((v_ctx ->> 'booking_id')::uuid, array_remove(array[v_ticket], null),
                                        coalesce((p_options ->> 'notify')::boolean, true));
  perform public.log_audit(v_event, 'placement.moved', 'booking', (v_ctx ->> 'booking_id')::uuid,
    jsonb_build_object('participant_id', p_participant_id, 'from_seat', v_ctx ->> 'seat_id', 'to_seat', p_target_seat_id,
                       'forced', v_force, 'ticket_reissued', v_ticket is not null));
  return jsonb_build_object('ok', true, 'ticket_reissued', v_ticket is not null);
end;
$$;

-- Attribution manuelle d'un participant non placé
create or replace function public.admin_assign_participant(p_participant_id uuid, p_seat_id uuid, p_options jsonb default '{}'::jsonb)
returns jsonb
language sql
security definer
set search_path = public, extensions
as $$
  select public.admin_move_participant(p_participant_id, p_seat_id, p_options)
$$;

-- Échange de deux sièges (l'un des deux peut être libre)
create or replace function public.admin_swap_seats(p_seat_a uuid, p_seat_b uuid, p_options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_event uuid;
  v_pa uuid;
  v_pb uuid;
  v_ctx_a jsonb;
  v_ctx_b jsonb;
  v_force boolean := coalesce((p_options ->> 'force')::boolean, false);
  v_notify boolean := coalesce((p_options ->> 'notify')::boolean, true);
  v_ta uuid;
  v_tb uuid;
begin
  perform public.require_permission('placement.write');
  select event_id into v_event from public.seats where id = p_seat_a;
  if v_event is null or v_event <> (select event_id from public.seats where id = p_seat_b) then
    perform public.raise_app_error('SEAT_NOT_FOUND', 'Sièges introuvables.');
  end if;
  perform public.lock_event_placement(v_event);
  select participant_id into v_pa from public.seat_assignments where seat_id = p_seat_a and status <> 'released';
  select participant_id into v_pb from public.seat_assignments where seat_id = p_seat_b and status <> 'released';
  if v_pa is null and v_pb is null then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Les deux sièges sont libres : rien à échanger.');
  end if;
  if v_pa is null or v_pb is null then
    return public.admin_move_participant(coalesce(v_pa, v_pb), case when v_pa is null then p_seat_a else p_seat_b end, p_options);
  end if;
  perform public.assert_seat_free(p_seat_a, v_event, array[v_pa, v_pb]);
  perform public.assert_seat_free(p_seat_b, v_event, array[v_pa, v_pb]);
  v_ctx_a := public.participant_context(v_pa);
  v_ctx_b := public.participant_context(v_pb);

  if not v_force then
    if v_ctx_a ->> 'partner_id' is not null and (v_ctx_a ->> 'partner_id')::uuid <> v_pb
       and v_ctx_a ->> 'partner_seat_id' is not null
       and not public.seats_are_adjacent((v_ctx_a ->> 'partner_seat_id')::uuid, p_seat_b) then
      perform public.raise_app_error('COUPLE_WOULD_BE_SEPARATED', 'L''échange séparerait un couple. Confirmez explicitement pour forcer.');
    end if;
    if v_ctx_b ->> 'partner_id' is not null and (v_ctx_b ->> 'partner_id')::uuid <> v_pa
       and v_ctx_b ->> 'partner_seat_id' is not null
       and not public.seats_are_adjacent((v_ctx_b ->> 'partner_seat_id')::uuid, p_seat_a) then
      perform public.raise_app_error('COUPLE_WOULD_BE_SEPARATED', 'L''échange séparerait un couple. Confirmez explicitement pour forcer.');
    end if;
  end if;

  -- Libération simultanée puis réattribution croisée
  update public.seat_assignments set status = 'released', released_at = now(), release_reason = 'Échange de sièges'
   where participant_id in (v_pa, v_pb) and status <> 'released';
  insert into public.seat_assignments (event_id, seat_id, participant_id, booking_id, status, locked, method, assigned_by, confirmed_at)
  values
    (v_event, p_seat_b, v_pa, (v_ctx_a ->> 'booking_id')::uuid, (v_ctx_a ->> 'assignment_status')::public.assignment_status, true, 'manual', auth.uid(),
     case when v_ctx_a ->> 'assignment_status' = 'confirmed' then now() end),
    (v_event, p_seat_a, v_pb, (v_ctx_b ->> 'booking_id')::uuid, (v_ctx_b ->> 'assignment_status')::public.assignment_status, true, 'manual', auth.uid(),
     case when v_ctx_b ->> 'assignment_status' = 'confirmed' then now() end);
  if (v_ctx_a ->> 'has_active_ticket')::boolean then
    v_ta := public.reissue_participant_ticket(v_pa, 'Échange de sièges');
  end if;
  if (v_ctx_b ->> 'has_active_ticket')::boolean then
    v_tb := public.reissue_participant_ticket(v_pb, 'Échange de sièges');
  end if;
  if (v_ctx_a ->> 'booking_id') = (v_ctx_b ->> 'booking_id') then
    perform public.after_manual_placement((v_ctx_a ->> 'booking_id')::uuid, array_remove(array[v_ta, v_tb], null), v_notify);
  else
    perform public.after_manual_placement((v_ctx_a ->> 'booking_id')::uuid, array_remove(array[v_ta], null), v_notify);
    perform public.after_manual_placement((v_ctx_b ->> 'booking_id')::uuid, array_remove(array[v_tb], null), v_notify);
  end if;
  perform public.log_audit(v_event, 'placement.swapped', 'seat', p_seat_a,
    jsonb_build_object('seat_a', p_seat_a, 'seat_b', p_seat_b, 'participant_a', v_pa, 'participant_b', v_pb, 'forced', v_force));
  return jsonb_build_object('ok', true, 'tickets_reissued', (v_ta is not null)::int + (v_tb is not null)::int);
end;
$$;

-- Déplacement simultané des deux membres d'un couple
create or replace function public.admin_move_couple(p_booking_id uuid, p_seat_1 uuid, p_seat_2 uuid, p_options jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_p1 uuid;
  v_p2 uuid;
  v_t1 uuid;
  v_t2 uuid;
begin
  perform public.require_permission('placement.write');
  select * into v_b from public.bookings where id = p_booking_id;
  if not found or v_b.seats_count <> 2 then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Cette réservation n''est pas un pass couple.');
  end if;
  if v_b.status not in ('pending', 'confirmed', 'waitlisted') then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Réservation annulée ou expirée : placement impossible.');
  end if;
  if p_seat_1 = p_seat_2 then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Choisissez deux sièges différents.');
  end if;
  perform public.lock_event_placement(v_b.event_id);
  select id into v_p1 from public.participants where booking_id = p_booking_id and position = 1;
  select id into v_p2 from public.participants where booking_id = p_booking_id and position = 2;
  perform public.assert_seat_free(p_seat_1, v_b.event_id, array[v_p1, v_p2]);
  perform public.assert_seat_free(p_seat_2, v_b.event_id, array[v_p1, v_p2]);
  if not coalesce((p_options ->> 'force')::boolean, false) and not public.seats_are_adjacent(p_seat_1, p_seat_2) then
    perform public.raise_app_error('SEATS_NOT_ADJACENT', 'Les deux sièges choisis ne sont pas adjacents.');
  end if;
  update public.seat_assignments set status = 'released', released_at = now(), release_reason = 'Déplacement du couple'
   where booking_id = p_booking_id and status <> 'released'
     and not (participant_id = v_p1 and seat_id = p_seat_1) and not (participant_id = v_p2 and seat_id = p_seat_2);
  if not exists (select 1 from public.seat_assignments where participant_id = v_p1 and status <> 'released') then
    v_t1 := public.place_participant(v_p1, p_seat_1, 'manual', coalesce((p_options ->> 'lock')::boolean, true), 'Déplacement du couple');
  end if;
  if not exists (select 1 from public.seat_assignments where participant_id = v_p2 and status <> 'released') then
    v_t2 := public.place_participant(v_p2, p_seat_2, 'manual', coalesce((p_options ->> 'lock')::boolean, true), 'Déplacement du couple');
  end if;
  perform public.after_manual_placement(p_booking_id, array_remove(array[v_t1, v_t2], null), coalesce((p_options ->> 'notify')::boolean, true));
  perform public.log_audit(v_b.event_id, 'placement.couple_moved', 'booking', p_booking_id,
    jsonb_build_object('seat_1', p_seat_1, 'seat_2', p_seat_2));
  return jsonb_build_object('ok', true);
end;
$$;

-- Libération d'une place (le billet éventuel est révoqué, intervention requise)
create or replace function public.admin_release_seat(p_seat_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_sa public.seat_assignments;
  v_reason text := coalesce(public.clean_text(p_reason, 300), 'Libération manuelle');
begin
  perform public.require_permission('placement.write');
  select * into v_sa from public.seat_assignments where seat_id = p_seat_id and status <> 'released' for update;
  if not found then
    perform public.raise_app_error('SEAT_FREE', 'Ce siège est déjà libre.');
  end if;
  perform public.lock_event_placement(v_sa.event_id);
  update public.seat_assignments set status = 'released', released_at = now(), release_reason = v_reason where id = v_sa.id;
  perform public.revoke_participant_ticket(v_sa.participant_id, 'Place libérée : ' || v_reason, 'revoked');
  update public.bookings set needs_attention = true, attention_reason = 'Placement à compléter : une place a été libérée manuellement.'
   where id = v_sa.booking_id and status in ('pending', 'confirmed');
  perform public.log_audit(v_sa.event_id, 'placement.released', 'booking', v_sa.booking_id,
    jsonb_build_object('seat_id', p_seat_id, 'participant_id', v_sa.participant_id, 'reason', v_reason));
  return jsonb_build_object('ok', true);
end;
$$;

-- Blocage / déblocage / désactivation de sièges
create or replace function public.admin_set_seats_state(p_seat_ids uuid[], p_state public.seat_state, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_event uuid;
  v_count int;
begin
  perform public.require_any_permission(array['placement.write', 'rooms.manage']);
  select event_id into v_event from public.seats where id = p_seat_ids[1];
  perform public.lock_event_placement(v_event);
  if p_state <> 'active' and exists (select 1 from public.seat_assignments where seat_id = any (p_seat_ids) and status <> 'released') then
    perform public.raise_app_error('SEAT_OCCUPIED', 'Un ou plusieurs sièges sont occupés : libérez-les avant de les bloquer.');
  end if;
  update public.seats set state = p_state, block_reason = case when p_state = 'active' then null else public.clean_text(p_reason, 200) end
   where id = any (p_seat_ids);
  get diagnostics v_count = row_count;
  perform public.log_audit(v_event, 'placement.seats_state', 'seat', p_seat_ids[1],
    jsonb_build_object('count', v_count, 'state', p_state, 'reason', p_reason));
  return jsonb_build_object('updated', v_count);
end;
$$;

create or replace function public.admin_set_seats_zone(p_seat_ids uuid[], p_zone public.seat_zone)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_event uuid;
  v_count int;
begin
  perform public.require_any_permission(array['placement.write', 'rooms.manage']);
  select event_id into v_event from public.seats where id = p_seat_ids[1];
  perform public.lock_event_placement(v_event);
  update public.seats set zone = p_zone where id = any (p_seat_ids);
  get diagnostics v_count = row_count;
  perform public.log_audit(v_event, 'placement.seats_zone', 'seat', p_seat_ids[1], jsonb_build_object('count', v_count, 'zone', p_zone));
  return jsonb_build_object('updated', v_count);
end;
$$;

create or replace function public.admin_set_seats_accessible(p_seat_ids uuid[], p_accessible boolean)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_count int;
begin
  perform public.require_any_permission(array['placement.write', 'rooms.manage']);
  update public.seats set is_accessible = p_accessible where id = any (p_seat_ids);
  get diagnostics v_count = row_count;
  return jsonb_build_object('updated', v_count);
end;
$$;

-- Blocage d'une table entière (exclue de l'attribution automatique)
create or replace function public.admin_set_table_blocked(p_table_id uuid, p_blocked boolean)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_event uuid;
  v_occupied int;
begin
  perform public.require_any_permission(array['placement.write', 'rooms.manage']);
  select r.event_id into v_event from public.room_tables t join public.rooms r on r.id = t.room_id where t.id = p_table_id;
  perform public.lock_event_placement(v_event);
  update public.room_tables set is_blocked = p_blocked where id = p_table_id;
  select count(*) into v_occupied from public.seats s join public.seat_assignments sa on sa.seat_id = s.id and sa.status <> 'released'
   where s.table_id = p_table_id;
  perform public.log_audit(v_event, case when p_blocked then 'placement.table_blocked' else 'placement.table_unblocked' end,
                           'table', p_table_id, jsonb_build_object('occupied_seats', v_occupied));
  return jsonb_build_object('ok', true, 'occupied_seats', v_occupied);
end;
$$;

-- Verrouillage d'un placement (protégé des réorganisations automatiques)
create or replace function public.admin_lock_assignment(p_participant_id uuid, p_locked boolean)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_sa public.seat_assignments;
begin
  perform public.require_permission('placement.write');
  update public.seat_assignments set locked = p_locked
   where participant_id = p_participant_id and status <> 'released'
  returning * into v_sa;
  if v_sa.id is null then
    perform public.raise_app_error('NOT_PLACED', 'Ce participant n''a pas de place attribuée.');
  end if;
  perform public.log_audit(v_sa.event_id, case when p_locked then 'placement.locked' else 'placement.unlocked' end,
                           'booking', v_sa.booking_id, jsonb_build_object('participant_id', p_participant_id));
  return jsonb_build_object('ok', true);
end;
$$;

-- ----------------------------------------------- Placement automatique ------
-- Place les participants sans siège des réservations actives (et propose les
-- places aux réservations en liste d'attente, dans l'ordre d'arrivée).
create or replace function public.admin_auto_place(p_event_id uuid, p_booking_ids uuid[] default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b record;
  v_placed int := 0;
  v_failed jsonb := '[]'::jsonb;
  v_ok boolean;
  v_had_tickets boolean;
  v_new_tickets uuid[];
begin
  perform public.require_permission('placement.write');
  perform public.lock_event_placement(p_event_id);
  for v_b in
    select b.id, b.reference, b.status, b.seats_count, pc.code as category
      from public.bookings b join public.participant_categories pc on pc.id = b.category_id
     where b.event_id = p_event_id and b.status in ('pending', 'confirmed', 'waitlisted')
       and (p_booking_ids is null or b.id = any (p_booking_ids))
       and exists (select 1 from public.participants p where p.booking_id = b.id
                     and not exists (select 1 from public.seat_assignments sa where sa.participant_id = p.id and sa.status <> 'released'))
     order by case b.status when 'confirmed' then 0 when 'pending' then 1 else 2 end,
              case pc.code when 'staff' then 0 else 1 end, b.seats_count desc, b.created_at
  loop
    if v_b.status = 'waitlisted' then
      v_ok := public.offer_waitlisted_booking(v_b.id);
    else
      v_had_tickets := exists (select 1 from public.tickets where booking_id = v_b.id);
      v_ok := public.allocate_booking_seats(v_b.id, null, 'auto');
      if v_ok and v_b.status = 'confirmed' then
        select array_agg(t.id) into v_new_tickets from (
          select public.issue_participant_ticket(p.id, (select id from public.tickets where participant_id = p.id order by version desc limit 1)) as id
            from public.participants p where p.booking_id = v_b.id
             and not exists (select 1 from public.tickets tk where tk.participant_id = p.id and tk.status = 'active')) t;
        update public.bookings set needs_attention = false, attention_reason = null where id = v_b.id;
        if v_had_tickets and v_new_tickets is not null then
          perform public.enqueue_booking_email(v_b.id, 'placement_changed',
            'placement_changed:' || array_to_string(array(select unnest(v_new_tickets)::text order by 1), ','), '{}'::jsonb, true);
        elsif v_new_tickets is not null then
          perform public.enqueue_booking_email(v_b.id, 'tickets_resend',
            'tickets_resend:' || array_to_string(array(select unnest(v_new_tickets)::text order by 1), ','), '{}'::jsonb, true);
        end if;
      elsif v_ok then
        update public.bookings set needs_attention = false, attention_reason = null
         where id = v_b.id and attention_reason like 'Placement%';
        perform public.refresh_booking_state(v_b.id);
      end if;
    end if;
    if v_ok then
      v_placed := v_placed + 1;
    else
      v_failed := v_failed || jsonb_build_object('booking_id', v_b.id, 'reference', v_b.reference);
    end if;
  end loop;
  perform public.log_audit(p_event_id, 'placement.auto_place', 'event', p_event_id,
    jsonb_build_object('placed', v_placed, 'failed', jsonb_array_length(v_failed)));
  return jsonb_build_object('placed', v_placed, 'failed', v_failed);
end;
$$;

-- ------------------------------------------- Réorganisation intelligente ----
-- p_scope : { room_id?, booking_ids?, include_ticketed? }
-- p_apply = false : calcule le plan dans une sous-transaction annulée (aperçu).
-- p_apply = true  : recalcule, vérifie l'empreinte de l'aperçu puis applique.
-- Les placements verrouillés ne sont jamais concernés ; les participants
-- disposant d'un billet ne le sont que sur demande explicite, et sont notifiés.
create or replace function public.admin_reorganize(
  p_event_id uuid,
  p_scope jsonb default '{}'::jsonb,
  p_apply boolean default false,
  p_expected_hash text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_room uuid := nullif(p_scope ->> 'room_id', '')::uuid;
  v_include_ticketed boolean := coalesce((p_scope ->> 'include_ticketed')::boolean, false);
  v_ids uuid[];
  v_bookings uuid[];
  v_old jsonb;
  v_moves jsonb := '[]'::jsonb;
  v_failures jsonb := '[]'::jsonb;
  v_hash text;
  v_b record;
  v_m record;
  v_ticket uuid;
  v_notify uuid[] := '{}';
begin
  perform public.require_permission('placement.write');
  perform public.lock_event_placement(p_event_id);
  if p_scope ? 'booking_ids' and jsonb_typeof(p_scope -> 'booking_ids') = 'array' then
    select array_agg(value::uuid) into v_ids from jsonb_array_elements_text(p_scope -> 'booking_ids');
  end if;

  -- Réservations éligibles : toutes leurs attributions actives sont non verrouillées,
  -- dans la salle ciblée, et sans billet (sauf demande explicite).
  select array_agg(b.id order by b.id) into v_bookings
    from public.bookings b
   where b.event_id = p_event_id and b.status in ('pending', 'confirmed')
     and (v_ids is null or b.id = any (v_ids))
     and exists (select 1 from public.seat_assignments sa where sa.booking_id = b.id and sa.status <> 'released')
     and not exists (select 1 from public.seat_assignments sa where sa.booking_id = b.id and sa.status <> 'released' and sa.locked)
     and (v_room is null or not exists (
           select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
            where sa.booking_id = b.id and sa.status <> 'released' and s.room_id <> v_room))
     and (v_include_ticketed or not exists (select 1 from public.tickets tk where tk.booking_id = b.id and tk.status = 'active'));

  if v_bookings is null then
    return jsonb_build_object('moves', '[]'::jsonb, 'failures', '[]'::jsonb, 'hash', md5('[]'), 'bookings', 0, 'applied', false);
  end if;

  select jsonb_object_agg(sa.participant_id::text, jsonb_build_object('seat_id', sa.seat_id, 'status', sa.status))
    into v_old
    from public.seat_assignments sa where sa.booking_id = any (v_bookings) and sa.status <> 'released';

  begin
    update public.seat_assignments set status = 'released', released_at = now(), release_reason = 'Réorganisation'
     where booking_id = any (v_bookings) and status <> 'released';

    for v_b in
      select b.id, b.reference from public.bookings b join public.participant_categories pc on pc.id = b.category_id
       where b.id = any (v_bookings)
       order by case pc.code when 'staff' then 0 else 1 end, b.seats_count desc, b.created_at
    loop
      if not public.allocate_booking_seats(v_b.id, case when v_room is not null then array[v_room] end, 'reorg') then
        v_failures := v_failures || jsonb_build_object('booking_id', v_b.id, 'reference', v_b.reference);
      end if;
    end loop;

    select coalesce(jsonb_agg(jsonb_build_object(
             'participant_id', p.id, 'booking_id', p.booking_id, 'reference', b.reference,
             'name', p.first_name || ' ' || p.last_name,
             'from_seat_id', (v_old -> p.id::text ->> 'seat_id')::uuid, 'from_seat', so.code,
             'to_seat_id', sa.seat_id, 'to_seat', sn.code,
             'ticketed', exists (select 1 from public.tickets tk where tk.participant_id = p.id and tk.status = 'active'))
           order by p.id), '[]'::jsonb)
      into v_moves
      from public.participants p
      join public.bookings b on b.id = p.booking_id
      join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
      join public.seats sn on sn.id = sa.seat_id
      left join public.seats so on so.id = (v_old -> p.id::text ->> 'seat_id')::uuid
     where p.booking_id = any (v_bookings)
       and sa.seat_id is distinct from (v_old -> p.id::text ->> 'seat_id')::uuid;

    v_hash := md5(v_moves::text || v_failures::text);

    if not p_apply then
      raise exception using errcode = 'P0099', message = 'PREVIEW_ROLLBACK';
    end if;
  exception when sqlstate 'P0099' then
    -- aperçu : toutes les modifications de la sous-transaction sont annulées
    return jsonb_build_object('moves', v_moves, 'failures', v_failures, 'hash', v_hash,
                              'bookings', array_length(v_bookings, 1), 'applied', false);
  end;

  -- Application
  if p_expected_hash is null or p_expected_hash <> v_hash then
    perform public.raise_app_error('PLAN_CHANGED', 'Le plan a évolué depuis l''aperçu. Relancez la prévisualisation.');
  end if;
  if jsonb_array_length(v_failures) > 0 then
    perform public.raise_app_error('REORG_INCOMPLETE', 'La réorganisation ne permet pas de replacer toutes les réservations : opération annulée.');
  end if;

  -- Participants inchangés : on restaure l'attribution d'origine (historique propre)
  for v_m in
    select sa.id as new_id, sa.participant_id from public.seat_assignments sa
     where sa.booking_id = any (v_bookings) and sa.status <> 'released'
       and sa.seat_id = (v_old -> sa.participant_id::text ->> 'seat_id')::uuid
  loop
    delete from public.seat_assignments where id = v_m.new_id;
    update public.seat_assignments set status = (v_old -> v_m.participant_id::text ->> 'status')::public.assignment_status,
           released_at = null, release_reason = null
     where id = (select id from public.seat_assignments where participant_id = v_m.participant_id and status = 'released'
                  and release_reason = 'Réorganisation' order by released_at desc, created_at desc limit 1);
  end loop;

  for v_m in select * from jsonb_to_recordset(v_moves) as x(participant_id uuid, booking_id uuid, ticketed boolean) loop
    if v_m.ticketed then
      v_ticket := public.reissue_participant_ticket(v_m.participant_id, 'Réorganisation du placement');
      if v_ticket is not null then
        v_notify := v_notify || v_ticket;
      end if;
    end if;
  end loop;
  for v_b in select distinct (x ->> 'booking_id')::uuid as id from jsonb_array_elements(v_moves) x loop
    perform public.after_manual_placement(v_b.id,
      array(select t.id from public.tickets t where t.booking_id = v_b.id and t.id = any (v_notify)), true);
  end loop;

  perform public.log_audit(p_event_id, 'placement.reorganized', 'event', p_event_id,
    jsonb_build_object('scope', p_scope, 'moves', jsonb_array_length(v_moves), 'tickets_reissued', coalesce(array_length(v_notify, 1), 0)));
  return jsonb_build_object('moves', v_moves, 'failures', v_failures, 'hash', v_hash,
                            'bookings', array_length(v_bookings, 1), 'applied', true);
end;
$$;


-- ==================================================================
-- 20261209000900_tickets_checkin.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 009 : billets (back-office) et contrôle des
-- entrées. Le passage est enregistré de façon atomique : verrou de ligne sur
-- le billet + index unique partiel => impossible de valider deux fois.
-- =============================================================================

-- ------------------------------------------------------------- Billets ------
create or replace function public.admin_list_tickets(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := nullif(btrim(p_params ->> 'search'), '');
  v_limit int := least(greatest(coalesce((p_params ->> 'limit')::int, 50), 1), 1000);
  v_offset int := greatest(coalesce((p_params ->> 'offset')::int, 0), 0);
  v_result jsonb;
begin
  perform public.require_permission('tickets.read');
  with base as (
    select t.id, t.reference, t.version, t.status, t.issued_at, t.revoked_at, t.revoke_reason, t.snapshot,
           t.booking_id, t.participant_id, b.reference as booking_reference,
           p.first_name || ' ' || p.last_name as participant_name, p.email,
           exists (select 1 from public.checkins ci where ci.ticket_id = t.id and ci.status = 'active') as used
      from public.tickets t
      join public.bookings b on b.id = t.booking_id
      join public.participants p on p.id = t.participant_id
     where t.event_id = p_event_id
       and (p_params ->> 'status' is null or t.status::text = p_params ->> 'status')
       and (v_search is null or t.reference ilike '%' || v_search || '%' or b.reference ilike '%' || v_search || '%'
            or (p.first_name || ' ' || p.last_name) ilike '%' || v_search || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'rows', coalesce((select jsonb_agg(to_jsonb(x) order by x.issued_at desc)
                        from (select * from base order by issued_at desc limit v_limit offset v_offset) x), '[]'::jsonb),
    'summary', (select jsonb_build_object(
        'active', count(*) filter (where status = 'active'),
        'revoked', count(*) filter (where status = 'revoked'),
        'cancelled', count(*) filter (where status = 'cancelled'),
        'confirmed_without_ticket', (select count(*) from public.participants p join public.bookings b on b.id = p.booking_id
                                      where b.event_id = p_event_id and b.status = 'confirmed'
                                        and not exists (select 1 from public.tickets t2 where t2.participant_id = p.id and t2.status = 'active')))
      from public.tickets where event_id = p_event_id)
  ) into v_result;
  return v_result;
end;
$$;

create or replace function public.admin_issue_tickets(p_booking_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_count int;
  v_event uuid;
begin
  perform public.require_permission('tickets.issue');
  select event_id into v_event from public.bookings where id = p_booking_id;
  v_count := public.issue_tickets_for_booking(p_booking_id);
  if v_count > 0 then
    perform public.enqueue_booking_email(p_booking_id, 'tickets_resend', 'tickets_issue:' || p_booking_id || ':' || public.gen_code(8), '{}'::jsonb, true);
  end if;
  perform public.log_audit(v_event, 'tickets.issued', 'booking', p_booking_id, jsonb_build_object('count', v_count));
  return jsonb_build_object('issued', v_count);
end;
$$;

create or replace function public.admin_resend_tickets(p_booking_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_count int;
begin
  perform public.require_permission('tickets.issue');
  select * into v_b from public.bookings where id = p_booking_id;
  if v_b.status <> 'confirmed' then
    perform public.raise_app_error('BOOKING_NOT_CONFIRMED', 'Billets disponibles uniquement pour une réservation confirmée.');
  end if;
  perform public.issue_tickets_for_booking(p_booking_id);
  v_count := public.enqueue_booking_email(p_booking_id, 'tickets_resend', 'tickets_resend:' || p_booking_id || ':' || public.gen_code(8), '{}'::jsonb, true);
  perform public.log_audit(v_b.event_id, 'tickets.resent', 'booking', p_booking_id, jsonb_build_object('emails', v_count));
  return jsonb_build_object('emails', v_count);
end;
$$;

create or replace function public.admin_revoke_ticket(p_ticket_id uuid, p_reason text, p_reissue boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_t public.tickets;
  v_new uuid;
  v_reason text := public.clean_text(p_reason, 300);
begin
  perform public.require_permission('tickets.issue');
  if v_reason is null then
    perform public.raise_app_error('REASON_REQUIRED', 'Le motif de révocation est obligatoire.');
  end if;
  select * into v_t from public.tickets where id = p_ticket_id for update;
  if not found or v_t.status <> 'active' then
    perform public.raise_app_error('INVALID_TICKET_STATE', 'Seul un billet actif peut être révoqué.');
  end if;
  update public.tickets set status = 'revoked', revoked_at = now(), revoked_by = auth.uid(), revoke_reason = v_reason where id = p_ticket_id;
  if p_reissue then
    v_new := public.issue_participant_ticket(v_t.participant_id, p_ticket_id);
    perform public.enqueue_booking_email(v_t.booking_id, 'tickets_resend', 'tickets_resend:ticket:' || v_new, '{}'::jsonb, true);
  else
    update public.bookings set needs_attention = true, attention_reason = 'Billet révoqué sans nouvelle émission : ' || v_reason
     where id = v_t.booking_id;
  end if;
  perform public.log_audit(v_t.event_id, 'tickets.revoked', 'booking', v_t.booking_id,
    jsonb_build_object('ticket_id', p_ticket_id, 'reissued_ticket_id', v_new, 'reason', v_reason));
  return jsonb_build_object('revoked', p_ticket_id, 'new_ticket_id', v_new);
end;
$$;

-- Données complètes des billets actifs (téléchargement PDF par l'équipe)
create or replace function public.admin_get_ticket_documents(p_booking_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('tickets.read');
  return (
    select coalesce(jsonb_agg(public.get_ticket_document(t.id) order by p.position), '[]'::jsonb)
      from public.tickets t join public.participants p on p.id = t.participant_id
     where t.booking_id = p_booking_id and t.status = 'active'
  );
end;
$$;

-- Document de billet (données nécessaires au PDF / à l'affichage)
create or replace function public.get_ticket_document(p_ticket_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_build_object(
    'token', t.qr_token, 'reference', t.reference, 'version', t.version, 'status', t.status, 'issued_at', t.issued_at,
    'snapshot', t.snapshot, 'booking_reference', b.reference,
    'event', jsonb_build_object('name', e.name, 'organization_name', e.organization_name, 'starts_at', e.starts_at,
                                'ends_at', e.ends_at, 'doors_open_at', e.doors_open_at, 'timezone', e.timezone,
                                'venue_name', e.venue_name, 'address', e.address, 'access_conditions', e.access_conditions,
                                'dress_code', e.dress_code, 'logo_url', e.logo_url, 'contact_email', e.contact_email)
  )
  from public.tickets t
  join public.bookings b on b.id = t.booking_id
  join public.events e on e.id = t.event_id
  where t.id = p_ticket_id
$$;

-- ---------------------------------------------------- Contrôle des entrées --
create or replace function public.checkin_participant_payload(p_participant_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_build_object(
    'participant_id', p.id, 'first_name', p.first_name, 'last_name', p.last_name,
    'category_code', c.code, 'category_label', c.label, 'booking_reference', b.reference,
    'pass_name', b.ticket_type_snapshot ->> 'name',
    'room_name', r.name, 'room_code', r.code, 'room_id', r.id, 'table_label', t.label, 'table_kind', t.kind,
    'seat_number', s.seat_number, 'seat_code', s.code
  )
  from public.participants p
  join public.participant_categories c on c.id = p.category_id
  join public.bookings b on b.id = p.booking_id
  left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
  left join public.seats s on s.id = sa.seat_id
  left join public.room_tables t on t.id = s.table_id
  left join public.rooms r on r.id = s.room_id
  where p.id = p_participant_id
$$;

-- Validation d'un billet (commune au scan et à la validation manuelle)
create or replace function public.checkin_ticket(p_ticket public.tickets, p_method text, p_device text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_existing record;
  v_checkin uuid;
  v_payload jsonb := public.checkin_participant_payload(p_ticket.participant_id);
begin
  if p_ticket.status = 'revoked' then
    return jsonb_build_object('result', 'revoked', 'participant', v_payload, 'ticket_reference', p_ticket.reference,
      'message', case when exists (select 1 from public.tickets x where x.participant_id = p_ticket.participant_id and x.status = 'active')
                      then 'Billet remplacé par une version plus récente : demander la dernière version.'
                      else 'Billet révoqué.' end);
  end if;
  if p_ticket.status = 'cancelled' then
    return jsonb_build_object('result', 'cancelled', 'participant', v_payload, 'ticket_reference', p_ticket.reference,
                              'message', 'Billet annulé.');
  end if;
  select * into v_b from public.bookings where id = p_ticket.booking_id;
  if v_b.status <> 'confirmed' then
    return jsonb_build_object('result', 'not_confirmed', 'participant', v_payload, 'ticket_reference', p_ticket.reference,
                              'message', 'Réservation non confirmée.');
  end if;

  select ci.checked_in_at, ci.method, coalesce(pr.full_name, pr.email) as agent into v_existing
    from public.checkins ci left join public.profiles pr on pr.id = ci.checked_in_by
   where (ci.ticket_id = p_ticket.id or ci.participant_id = p_ticket.participant_id) and ci.status = 'active';
  if found then
    return jsonb_build_object('result', 'already_used', 'participant', v_payload, 'ticket_reference', p_ticket.reference,
                              'first_checkin_at', v_existing.checked_in_at, 'first_checkin_by', v_existing.agent,
                              'message', 'Billet déjà utilisé.');
  end if;

  begin
    insert into public.checkins (event_id, ticket_id, participant_id, room_id, method, checked_in_by, device_label)
    values (p_ticket.event_id, p_ticket.id, p_ticket.participant_id, (v_payload ->> 'room_id')::uuid, p_method, auth.uid(),
            public.clean_text(p_device, 80))
    returning id into v_checkin;
  exception when unique_violation then
    select ci.checked_in_at into v_existing from public.checkins ci where ci.participant_id = p_ticket.participant_id and ci.status = 'active';
    return jsonb_build_object('result', 'already_used', 'participant', v_payload, 'ticket_reference', p_ticket.reference,
                              'first_checkin_at', v_existing.checked_in_at, 'message', 'Billet déjà utilisé.');
  end;
  perform public.log_audit(p_ticket.event_id, 'checkin.' || p_method, 'participant', p_ticket.participant_id,
    jsonb_build_object('checkin_id', v_checkin, 'ticket_id', p_ticket.id));
  return jsonb_build_object('result', 'valid', 'checkin_id', v_checkin, 'participant', v_payload,
                            'ticket_reference', p_ticket.reference, 'checked_in_at', now(), 'message', 'Entrée validée.');
end;
$$;

create or replace function public.checkin_scan(p_token text, p_device text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_token text;
  v_ticket public.tickets;
begin
  perform public.require_permission('checkin.scan');
  -- Accepte le contenu brut du QR (« MBNT1.<jeton> ») ou une URL de billet
  v_token := regexp_replace(btrim(coalesce(p_token, '')), '^(MBNT1\.|https?://[^ ]*/billet/)', '');
  v_token := split_part(split_part(v_token, '?', 1), '#', 1);
  if length(v_token) < 20 or length(v_token) > 64 then
    return jsonb_build_object('result', 'unknown', 'message', 'QR code non reconnu.');
  end if;
  -- Verrou de ligne : deux scans simultanés du même billet sont sérialisés
  select * into v_ticket from public.tickets where qr_token = v_token for update;
  if not found then
    return jsonb_build_object('result', 'unknown', 'message', 'Billet inconnu.');
  end if;
  return public.checkin_ticket(v_ticket, 'scan', p_device);
end;
$$;

create or replace function public.checkin_manual(p_participant_id uuid, p_device text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_ticket public.tickets;
begin
  perform public.require_permission('checkin.scan');
  select * into v_ticket from public.tickets where participant_id = p_participant_id and status = 'active' for update;
  if not found then
    select * into v_ticket from public.tickets where participant_id = p_participant_id order by version desc limit 1 for update;
    if not found then
      return jsonb_build_object('result', 'not_confirmed', 'participant', public.checkin_participant_payload(p_participant_id),
                                'message', 'Aucun billet émis pour ce participant.');
    end if;
  end if;
  return public.checkin_ticket(v_ticket, 'manual', p_device);
end;
$$;

create or replace function public.checkin_cancel(p_checkin_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_c public.checkins;
  v_reason text := public.clean_text(p_reason, 300);
begin
  perform public.require_permission('checkin.cancel');
  if v_reason is null then
    perform public.raise_app_error('REASON_REQUIRED', 'Le motif d''annulation est obligatoire.');
  end if;
  update public.checkins set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = v_reason
   where id = p_checkin_id and status = 'active'
  returning * into v_c;
  if v_c.id is null then
    perform public.raise_app_error('CHECKIN_NOT_FOUND', 'Passage introuvable ou déjà annulé.');
  end if;
  perform public.log_audit(v_c.event_id, 'checkin.cancelled', 'participant', v_c.participant_id,
    jsonb_build_object('checkin_id', p_checkin_id, 'reason', v_reason));
  return jsonb_build_object('ok', true);
end;
$$;

-- Recherche manuelle (nom, référence de réservation ou de billet)
create or replace function public.checkin_search(p_event_id uuid, p_query text, p_room_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_q text := nullif(btrim(p_query), '');
begin
  perform public.require_permission('checkin.scan');
  if v_q is null or length(v_q) < 2 then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(x.payload order by x.last_name, x.first_name), '[]'::jsonb)
    from (
      select p.last_name, p.first_name,
             public.checkin_participant_payload(p.id) || jsonb_build_object(
               'booking_status', b.status,
               'ticket_status', (select tk.status from public.tickets tk where tk.participant_id = p.id order by tk.version desc limit 1),
               'checkin', (select jsonb_build_object('id', ci.id, 'checked_in_at', ci.checked_in_at, 'method', ci.method)
                             from public.checkins ci where ci.participant_id = p.id and ci.status = 'active')) as payload
        from public.participants p
        join public.bookings b on b.id = p.booking_id
        left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
        left join public.seats s on s.id = sa.seat_id
       where p.event_id = p_event_id and b.status in ('confirmed', 'pending')
         and (p_room_id is null or s.room_id = p_room_id)
         and ((p.first_name || ' ' || p.last_name) ilike '%' || v_q || '%'
              or (p.last_name || ' ' || p.first_name) ilike '%' || v_q || '%'
              or b.reference ilike '%' || v_q || '%'
              or exists (select 1 from public.tickets tk where tk.participant_id = p.id and tk.reference ilike '%' || v_q || '%'))
       limit 30
    ) x
  );
end;
$$;

create or replace function public.checkin_stats(p_event_id uuid, p_room_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_any_permission(array['checkin.scan', 'dashboard.read']);
  return jsonb_build_object(
    'expected', (select count(*) from public.participants p join public.bookings b on b.id = p.booking_id
                  left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
                  left join public.seats s on s.id = sa.seat_id
                  where p.event_id = p_event_id and b.status = 'confirmed' and (p_room_id is null or s.room_id = p_room_id)),
    'present', (select count(*) from public.checkins ci where ci.event_id = p_event_id and ci.status = 'active'
                  and (p_room_id is null or ci.room_id = p_room_id)),
    'by_room', (select coalesce(jsonb_agg(jsonb_build_object('room_id', r.id, 'code', r.code, 'name', r.name,
                  'present', (select count(*) from public.checkins ci where ci.room_id = r.id and ci.status = 'active'),
                  'expected', (select count(*) from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                                 join public.bookings b on b.id = sa.booking_id
                                where s.room_id = r.id and sa.status <> 'released' and b.status = 'confirmed'))
                  order by r.fill_order), '[]'::jsonb)
                  from public.rooms r where r.event_id = p_event_id and r.is_active),
    'recent', (select coalesce(jsonb_agg(x order by x.checked_in_at desc), '[]'::jsonb) from (
                  select ci.id, ci.checked_in_at, ci.method, ci.status, p.first_name || ' ' || p.last_name as name,
                         r.code as room_code, coalesce(pr.full_name, pr.email) as agent
                    from public.checkins ci join public.participants p on p.id = ci.participant_id
                    left join public.rooms r on r.id = ci.room_id
                    left join public.profiles pr on pr.id = ci.checked_in_by
                   where ci.event_id = p_event_id and (p_room_id is null or ci.room_id = p_room_id)
                   order by ci.checked_in_at desc limit 50) x)
  );
end;
$$;


-- ==================================================================
-- 20261209001000_communications.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 010 : communications
-- File d'attente avec nouvelles tentatives (backoff exponentiel), idempotence,
-- modèles modifiables, envois individuels/groupés, historique.
-- Le traitement effectif (rendu + envoi Resend) est assuré par l'Edge Function
-- « scheduler » qui appelle email_claim_jobs / email_complete_job.
-- =============================================================================

-- Contexte complet de rendu d'un message
create or replace function public.email_job_context(p_job_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_job public.email_jobs;
  v_b public.bookings;
  v_e public.events;
  v_only uuid[];
begin
  select * into v_job from public.email_jobs where id = p_job_id;
  select * into v_e from public.events where id = v_job.event_id;
  if v_job.booking_id is not null then
    select * into v_b from public.bookings where id = v_job.booking_id;
  end if;
  if v_job.payload ? 'participant_ids' then
    select array_agg(value::uuid) into v_only from jsonb_array_elements_text(v_job.payload -> 'participant_ids');
  end if;

  return jsonb_build_object(
    'job', jsonb_build_object('id', v_job.id, 'template_code', v_job.template_code, 'to_email', v_job.to_email,
                              'to_name', v_job.to_name, 'payload', v_job.payload - 'tracking_token', 'attempts', v_job.attempts),
    'template', (select jsonb_build_object('subject', t.subject, 'body_html', t.body_html, 'attach_tickets', t.attach_tickets,
                                           'is_active', t.is_active)
                   from public.email_templates t where t.event_id = v_job.event_id and t.code = v_job.template_code),
    'event', jsonb_build_object('name', v_e.name, 'organization_name', v_e.organization_name, 'starts_at', v_e.starts_at,
                                'ends_at', v_e.ends_at, 'doors_open_at', v_e.doors_open_at, 'timezone', v_e.timezone,
                                'venue_name', v_e.venue_name, 'address', v_e.address, 'dress_code', v_e.dress_code,
                                'access_conditions', v_e.access_conditions, 'contact_email', v_e.contact_email,
                                'contact_phone', v_e.contact_phone, 'logo_url', v_e.logo_url, 'currency', v_e.currency,
                                'is_demo', v_e.is_demo),
    'booking', case when v_b.id is not null then jsonb_build_object(
        'id', v_b.id, 'reference', v_b.reference, 'tracking_token', v_b.tracking_token, 'status', v_b.status,
        'payment_status', v_b.payment_status, 'total_cents', v_b.total_cents,
        'amount_paid_cents', v_b.amount_paid_cents - v_b.amount_refunded_cents,
        'amount_due_cents', greatest(v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents), 0),
        'currency', v_b.currency, 'payment_method', v_b.payment_method,
        'payment_method_label', public.payment_method_label(v_b.payment_method),
        'pass_name', v_b.ticket_type_snapshot ->> 'name', 'category_label', v_b.ticket_type_snapshot ->> 'category_label',
        'seats_count', v_b.seats_count, 'expires_at', v_b.expires_at, 'cancel_reason', v_b.cancel_reason,
        'anonymized', v_b.anonymized_at is not null) end,
    'participants', case when v_b.id is not null then (
        select coalesce(jsonb_agg(public.checkin_participant_payload(p.id)
                                  || jsonb_build_object('email', p.email, 'position', p.position) order by p.position), '[]'::jsonb)
          from public.participants p where p.booking_id = v_b.id) else '[]'::jsonb end,
    'payment_instructions', case when v_b.id is not null then public.payment_instructions(v_b.event_id, v_b.payment_method) end,
    'tickets', case when v_b.id is not null and v_b.status = 'confirmed' then (
        select coalesce(jsonb_agg(public.get_ticket_document(t.id) order by p.position), '[]'::jsonb)
          from public.tickets t join public.participants p on p.id = t.participant_id
         where t.booking_id = v_b.id and t.status = 'active' and (v_only is null or t.participant_id = any (v_only)))
      else '[]'::jsonb end
  );
end;
$$;

-- --------------------------------------------------- Worker (service_role) --
-- Réserve un lot de messages à envoyer (FOR UPDATE SKIP LOCKED : plusieurs
-- exécutions simultanées ne traitent jamais le même message).
create or replace function public.email_claim_jobs(p_limit int default 10)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_ids uuid[];
begin
  -- Messages restés « en cours » (worker interrompu) : remis en file
  update public.email_jobs set status = 'pending', locked_at = null
   where status = 'processing' and locked_at < now() - interval '15 minutes';

  with picked as (
    select id from public.email_jobs
     where status = 'pending' and next_attempt_at <= now()
     order by next_attempt_at, created_at
     limit least(greatest(p_limit, 1), 50)
     for update skip locked
  ),
  updated as (
    update public.email_jobs j set status = 'processing', locked_at = now(), attempts = j.attempts + 1
      from picked where j.id = picked.id
    returning j.id
  )
  select array_agg(id) into v_ids from updated;

  return (select coalesce(jsonb_agg(public.email_job_context(id)), '[]'::jsonb) from unnest(v_ids) id);
end;
$$;

create or replace function public.email_complete_job(
  p_job_id uuid,
  p_success boolean,
  p_provider_id text default null,
  p_error text default null,
  p_subject text default null,
  p_permanent boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_job public.email_jobs;
  v_final boolean;
begin
  select * into v_job from public.email_jobs where id = p_job_id for update;
  if not found or v_job.status <> 'processing' then
    return jsonb_build_object('ok', false, 'reason', 'not_processing');
  end if;
  if p_success then
    update public.email_jobs set status = 'sent', sent_at = now(), provider_message_id = p_provider_id, subject = p_subject,
           last_error = null, locked_at = null,
           payload = payload - 'tracking_token'  -- aucun secret conservé après envoi
     where id = p_job_id;
    insert into public.email_logs (job_id, event_id, template_code, to_email, subject, status, provider_message_id)
    values (p_job_id, v_job.event_id, v_job.template_code, v_job.to_email, p_subject, 'sent', p_provider_id);
    return jsonb_build_object('ok', true, 'status', 'sent');
  end if;
  v_final := p_permanent or v_job.attempts >= v_job.max_attempts;
  update public.email_jobs set
    status = case when v_final then 'failed' else 'pending' end::public.email_job_status,
    next_attempt_at = now() + make_interval(mins => least(power(2, v_job.attempts)::int, 240)),
    last_error = left(p_error, 1000), subject = coalesce(p_subject, subject), locked_at = null
   where id = p_job_id;
  insert into public.email_logs (job_id, event_id, template_code, to_email, subject, status, error)
  values (p_job_id, v_job.event_id, v_job.template_code, v_job.to_email, p_subject,
          case when p_permanent and p_error like 'SKIPPED%' then 'skipped' else 'failed' end, left(p_error, 1000));
  return jsonb_build_object('ok', true, 'status', case when v_final then 'failed' else 'retry' end);
end;
$$;

-- ------------------------------------------------------- Back-office --------
create or replace function public.admin_list_email_templates(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_any_permission(array['communications.send', 'communications.templates']);
  return (select coalesce(jsonb_agg(to_jsonb(t) order by t.code), '[]'::jsonb) from public.email_templates t where t.event_id = p_event_id);
end;
$$;

create or replace function public.admin_update_email_template(p_template_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_t public.email_templates;
begin
  perform public.require_permission('communications.templates');
  if p_data ? 'body_html' and (p_data ->> 'body_html') ~* '<\s*(script|iframe|object|embed|form)\y|javascript:|\son[a-z]+\s*=' then
    perform public.raise_app_error('UNSAFE_TEMPLATE', 'Le modèle contient du contenu interdit (scripts, formulaires ou gestionnaires d''événements).');
  end if;
  update public.email_templates set
    subject = coalesce(public.clean_text(p_data ->> 'subject', 200), subject),
    body_html = coalesce(nullif(p_data ->> 'body_html', ''), body_html),
    attach_tickets = coalesce((p_data ->> 'attach_tickets')::boolean, attach_tickets),
    is_active = coalesce((p_data ->> 'is_active')::boolean, is_active),
    updated_by = auth.uid()
  where id = p_template_id
  returning * into v_t;
  if v_t.id is null then
    perform public.raise_app_error('TEMPLATE_NOT_FOUND', 'Modèle introuvable.');
  end if;
  perform public.log_audit(v_t.event_id, 'communications.template_updated', 'email_template', v_t.id, jsonb_build_object('code', v_t.code));
  return to_jsonb(v_t);
end;
$$;

-- Contexte de prévisualisation basé sur une réservation réelle (lecture seule)
create or replace function public.admin_email_preview_context(p_event_id uuid, p_booking_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_booking uuid := p_booking_id;
  v_e public.events;
  v_b public.bookings;
begin
  perform public.require_any_permission(array['communications.send', 'communications.templates']);
  select * into v_e from public.events where id = p_event_id;
  if v_booking is null then
    select id into v_booking from public.bookings where event_id = p_event_id and anonymized_at is null
     order by (status = 'confirmed') desc, created_at desc limit 1;
  end if;
  select * into v_b from public.bookings where id = v_booking;
  return jsonb_build_object(
    'event', jsonb_build_object('name', v_e.name, 'organization_name', v_e.organization_name, 'starts_at', v_e.starts_at,
                                'ends_at', v_e.ends_at, 'doors_open_at', v_e.doors_open_at, 'timezone', v_e.timezone,
                                'venue_name', v_e.venue_name, 'address', v_e.address, 'dress_code', v_e.dress_code,
                                'access_conditions', v_e.access_conditions, 'contact_email', v_e.contact_email,
                                'contact_phone', v_e.contact_phone, 'logo_url', v_e.logo_url, 'currency', v_e.currency,
                                'is_demo', v_e.is_demo),
    'booking', case when v_b.id is not null then jsonb_build_object(
        'id', v_b.id, 'reference', v_b.reference, 'tracking_token', 'APERCU-JETON-FICTIF', 'status', v_b.status,
        'payment_status', v_b.payment_status, 'total_cents', v_b.total_cents,
        'amount_paid_cents', v_b.amount_paid_cents - v_b.amount_refunded_cents,
        'amount_due_cents', greatest(v_b.total_cents - (v_b.amount_paid_cents - v_b.amount_refunded_cents), 0),
        'currency', v_b.currency, 'payment_method', v_b.payment_method,
        'payment_method_label', public.payment_method_label(v_b.payment_method),
        'pass_name', v_b.ticket_type_snapshot ->> 'name', 'category_label', v_b.ticket_type_snapshot ->> 'category_label',
        'seats_count', v_b.seats_count, 'expires_at', v_b.expires_at, 'cancel_reason', v_b.cancel_reason) end,
    'participants', case when v_b.id is not null then (
        select coalesce(jsonb_agg(public.checkin_participant_payload(p.id) || jsonb_build_object('position', p.position) order by p.position), '[]'::jsonb)
          from public.participants p where p.booking_id = v_b.id) else '[]'::jsonb end,
    'payment_instructions', case when v_b.id is not null then public.payment_instructions(v_b.event_id, v_b.payment_method) end,
    'tickets', '[]'::jsonb
  );
end;
$$;

-- Envoi individuel ou groupé (destinataires : participants principaux des
-- réservations ciblées ; option : seconds participants ayant un e-mail)
create or replace function public.admin_send_email(p_event_id uuid, p_params jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_code text := p_params ->> 'template_code';
  v_batch text := public.gen_code(10);
  v_ids uuid[];
  v_id uuid;
  v_count int := 0;
  v_payload jsonb := '{}'::jsonb;
  v_filters jsonb := coalesce(p_params -> 'filters', '{}'::jsonb);
begin
  perform public.require_permission('communications.send');
  if not exists (select 1 from public.email_templates where event_id = p_event_id and code = v_code and is_active) then
    perform public.raise_app_error('TEMPLATE_NOT_FOUND', 'Modèle introuvable ou désactivé.');
  end if;
  if v_code = 'custom_message' then
    if public.clean_text(p_params ->> 'subject', 200) is null or public.clean_text(p_params ->> 'message', 10000) is null then
      perform public.raise_app_error('INVALID_PAYLOAD', 'Objet et message obligatoires.');
    end if;
    v_payload := jsonb_build_object('subject', public.clean_text(p_params ->> 'subject', 200),
                                    'message', public.clean_text(p_params ->> 'message', 10000));
  end if;
  if v_code in ('payment_validated', 'tickets_resend') then
    perform public.require_permission('tickets.issue');
  end if;

  if jsonb_typeof(p_params -> 'booking_ids') = 'array' then
    select array_agg(value::uuid) into v_ids from jsonb_array_elements_text(p_params -> 'booking_ids');
  else
    select array_agg(b.id) into v_ids
      from public.bookings b
     where b.event_id = p_event_id and b.anonymized_at is null
       and (v_filters ->> 'status' is null or b.status::text = v_filters ->> 'status')
       and (v_filters ->> 'status' is not null or b.status in ('pending', 'confirmed'))
       and (v_filters ->> 'payment_status' is null or b.payment_status::text = v_filters ->> 'payment_status')
       and (v_filters ->> 'category' is null or b.ticket_type_snapshot ->> 'category_code' = v_filters ->> 'category')
       and (v_filters ->> 'pass' is null or b.ticket_type_snapshot ->> 'code' = v_filters ->> 'pass')
       and (v_filters ->> 'room_id' is null or exists (
             select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
              where sa.booking_id = b.id and sa.status <> 'released' and s.room_id = (v_filters ->> 'room_id')::uuid));
  end if;
  if v_ids is null then
    return jsonb_build_object('queued', 0, 'batch', v_batch);
  end if;
  if array_length(v_ids, 1) > 1000 then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Envoi limité à 1000 réservations par lot.');
  end if;

  foreach v_id in array v_ids loop
    if (select event_id from public.bookings where id = v_id) <> p_event_id then
      continue;
    end if;
    v_count := v_count + public.enqueue_booking_email(v_id, v_code, 'manual:' || v_batch || ':' || v_id, v_payload,
                                                      coalesce((p_params ->> 'include_secondary')::boolean, false));
  end loop;
  perform public.log_audit(p_event_id, 'communications.sent', 'event', p_event_id,
    jsonb_build_object('template', v_code, 'batch', v_batch, 'bookings', array_length(v_ids, 1), 'queued', v_count));
  return jsonb_build_object('queued', v_count, 'batch', v_batch);
end;
$$;

create or replace function public.admin_list_email_jobs(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := nullif(btrim(p_params ->> 'search'), '');
  v_limit int := least(greatest(coalesce((p_params ->> 'limit')::int, 50), 1), 500);
  v_offset int := greatest(coalesce((p_params ->> 'offset')::int, 0), 0);
  v_result jsonb;
begin
  perform public.require_permission('communications.send');
  with base as (
    select j.id, j.template_code, j.to_email, j.to_name, j.status, j.attempts, j.max_attempts, j.next_attempt_at,
           j.last_error, j.subject, j.sent_at, j.created_at, j.booking_id, b.reference
      from public.email_jobs j left join public.bookings b on b.id = j.booking_id
     where j.event_id = p_event_id
       and (p_params ->> 'status' is null or j.status::text = p_params ->> 'status')
       and (p_params ->> 'template_code' is null or j.template_code = p_params ->> 'template_code')
       and (v_search is null or j.to_email ilike '%' || v_search || '%' or b.reference ilike '%' || v_search || '%'
            or j.to_name ilike '%' || v_search || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'rows', coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc)
                        from (select * from base order by created_at desc limit v_limit offset v_offset) x), '[]'::jsonb),
    'summary', (select jsonb_object_agg(status, n) from (select status, count(*) n from public.email_jobs
                                                           where event_id = p_event_id group by status) s)
  ) into v_result;
  return v_result;
end;
$$;

create or replace function public.admin_retry_email_job(p_job_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_job public.email_jobs;
begin
  perform public.require_permission('communications.send');
  update public.email_jobs set status = 'pending', attempts = 0, next_attempt_at = now(), last_error = null
   where id = p_job_id and status in ('failed', 'cancelled')
  returning * into v_job;
  if v_job.id is null then
    perform public.raise_app_error('INVALID_JOB_STATE', 'Seul un envoi en échec ou annulé peut être relancé.');
  end if;
  perform public.log_audit(v_job.event_id, 'communications.retry', 'email_job', p_job_id, '{}'::jsonb);
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_cancel_email_job(p_job_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_job public.email_jobs;
begin
  perform public.require_permission('communications.send');
  update public.email_jobs set status = 'cancelled', last_error = 'Annulé par ' || public.actor_label()
   where id = p_job_id and status = 'pending'
  returning * into v_job;
  if v_job.id is null then
    perform public.raise_app_error('INVALID_JOB_STATE', 'Seul un envoi en attente peut être annulé.');
  end if;
  perform public.log_audit(v_job.event_id, 'communications.cancelled', 'email_job', p_job_id, '{}'::jsonb);
  return jsonb_build_object('ok', true);
end;
$$;


-- ==================================================================
-- 20261209001100_dashboard_reports_settings.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 011 : tableau de bord, rapports, paramètres,
-- utilisateurs/permissions et journal d'audit.
-- =============================================================================

-- ------------------------------------------------------- Tableau de bord ----
create or replace function public.admin_dashboard(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_fin boolean := public.has_any_permission(array['payments.read', 'reports.financial']);
  v_capacity int;
  v_kpi jsonb;
begin
  perform public.require_permission('dashboard.read');
  select coalesce(sum(capacity), 0) into v_capacity from public.rooms where event_id = p_event_id and is_active;

  select jsonb_build_object(
    'capacity_total', v_capacity,
    'bookings_active', count(*) filter (where b.status in ('pending', 'confirmed')),
    'bookings_total', count(*),
    'bookings_by_status', jsonb_build_object(
        'pending', count(*) filter (where b.status = 'pending'),
        'confirmed', count(*) filter (where b.status = 'confirmed'),
        'waitlisted', count(*) filter (where b.status = 'waitlisted'),
        'expired', count(*) filter (where b.status = 'expired'),
        'cancelled', count(*) filter (where b.status = 'cancelled')),
    'participants_registered', coalesce(sum(b.seats_count) filter (where b.status in ('pending', 'confirmed')), 0),
    'participants_confirmed', coalesce(sum(b.seats_count) filter (where b.status = 'confirmed'), 0),
    'participants_waitlisted', coalesce(sum(b.seats_count) filter (where b.status = 'waitlisted'), 0),
    'needs_attention', count(*) filter (where b.needs_attention and b.status in ('pending', 'confirmed', 'waitlisted')),
    'category_to_verify', count(*) filter (where b.category_verification = 'pending' and b.status in ('pending', 'confirmed')),
    'bookings_verifying', count(*) filter (where b.payment_status = 'verifying' and b.status = 'pending')
  ) into v_kpi
  from public.bookings b where b.event_id = p_event_id;

  v_kpi := v_kpi || jsonb_build_object(
    'seats_temporary', (select count(*) from public.seat_assignments where event_id = p_event_id and status = 'temporary'),
    'seats_confirmed', (select count(*) from public.seat_assignments where event_id = p_event_id and status = 'confirmed'),
    'seats_available', (select count(*) from public.seats s join public.rooms r on r.id = s.room_id
                          join public.room_tables t on t.id = s.table_id
                         where s.event_id = p_event_id and r.is_active and s.state = 'active' and s.zone <> 'reserved'
                           and not t.is_blocked
                           and not exists (select 1 from public.seat_assignments sa where sa.seat_id = s.id and sa.status <> 'released')),
    'tickets_active', (select count(*) from public.tickets where event_id = p_event_id and status = 'active'),
    'present', (select count(*) from public.checkins where event_id = p_event_id and status = 'active'),
    'emails_failed', (select count(*) from public.email_jobs where event_id = p_event_id and status = 'failed'),
    'emails_pending', (select count(*) from public.email_jobs where event_id = p_event_id and status in ('pending', 'processing'))
  );
  v_kpi := v_kpi || jsonb_build_object(
    'fill_rate', case when v_capacity > 0 then round(((v_kpi ->> 'seats_temporary')::numeric + (v_kpi ->> 'seats_confirmed')::numeric) * 100 / v_capacity, 1) else 0 end,
    'attendance_rate', case when (v_kpi ->> 'participants_confirmed')::int > 0
                            then round((v_kpi ->> 'present')::numeric * 100 / (v_kpi ->> 'participants_confirmed')::numeric, 1) else 0 end
  );

  if v_fin then
    v_kpi := v_kpi || (
      select jsonb_build_object(
        'payments_declared', count(*) filter (where p.status = 'declared' and p.kind = 'payment'),
        'payments_validated', count(*) filter (where p.status = 'validated' and p.kind = 'payment'),
        'revenue_confirmed_cents', coalesce(sum(p.amount_cents) filter (where p.status = 'validated' and p.kind = 'payment'), 0)
                                 - coalesce(sum(p.amount_cents) filter (where p.status = 'validated' and p.kind = 'refund'), 0),
        'refunded_cents', coalesce(sum(p.amount_cents) filter (where p.status = 'validated' and p.kind = 'refund'), 0))
      from public.payments p where p.event_id = p_event_id
    ) || jsonb_build_object(
      'remaining_due_cents', (select coalesce(sum(greatest(total_cents - (amount_paid_cents - amount_refunded_cents), 0)), 0)
                                from public.bookings where event_id = p_event_id and status in ('pending', 'confirmed')),
      'expected_revenue_cents', (select coalesce(sum(total_cents), 0) from public.bookings
                                  where event_id = p_event_id and status in ('pending', 'confirmed'))
    );
  end if;

  return jsonb_build_object(
    'financial_visible', v_fin,
    'kpi', v_kpi,
    'bookings_per_day', (select coalesce(jsonb_agg(jsonb_build_object('day', d, 'bookings', n, 'participants', pcount) order by d), '[]'::jsonb)
        from (select (b.created_at at time zone e.timezone)::date as d, count(*) as n, sum(b.seats_count) as pcount
                from public.bookings b join public.events e on e.id = b.event_id
               where b.event_id = p_event_id group by 1) x),
    'category_split', (select coalesce(jsonb_agg(jsonb_build_object('code', code, 'label', label, 'participants', n)), '[]'::jsonb)
        from (select b.ticket_type_snapshot ->> 'category_code' as code, b.ticket_type_snapshot ->> 'category_label' as label,
                     sum(b.seats_count) as n
                from public.bookings b where b.event_id = p_event_id and b.status in ('pending', 'confirmed') group by 1, 2) x),
    'pass_split', (select coalesce(jsonb_agg(jsonb_build_object('code', code, 'name', name, 'bookings', n)), '[]'::jsonb)
        from (select b.ticket_type_snapshot ->> 'code' as code, b.ticket_type_snapshot ->> 'name' as name, count(*) as n
                from public.bookings b where b.event_id = p_event_id and b.status in ('pending', 'confirmed') group by 1, 2) x),
    'method_split', (select coalesce(jsonb_agg(jsonb_build_object('method', m, 'label', public.payment_method_label(m), 'bookings', n)), '[]'::jsonb)
        from (select b.payment_method as m, count(*) as n from public.bookings b
               where b.event_id = p_event_id and b.status in ('pending', 'confirmed') group by 1) x),
    'payments_per_day', case when v_fin then (select coalesce(jsonb_agg(jsonb_build_object('day', d, 'amount_cents', a) order by d), '[]'::jsonb)
        from (select (p.validated_at at time zone e.timezone)::date as d,
                     sum(case when p.kind = 'refund' then -p.amount_cents else p.amount_cents end) as a
                from public.payments p join public.events e on e.id = p.event_id
               where p.event_id = p_event_id and p.status = 'validated' group by 1) x) end,
    'room_fill', (select coalesce(jsonb_agg(jsonb_build_object('code', r.code, 'name', r.name, 'capacity', r.capacity,
        'temporary', (select count(*) from public.seat_assignments sa join public.seats s on s.id = sa.seat_id where s.room_id = r.id and sa.status = 'temporary'),
        'confirmed', (select count(*) from public.seat_assignments sa join public.seats s on s.id = sa.seat_id where s.room_id = r.id and sa.status = 'confirmed'),
        'present', (select count(*) from public.checkins ci where ci.room_id = r.id and ci.status = 'active'))
        order by r.fill_order), '[]'::jsonb) from public.rooms r where r.event_id = p_event_id and r.is_active),
    'checkins_timeline', (select coalesce(jsonb_agg(jsonb_build_object('t', t, 'count', n) order by t), '[]'::jsonb)
        from (select to_timestamp(floor(extract(epoch from ci.checked_in_at) / 900) * 900) as t, count(*) as n
                from public.checkins ci where ci.event_id = p_event_id and ci.status = 'active' group by 1) x)
  );
end;
$$;

-- --------------------------------------------------------------- Rapports ---
create or replace function public.admin_report(p_event_id uuid, p_kind text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_rows jsonb;
  v_cols jsonb;
  v_title text;
begin
  if p_kind in ('payments_validated', 'payments_pending', 'financial') then
    perform public.require_permission('reports.financial');
  else
    perform public.require_permission('reports.read');
  end if;

  if p_kind in ('participants_all', 'participants_students', 'participants_staff', 'by_institution', 'by_room', 'by_table',
                'seating_plan', 'attendance', 'absent') then
    v_title := case p_kind
      when 'participants_all' then 'Liste générale des participants'
      when 'participants_students' then 'Liste des étudiants'
      when 'participants_staff' then 'Liste des membres de l''administration'
      when 'by_institution' then 'Participants par établissement'
      when 'by_room' then 'Participants par salle'
      when 'by_table' then 'Participants par table'
      when 'seating_plan' then 'Plan de placement'
      when 'attendance' then 'Rapport de présence'
      when 'absent' then 'Participants absents' end;
    v_cols := '[{"key":"last_name","label":"Nom"},{"key":"first_name","label":"Prénom"},{"key":"category","label":"Catégorie"},
                {"key":"institution","label":"Établissement"},{"key":"campus","label":"Campus"},{"key":"detail","label":"Classe / fonction"},
                {"key":"pass","label":"Pass"},{"key":"reference","label":"Réservation"},{"key":"booking_status","label":"Statut"},
                {"key":"room","label":"Salle"},{"key":"table","label":"Table / rangée"},{"key":"seat","label":"Siège"},
                {"key":"email","label":"E-mail"},{"key":"phone","label":"Téléphone"},{"key":"present","label":"Présent"},
                {"key":"checked_in_at","label":"Heure d''arrivée"}]'::jsonb;
    select coalesce(jsonb_agg(row order by sort_key), '[]'::jsonb) into v_rows from (
      select jsonb_build_object(
               'last_name', p.last_name, 'first_name', p.first_name, 'category', c.label, 'institution', p.institution,
               'campus', p.campus, 'detail', coalesce(p.class_name, p.job_title), 'pass', b.ticket_type_snapshot ->> 'name',
               'reference', b.reference, 'booking_status', b.status, 'room', r.name, 'table', t.label, 'seat', s.code,
               'email', p.email, 'phone', p.phone, 'present', case when ci.id is not null then 'Oui' else 'Non' end,
               'checked_in_at', to_char(ci.checked_in_at at time zone e.timezone, 'DD/MM/YYYY HH24:MI')) as row,
             case when p_kind in ('by_room', 'by_table', 'seating_plan') then coalesce(r.code, 'ZZZ') || coalesce(t.label, '') || lpad(coalesce(s.seat_number, 0)::text, 3, '0')
                  when p_kind = 'by_institution' then lower(coalesce(p.institution, 'zzz')) || lower(p.last_name)
                  else lower(p.last_name) || ' ' || lower(p.first_name) end as sort_key
        from public.participants p
        join public.participant_categories c on c.id = p.category_id
        join public.bookings b on b.id = p.booking_id
        join public.events e on e.id = b.event_id
        left join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
        left join public.seats s on s.id = sa.seat_id
        left join public.room_tables t on t.id = s.table_id
        left join public.rooms r on r.id = s.room_id
        left join public.checkins ci on ci.participant_id = p.id and ci.status = 'active'
       where p.event_id = p_event_id
         and case p_kind
               when 'participants_students' then b.status in ('pending', 'confirmed') and c.code = 'student'
               when 'participants_staff' then b.status in ('pending', 'confirmed') and c.code = 'staff'
               when 'attendance' then b.status = 'confirmed' and ci.id is not null
               when 'absent' then b.status = 'confirmed' and ci.id is null
               when 'seating_plan' then b.status in ('pending', 'confirmed') and s.id is not null
               else b.status in ('pending', 'confirmed') end
    ) x;
  elsif p_kind in ('payments_validated', 'payments_pending') then
    v_title := case p_kind when 'payments_validated' then 'Paiements validés' else 'Paiements en attente' end;
    v_cols := '[{"key":"reference","label":"Réservation"},{"key":"name","label":"Participant principal"},{"key":"kind","label":"Type"},
                {"key":"method","label":"Moyen"},{"key":"amount","label":"Montant (€)"},{"key":"transaction_reference","label":"Référence transaction"},
                {"key":"declared_at","label":"Déclaré le"},{"key":"validated_at","label":"Validé le"},{"key":"validated_by","label":"Validé par"}]'::jsonb;
    if p_kind = 'payments_validated' then
      select coalesce(jsonb_agg(jsonb_build_object(
          'reference', b.reference, 'name', p1.first_name || ' ' || p1.last_name,
          'kind', case pay.kind when 'refund' then 'Remboursement' else 'Paiement' end,
          'method', public.payment_method_label(pay.method),
          'amount', round((case when pay.kind = 'refund' then -pay.amount_cents else pay.amount_cents end) / 100.0, 2),
          'transaction_reference', pay.transaction_reference,
          'declared_at', to_char(pay.declared_at at time zone e.timezone, 'DD/MM/YYYY HH24:MI'),
          'validated_at', to_char(pay.validated_at at time zone e.timezone, 'DD/MM/YYYY HH24:MI'),
          'validated_by', (select coalesce(full_name, email) from public.profiles where id = coalesce(pay.validated_by, pay.recorded_by))
        ) order by pay.validated_at), '[]'::jsonb) into v_rows
        from public.payments pay join public.bookings b on b.id = pay.booking_id join public.events e on e.id = b.event_id
        left join public.participants p1 on p1.booking_id = b.id and p1.position = 1
       where pay.event_id = p_event_id and pay.status = 'validated';
    else
      select coalesce(jsonb_agg(jsonb_build_object(
          'reference', b.reference, 'name', p1.first_name || ' ' || p1.last_name, 'kind', 'Reste à payer',
          'method', public.payment_method_label(b.payment_method),
          'amount', round(greatest(b.total_cents - (b.amount_paid_cents - b.amount_refunded_cents), 0) / 100.0, 2),
          'transaction_reference', (select string_agg(transaction_reference, ', ') from public.payments where booking_id = b.id and status = 'declared'),
          'declared_at', to_char(b.created_at at time zone e.timezone, 'DD/MM/YYYY HH24:MI'), 'validated_at', null,
          'validated_by', case b.payment_status when 'verifying' then 'À vérifier' when 'partially_paid' then 'Partiel' else 'Non payé' end
        ) order by b.created_at), '[]'::jsonb) into v_rows
        from public.bookings b join public.events e on e.id = b.event_id
        left join public.participants p1 on p1.booking_id = b.id and p1.position = 1
       where b.event_id = p_event_id and b.status = 'pending' and b.payment_status <> 'paid';
    end if;
  elsif p_kind = 'financial' then
    v_title := 'Rapport financier';
    v_cols := '[{"key":"label","label":"Indicateur"},{"key":"value","label":"Valeur"}]'::jsonb;
    select jsonb_build_array(
      jsonb_build_object('label', 'Montant attendu (réservations actives)', 'value', public.format_cents(coalesce(sum(b.total_cents) filter (where b.status in ('pending', 'confirmed')), 0))),
      jsonb_build_object('label', 'Encaissé net', 'value', public.format_cents((select coalesce(sum(case when kind = 'refund' then -amount_cents else amount_cents end), 0)
                                                                              from public.payments where event_id = p_event_id and status = 'validated'))),
      jsonb_build_object('label', 'Remboursé', 'value', public.format_cents((select coalesce(sum(amount_cents), 0) from public.payments
                                                                           where event_id = p_event_id and status = 'validated' and kind = 'refund'))),
      jsonb_build_object('label', 'Reste à encaisser', 'value', public.format_cents(coalesce(sum(greatest(b.total_cents - (b.amount_paid_cents - b.amount_refunded_cents), 0))
                                                                                  filter (where b.status in ('pending', 'confirmed')), 0))),
      jsonb_build_object('label', 'Paiements déclarés à vérifier', 'value', (select count(*) from public.payments where event_id = p_event_id and status = 'declared')::text)
    ) || coalesce((select jsonb_agg(jsonb_build_object('label', 'Encaissé — ' || public.payment_method_label(method),
                                                       'value', public.format_cents(net)) order by method)
                     from (select method, sum(case when kind = 'refund' then -amount_cents else amount_cents end) as net
                             from public.payments where event_id = p_event_id and status = 'validated' group by method) m), '[]'::jsonb)
      || coalesce((select jsonb_agg(jsonb_build_object('label', 'Ventes — ' || pname, 'value', n || ' réservation(s) — ' || public.format_cents(amount)) order by pname)
                     from (select b2.ticket_type_snapshot ->> 'name' || ' (' || (b2.ticket_type_snapshot ->> 'category_label') || ')' as pname,
                                  count(*) as n, sum(b2.total_cents) as amount
                             from public.bookings b2 where b2.event_id = p_event_id and b2.status in ('pending', 'confirmed') group by 1) t), '[]'::jsonb)
      into v_rows
      from public.bookings b where b.event_id = p_event_id;
  elsif p_kind = 'final_summary' then
    v_title := 'Rapport final de l''événement';
    v_cols := '[{"key":"label","label":"Indicateur"},{"key":"value","label":"Valeur"}]'::jsonb;
    with d as (select public.admin_dashboard(p_event_id) -> 'kpi' as k)
    select jsonb_build_array(
      jsonb_build_object('label', 'Capacité totale', 'value', k ->> 'capacity_total'),
      jsonb_build_object('label', 'Réservations confirmées', 'value', k -> 'bookings_by_status' ->> 'confirmed'),
      jsonb_build_object('label', 'Participants confirmés', 'value', k ->> 'participants_confirmed'),
      jsonb_build_object('label', 'Participants présents', 'value', k ->> 'present'),
      jsonb_build_object('label', 'Taux de remplissage (%)', 'value', k ->> 'fill_rate'),
      jsonb_build_object('label', 'Taux de présence (%)', 'value', k ->> 'attendance_rate'),
      jsonb_build_object('label', 'Réservations annulées', 'value', k -> 'bookings_by_status' ->> 'cancelled'),
      jsonb_build_object('label', 'Réservations expirées', 'value', k -> 'bookings_by_status' ->> 'expired'),
      jsonb_build_object('label', 'Billets actifs', 'value', k ->> 'tickets_active'),
      jsonb_build_object('label', 'Encaissé net', 'value', case when k ? 'revenue_confirmed_cents' then public.format_cents((k ->> 'revenue_confirmed_cents')::bigint) else 'Non autorisé' end)
    ) into v_rows from d;
  else
    perform public.raise_app_error('INVALID_REPORT', 'Rapport inconnu.');
  end if;

  perform public.log_audit(p_event_id, 'reports.generated', 'event', p_event_id, jsonb_build_object('kind', p_kind));
  return jsonb_build_object('kind', p_kind, 'title', v_title, 'columns', v_cols, 'rows', v_rows, 'generated_at', now());
end;
$$;

-- -------------------------------------------------------------- Paramètres --
create or replace function public.admin_get_settings(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('event.manage');
  return jsonb_build_object(
    'event', (select to_jsonb(e) from public.events e where e.id = p_event_id),
    'settings', (select coalesce(jsonb_object_agg(s.key, s.value), '{}'::jsonb) from public.settings s where s.event_id = p_event_id),
    'categories', (select coalesce(jsonb_agg(to_jsonb(c) order by c.sort_order), '[]'::jsonb) from public.participant_categories c where c.event_id = p_event_id),
    'ticket_types', (select coalesce(jsonb_agg(to_jsonb(t) || jsonb_build_object('category_code', c.code, 'category_label', c.label)
                                              order by c.sort_order, t.sort_order), '[]'::jsonb)
                       from public.ticket_types t join public.participant_categories c on c.id = t.category_id where t.event_id = p_event_id)
  );
end;
$$;

create or replace function public.admin_update_event(p_event_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_e public.events;
  v_allowed text[] := array['name', 'organization_name', 'description', 'status', 'timezone', 'starts_at', 'ends_at', 'doors_open_at',
    'venue_name', 'address', 'dress_code', 'access_conditions', 'participation_terms', 'contact_email', 'contact_phone', 'logo_url',
    'poster_url', 'booking_opens_at', 'booking_closes_at', 'hold_duration_hours', 'payment_reminder_hours_before_expiry',
    'event_reminder_hours_before', 'thank_you_delay_hours', 'max_active_bookings_per_email', 'placement_strategy',
    'admin_share_percent', 'admin_priority_release_at', 'data_retention_days', 'terms_version', 'waitlist_auto_offer'];
  v_key text;
begin
  perform public.require_permission('event.manage');
  for v_key in select jsonb_object_keys(p_data) loop
    if not (v_key = any (v_allowed)) then
      perform public.raise_app_error('INVALID_PAYLOAD', format('Champ non modifiable : %s', v_key));
    end if;
  end loop;
  select * into v_e from public.events where id = p_event_id for update;
  if not found then
    perform public.raise_app_error('EVENT_NOT_FOUND', 'Événement introuvable.');
  end if;
  -- jsonb_populate_record applique le typage et les contraintes de la table
  v_e := jsonb_populate_record(v_e, p_data);
  update public.events set
    name = v_e.name, organization_name = v_e.organization_name, description = v_e.description, status = v_e.status,
    timezone = v_e.timezone, starts_at = v_e.starts_at, ends_at = v_e.ends_at, doors_open_at = v_e.doors_open_at,
    venue_name = v_e.venue_name, address = v_e.address, dress_code = v_e.dress_code, access_conditions = v_e.access_conditions,
    participation_terms = v_e.participation_terms, contact_email = v_e.contact_email, contact_phone = v_e.contact_phone,
    logo_url = v_e.logo_url, poster_url = v_e.poster_url, booking_opens_at = v_e.booking_opens_at,
    booking_closes_at = v_e.booking_closes_at, hold_duration_hours = v_e.hold_duration_hours,
    payment_reminder_hours_before_expiry = v_e.payment_reminder_hours_before_expiry,
    event_reminder_hours_before = v_e.event_reminder_hours_before, thank_you_delay_hours = v_e.thank_you_delay_hours,
    max_active_bookings_per_email = v_e.max_active_bookings_per_email, placement_strategy = v_e.placement_strategy,
    admin_share_percent = v_e.admin_share_percent, admin_priority_release_at = v_e.admin_priority_release_at,
    data_retention_days = v_e.data_retention_days, terms_version = v_e.terms_version, waitlist_auto_offer = v_e.waitlist_auto_offer
  where id = p_event_id
  returning * into v_e;
  perform public.log_audit(p_event_id, 'event.updated', 'event', p_event_id,
    jsonb_build_object('fields', (select jsonb_agg(k) from jsonb_object_keys(p_data) k)));
  return to_jsonb(v_e);
end;
$$;

create or replace function public.admin_update_setting(p_event_id uuid, p_key text, p_value jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_public boolean;
begin
  perform public.require_permission('event.manage');
  if p_key not in ('payment.methods', 'legal', 'faq') then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Paramètre inconnu.');
  end if;
  if jsonb_typeof(p_value) not in ('object', 'array') then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Valeur invalide.');
  end if;
  if p_key = 'payment.methods' then
    if exists (select 1 from jsonb_object_keys(p_value) k where k not in ('wero', 'paypal', 'bank_transfer', 'cash')) then
      perform public.raise_app_error('INVALID_PAYLOAD', 'Moyen de paiement inconnu.');
    end if;
  end if;
  v_public := p_key in ('payment.methods', 'legal', 'faq');
  insert into public.settings (event_id, key, value, is_public, updated_by)
  values (p_event_id, p_key, p_value, v_public, auth.uid())
  on conflict (coalesce(event_id, '00000000-0000-0000-0000-000000000000'::uuid), key)
  do update set value = excluded.value, updated_by = excluded.updated_by;
  perform public.log_audit(p_event_id, 'settings.updated', 'event', p_event_id, jsonb_build_object('key', p_key));
  return jsonb_build_object('ok', true);
end;
$$;

-- Modification d'un tarif : s'applique uniquement aux nouvelles réservations
-- (les réservations existantes conservent l'instantané de leur pass).
create or replace function public.admin_update_ticket_type(p_ticket_type_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_old public.ticket_types;
  v_new public.ticket_types;
begin
  perform public.require_permission('event.manage');
  select * into v_old from public.ticket_types where id = p_ticket_type_id for update;
  if not found then
    perform public.raise_app_error('TICKET_TYPE_NOT_FOUND', 'Pass introuvable.');
  end if;
  update public.ticket_types set
    name = coalesce(public.clean_text(p_data ->> 'name', 80), name),
    description = case when p_data ? 'description' then public.clean_text(p_data ->> 'description', 500) else description end,
    price_cents = coalesce((p_data ->> 'price_cents')::int, price_cents),
    is_active = coalesce((p_data ->> 'is_active')::boolean, is_active),
    sort_order = coalesce((p_data ->> 'sort_order')::int, sort_order)
  where id = p_ticket_type_id
  returning * into v_new;
  perform public.log_audit(v_old.event_id, 'pricing.updated', 'ticket_type', p_ticket_type_id,
    jsonb_build_object('old_price_cents', v_old.price_cents, 'new_price_cents', v_new.price_cents,
                       'old_active', v_old.is_active, 'new_active', v_new.is_active));
  return to_jsonb(v_new);
end;
$$;

create or replace function public.admin_update_category(p_category_id uuid, p_data jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_c public.participant_categories;
begin
  perform public.require_permission('event.manage');
  update public.participant_categories set
    label = coalesce(public.clean_text(p_data ->> 'label', 80), label),
    description = case when p_data ? 'description' then public.clean_text(p_data ->> 'description', 500) else description end,
    requires_verification = coalesce((p_data ->> 'requires_verification')::boolean, requires_verification),
    is_active = coalesce((p_data ->> 'is_active')::boolean, is_active)
  where id = p_category_id
  returning * into v_c;
  perform public.log_audit(v_c.event_id, 'category.updated', 'category', p_category_id, p_data);
  return to_jsonb(v_c);
end;
$$;

-- ---------------------------------------------------- Utilisateurs / RBAC ---
create or replace function public.admin_list_users()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('users.manage');
  return jsonb_build_object(
    'users', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', pr.id, 'email', pr.email, 'full_name', pr.full_name, 'is_active', pr.is_active,
        'created_at', pr.created_at, 'last_seen_at', pr.last_seen_at,
        'roles', (select coalesce(jsonb_agg(r.code order by r.sort_order), '[]'::jsonb)
                    from public.user_roles ur join public.roles r on r.id = ur.role_id where ur.user_id = pr.id)
      ) order by pr.created_at), '[]'::jsonb) from public.profiles pr),
    'roles', (select coalesce(jsonb_agg(jsonb_build_object(
        'code', r.code, 'name', r.name, 'description', r.description, 'is_system', r.is_system,
        'permissions', (select coalesce(jsonb_agg(rp.permission_code order by rp.permission_code), '[]'::jsonb)
                          from public.role_permissions rp where rp.role_id = r.id)
      ) order by r.sort_order), '[]'::jsonb) from public.roles r),
    'permissions', (select coalesce(jsonb_agg(to_jsonb(p) order by p.category, p.code), '[]'::jsonb) from public.permissions p)
  );
end;
$$;

create or replace function public.count_active_super_admins(p_excluding uuid default null)
returns int
language sql
stable
security definer
set search_path = public, extensions
as $$
  select count(distinct ur.user_id)::int from public.user_roles ur
    join public.roles r on r.id = ur.role_id join public.profiles pr on pr.id = ur.user_id
   where r.code = 'super_admin' and pr.is_active and (p_excluding is null or ur.user_id <> p_excluding)
$$;

create or replace function public.admin_set_user_roles(p_user_id uuid, p_role_codes text[])
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('users.manage');
  if not exists (select 1 from public.profiles where id = p_user_id) then
    perform public.raise_app_error('USER_NOT_FOUND', 'Utilisateur introuvable.');
  end if;
  if exists (select 1 from unnest(p_role_codes) c where c not in (select code from public.roles)) then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Rôle inconnu.');
  end if;
  if not ('super_admin' = any (p_role_codes)) and public.count_active_super_admins(p_user_id) = 0 then
    perform public.raise_app_error('LAST_SUPER_ADMIN', 'Impossible de retirer le dernier super administrateur actif.');
  end if;
  delete from public.user_roles where user_id = p_user_id;
  insert into public.user_roles (user_id, role_id, granted_by)
  select p_user_id, r.id, auth.uid() from public.roles r where r.code = any (p_role_codes);
  insert into public.audit_logs (actor_id, actor_label, action, entity_type, entity_id, details)
  values (auth.uid(), public.actor_label(), 'users.roles_updated', 'profile', p_user_id, jsonb_build_object('roles', p_role_codes));
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_set_user_active(p_user_id uuid, p_active boolean)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('users.manage');
  if p_user_id = auth.uid() and not p_active then
    perform public.raise_app_error('SELF_DEACTIVATION', 'Vous ne pouvez pas désactiver votre propre compte.');
  end if;
  if not p_active and public.count_active_super_admins(p_user_id) = 0
     and exists (select 1 from public.user_roles ur join public.roles r on r.id = ur.role_id where ur.user_id = p_user_id and r.code = 'super_admin') then
    perform public.raise_app_error('LAST_SUPER_ADMIN', 'Impossible de désactiver le dernier super administrateur actif.');
  end if;
  update public.profiles set is_active = p_active where id = p_user_id;
  insert into public.audit_logs (actor_id, actor_label, action, entity_type, entity_id, details)
  values (auth.uid(), public.actor_label(), case when p_active then 'users.activated' else 'users.deactivated' end, 'profile', p_user_id, '{}'::jsonb);
  return jsonb_build_object('ok', true);
end;
$$;

create or replace function public.admin_update_profile(p_user_id uuid, p_full_name text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if p_user_id <> auth.uid() then
    perform public.require_permission('users.manage');
  end if;
  update public.profiles set full_name = public.clean_text(p_full_name, 120) where id = p_user_id;
  return jsonb_build_object('ok', true);
end;
$$;

-- Personnalisation des permissions d'un rôle (hors super administrateur)
create or replace function public.admin_set_role_permissions(p_role_code text, p_permissions text[])
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_role uuid;
begin
  perform public.require_permission('users.manage');
  if p_role_code = 'super_admin' then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Les permissions du super administrateur ne sont pas modifiables.');
  end if;
  select id into v_role from public.roles where code = p_role_code;
  if v_role is null then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Rôle inconnu.');
  end if;
  if exists (select 1 from unnest(p_permissions) c where c not in (select code from public.permissions)) then
    perform public.raise_app_error('INVALID_PAYLOAD', 'Permission inconnue.');
  end if;
  delete from public.role_permissions where role_id = v_role;
  insert into public.role_permissions (role_id, permission_code) select v_role, unnest(p_permissions);
  insert into public.audit_logs (actor_id, actor_label, action, entity_type, entity_id, details)
  values (auth.uid(), public.actor_label(), 'users.role_permissions_updated', 'role', v_role,
          jsonb_build_object('role', p_role_code, 'permissions', p_permissions));
  return jsonb_build_object('ok', true);
end;
$$;

-- ------------------------------------------------------------------ Audit ---
create or replace function public.admin_list_audit(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := nullif(btrim(p_params ->> 'search'), '');
  v_limit int := least(greatest(coalesce((p_params ->> 'limit')::int, 50), 1), 500);
  v_offset int := greatest(coalesce((p_params ->> 'offset')::int, 0), 0);
  v_result jsonb;
begin
  perform public.require_permission('audit.read');
  with base as (
    select a.*, case when a.entity_type = 'booking' then (select reference from public.bookings where id = a.entity_id) end as booking_reference
      from public.audit_logs a
     where (a.event_id = p_event_id or a.event_id is null)
       and (p_params ->> 'action' is null or a.action like (p_params ->> 'action') || '%')
       and (v_search is null or a.actor_label ilike '%' || v_search || '%' or a.action ilike '%' || v_search || '%'
            or exists (select 1 from public.bookings b where b.id = a.entity_id and b.reference ilike '%' || v_search || '%'))
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'rows', coalesce((select jsonb_agg(to_jsonb(x) order by x.created_at desc, x.id desc)
                        from (select * from base order by created_at desc, id desc limit v_limit offset v_offset) x), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$$;


-- ==================================================================
-- 20261209001200_automation_gdpr.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 012 : automatisations idempotentes et RGPD
-- Toutes les tâches peuvent être relancées sans effet de bord (clés
-- d'idempotence des e-mails, transitions conditionnelles).
-- =============================================================================

-- File des fichiers à supprimer du stockage (traitée par l'Edge Function « scheduler »)
create table public.storage_deletions (
  id uuid primary key default gen_random_uuid(),
  bucket text not null,
  path text not null,
  reason text,
  created_at timestamptz not null default now(),
  done_at timestamptz,
  unique (bucket, path)
);
alter table public.storage_deletions enable row level security;

-- Expiration des réservations non payées (jamais si paiement en vérification
-- ou partiellement encaissé : ces cas sont signalés aux gestionnaires).
create or replace function public.job_expire_bookings()
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b record;
  v_expired int := 0;
  v_flagged int := 0;
begin
  for v_b in
    select id, payment_status from public.bookings
     where status = 'pending' and expires_at is not null and expires_at < now()
     order by expires_at
     for update skip locked
  loop
    if v_b.payment_status in ('unpaid', 'refused') then
      perform public.close_booking(v_b.id, 'expired', 'Délai de paiement dépassé', true);
      v_expired := v_expired + 1;
    elsif v_b.payment_status in ('verifying', 'partially_paid') then
      update public.bookings set needs_attention = true,
             attention_reason = 'Délai dépassé : paiement en cours de vérification ou partiel (réservation protégée).'
       where id = v_b.id and not needs_attention;
      if found then
        v_flagged := v_flagged + 1;
      end if;
    end if;
  end loop;
  return jsonb_build_object('expired', v_expired, 'flagged', v_flagged);
end;
$$;

create or replace function public.job_payment_reminders()
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b record;
  v_count int := 0;
begin
  for v_b in
    select b.id, b.expires_at from public.bookings b join public.events e on e.id = b.event_id
     where b.status = 'pending' and b.payment_status in ('unpaid', 'refused', 'partially_paid')
       and b.expires_at is not null and b.expires_at > now()
       and b.expires_at <= now() + make_interval(hours => e.payment_reminder_hours_before_expiry)
       and e.payment_reminder_hours_before_expiry > 0
  loop
    v_count := v_count + public.enqueue_booking_email(v_b.id, 'payment_reminder',
      'payment_reminder:' || v_b.id || ':' || floor(extract(epoch from v_b.expires_at))::bigint);
  end loop;
  return v_count;
end;
$$;

create or replace function public.job_event_reminders()
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b record;
  v_count int := 0;
begin
  for v_b in
    select b.id from public.bookings b join public.events e on e.id = b.event_id
     where b.status = 'confirmed' and e.starts_at is not null and e.event_reminder_hours_before > 0
       and now() >= e.starts_at - make_interval(hours => e.event_reminder_hours_before) and now() < e.starts_at
  loop
    v_count := v_count + public.enqueue_booking_email(v_b.id, 'event_reminder', 'event_reminder:' || v_b.id, '{}'::jsonb, true);
  end loop;
  return v_count;
end;
$$;

create or replace function public.job_thank_you()
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b record;
  v_count int := 0;
begin
  for v_b in
    select b.id from public.bookings b join public.events e on e.id = b.event_id
     where b.status = 'confirmed' and e.starts_at is not null
       and now() >= coalesce(e.ends_at, e.starts_at + interval '6 hours') + make_interval(hours => e.thank_you_delay_hours)
       and now() < coalesce(e.ends_at, e.starts_at + interval '6 hours') + interval '14 days'
  loop
    v_count := v_count + public.enqueue_booking_email(v_b.id, 'thank_you', 'thank_you:' || v_b.id, '{}'::jsonb, true);
  end loop;
  return v_count;
end;
$$;

-- Contrôle de cohérence du placement ; signale les anomalies
create or replace function public.placement_consistency_issues(p_event_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select coalesce(jsonb_agg(i), '[]'::jsonb) from (
    -- Participant d'une réservation confirmée sans placement confirmé
    select jsonb_build_object('type', 'confirmed_without_seat', 'booking_id', b.id, 'reference', b.reference,
                              'participant_id', p.id, 'message', 'Participant confirmé sans place confirmée') as i
      from public.participants p join public.bookings b on b.id = p.booking_id
     where b.event_id = p_event_id and b.status = 'confirmed'
       and not exists (select 1 from public.seat_assignments sa where sa.participant_id = p.id and sa.status = 'confirmed')
    union all
    -- Couple séparé (non adjacent)
    select jsonb_build_object('type', 'couple_separated', 'booking_id', b.id, 'reference', b.reference,
                              'message', 'Les deux membres du couple ne sont pas sur des sièges adjacents')
      from public.bookings b
     where b.event_id = p_event_id and b.seats_count = 2 and b.status in ('pending', 'confirmed')
       and (select count(*) from public.seat_assignments sa where sa.booking_id = b.id and sa.status <> 'released') = 2
       and not public.seats_are_adjacent(
             (select min(sa.seat_id::text)::uuid from public.seat_assignments sa where sa.booking_id = b.id and sa.status <> 'released'),
             (select max(sa.seat_id::text)::uuid from public.seat_assignments sa where sa.booking_id = b.id and sa.status <> 'released'))
    union all
    -- Attribution active sur siège non actif ou réservation close
    select jsonb_build_object('type', 'assignment_on_inactive', 'booking_id', b.id, 'reference', b.reference,
                              'seat_code', s.code, 'message', 'Place attribuée sur un siège bloqué/désactivé ou réservation close')
      from public.seat_assignments sa join public.seats s on s.id = sa.seat_id join public.bookings b on b.id = sa.booking_id
     where sa.event_id = p_event_id and sa.status <> 'released'
       and (s.state <> 'active' or b.status in ('cancelled', 'expired'))
    union all
    -- Billet actif dont le siège ne correspond plus au placement
    select jsonb_build_object('type', 'ticket_seat_mismatch', 'booking_id', t.booking_id,
                              'reference', (select reference from public.bookings where id = t.booking_id),
                              'ticket_reference', t.reference, 'message', 'Le siège imprimé sur le billet diffère du placement actuel')
      from public.tickets t
      left join public.seat_assignments sa on sa.participant_id = t.participant_id and sa.status <> 'released'
      left join public.seats s on s.id = sa.seat_id
     where t.event_id = p_event_id and t.status = 'active' and (s.code is distinct from t.snapshot ->> 'seat_code')
  ) x
$$;

create or replace function public.admin_consistency_report(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_any_permission(array['placement.read', 'bookings.read']);
  return public.placement_consistency_issues(p_event_id);
end;
$$;

create or replace function public.job_check_consistency()
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_e record;
  v_issue jsonb;
  v_count int := 0;
begin
  for v_e in select id from public.events where status in ('published', 'closed') loop
    for v_issue in select * from jsonb_array_elements(public.placement_consistency_issues(v_e.id)) loop
      update public.bookings set needs_attention = true, attention_reason = 'Placement incohérent : ' || (v_issue ->> 'message')
       where id = (v_issue ->> 'booking_id')::uuid and not needs_attention;
      if found then
        v_count := v_count + 1;
      end if;
    end loop;
  end loop;
  return v_count;
end;
$$;

-- --------------------------------------------------------------- RGPD -------
-- Anonymisation d'une réservation (droit à l'effacement / fin de conservation).
-- Les montants financiers sont conservés (obligations comptables).
create or replace function public.anonymize_booking(p_booking_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
begin
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found or v_b.anonymized_at is not null then
    return;
  end if;
  if v_b.status in ('pending', 'confirmed', 'waitlisted') then
    perform public.close_booking(p_booking_id, 'cancelled', 'Anonymisation (RGPD)', false);
  end if;
  update public.participants set first_name = 'Anonyme', last_name = 'Participant ' || position, email = null, phone = null,
         institution = null, campus = null, class_name = null, job_title = null
   where booking_id = p_booking_id;
  update public.bookings set anonymized_at = now(), user_comment = null, ip_hash = null, tracking_token = public.gen_token(24)
   where id = p_booking_id;
  update public.payments set payer_comment = null where booking_id = p_booking_id;
  update public.booking_notes set body = '[note supprimée lors de l''anonymisation]' where booking_id = p_booking_id;
  insert into public.storage_deletions (bucket, path, reason)
  select 'payment-proofs', storage_path, 'anonymisation' from public.payment_proofs where booking_id = p_booking_id
  on conflict do nothing;
  update public.payment_proofs set original_name = null where booking_id = p_booking_id;
  update public.email_jobs set to_email = 'anonymise@invalid', to_name = null, payload = '{}'::jsonb,
         status = case when status = 'pending' then 'cancelled'::public.email_job_status else status end
   where booking_id = p_booking_id;
  update public.email_logs set to_email = 'anonymise@invalid'
   where job_id in (select id from public.email_jobs where booking_id = p_booking_id);
  insert into public.audit_logs (event_id, actor_id, actor_label, action, entity_type, entity_id, details)
  values (v_b.event_id, auth.uid(), public.actor_label(), 'gdpr.anonymized', 'booking', p_booking_id, jsonb_build_object('reason', p_reason));
end;
$$;

create or replace function public.admin_anonymize_booking(p_booking_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('data.manage');
  if public.clean_text(p_reason, 300) is null then
    perform public.raise_app_error('REASON_REQUIRED', 'Précisez le fondement de la demande (ex. demande d''effacement du ...).');
  end if;
  perform public.anonymize_booking(p_booking_id, public.clean_text(p_reason, 300));
  return jsonb_build_object('ok', true);
end;
$$;

-- Droit d'accès : export de toutes les données liées à une adresse e-mail
create or replace function public.admin_export_personal_data(p_email text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_email text := public.normalize_email(p_email);
  v_result jsonb;
begin
  perform public.require_permission('data.manage');
  select jsonb_build_object(
    'email', v_email, 'generated_at', now(),
    'participants', coalesce(jsonb_agg(jsonb_build_object(
      'event', e.name, 'booking_reference', b.reference, 'booking_status', b.status, 'created_at', b.created_at,
      'first_name', p.first_name, 'last_name', p.last_name, 'email', p.email, 'phone', p.phone,
      'institution', p.institution, 'campus', p.campus, 'class_name', p.class_name, 'job_title', p.job_title,
      'pass', b.ticket_type_snapshot ->> 'name', 'total_cents', b.total_cents, 'payment_status', b.payment_status,
      'consent_accepted_at', b.consent_accepted_at, 'consent_version', b.consent_version,
      'checkin', (select ci.checked_in_at from public.checkins ci where ci.participant_id = p.id and ci.status = 'active'),
      'emails', (select coalesce(jsonb_agg(jsonb_build_object('template', j.template_code, 'sent_at', j.sent_at, 'status', j.status)), '[]'::jsonb)
                   from public.email_jobs j where j.participant_id = p.id)
    )), '[]'::jsonb))
    into v_result
    from public.participants p join public.bookings b on b.id = p.booking_id join public.events e on e.id = b.event_id
   where lower(p.email) = v_email;
  insert into public.audit_logs (actor_id, actor_label, action, entity_type, details)
  values (auth.uid(), public.actor_label(), 'gdpr.export', 'person', jsonb_build_object('email_hash', md5(coalesce(v_email, ''))));
  return v_result;
end;
$$;

create or replace function public.job_apply_retention()
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b record;
  v_count int := 0;
begin
  for v_b in
    select b.id from public.bookings b join public.events e on e.id = b.event_id
     where b.anonymized_at is null and e.starts_at is not null
       and coalesce(e.ends_at, e.starts_at) + make_interval(days => e.data_retention_days) < now()
     limit 500
  loop
    perform public.anonymize_booking(v_b.id, 'Fin de la durée de conservation');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

create or replace function public.job_purge_technical_data()
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_rl int;
begin
  delete from public.rate_limits where window_start < now() - interval '2 days';
  get diagnostics v_rl = row_count;
  return jsonb_build_object('rate_limits', v_rl);
end;
$$;

-- Point d'entrée unique des tâches planifiées (pg_cron ou Edge Function)
create or replace function public.run_maintenance()
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_result jsonb := '{}'::jsonb;
  v_e record;
begin
  v_result := v_result || jsonb_build_object('expiry', public.job_expire_bookings());
  for v_e in select id from public.events where status = 'published' loop
    perform public.process_waitlist(v_e.id);
  end loop;
  v_result := v_result || jsonb_build_object(
    'payment_reminders', public.job_payment_reminders(),
    'event_reminders', public.job_event_reminders(),
    'thank_you', public.job_thank_you(),
    'consistency_flags', public.job_check_consistency(),
    'retention', public.job_apply_retention(),
    'purge', public.job_purge_technical_data(),
    'ran_at', now()
  );
  return v_result;
end;
$$;

create or replace function public.storage_pending_deletions(p_limit int default 50)
returns jsonb
language sql
security definer
set search_path = public, extensions
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'bucket', bucket, 'path', path)), '[]'::jsonb)
    from (select * from public.storage_deletions where done_at is null order by created_at limit p_limit) x
$$;

create or replace function public.storage_mark_deleted(p_ids uuid[])
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v int;
begin
  update public.storage_deletions set done_at = now() where id = any (p_ids) and done_at is null;
  get diagnostics v = row_count;
  return v;
end;
$$;


-- ==================================================================
-- 20261209001300_reference_data.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 013 : données de référence (production)
-- Rôles, permissions, événement « Gala de Noël MBN » en BROUILLON, catégories,
-- tarifs validés, trois salles avec plans types PROVISOIRES, paramètres vides
-- à compléter, modèles d'e-mails.
-- Aucune information événementielle n'est inventée : date, lieu, coordonnées
-- de paiement et mentions légales sont laissés vides et configurables.
-- =============================================================================

-- --------------------------------------------------------- Permissions ------
insert into public.permissions (code, description, category) values
  ('dashboard.read', 'Consulter le tableau de bord et les statistiques', 'Pilotage'),
  ('reports.read', 'Consulter et exporter les rapports (listes, présence, plans)', 'Pilotage'),
  ('reports.financial', 'Consulter et exporter les rapports financiers', 'Finances'),
  ('bookings.read', 'Consulter les réservations', 'Réservations'),
  ('bookings.write', 'Créer, modifier, annuler les réservations', 'Réservations'),
  ('participants.read', 'Consulter les participants', 'Participants'),
  ('participants.write', 'Modifier les informations des participants', 'Participants'),
  ('payments.read', 'Consulter les paiements et justificatifs', 'Finances'),
  ('payments.validate', 'Valider ou refuser les paiements', 'Finances'),
  ('payments.refund', 'Enregistrer les remboursements', 'Finances'),
  ('placement.read', 'Consulter les plans de placement', 'Placement'),
  ('placement.write', 'Attribuer et modifier les places', 'Placement'),
  ('rooms.manage', 'Gérer les salles et éditer les plans', 'Placement'),
  ('tickets.read', 'Consulter et télécharger les billets', 'Billets'),
  ('tickets.issue', 'Générer, renvoyer et révoquer les billets', 'Billets'),
  ('checkin.scan', 'Scanner les billets et valider les entrées', 'Accueil'),
  ('checkin.cancel', 'Annuler un passage enregistré', 'Accueil'),
  ('communications.send', 'Envoyer des communications et consulter l''historique', 'Communications'),
  ('communications.templates', 'Modifier les modèles d''e-mails', 'Communications'),
  ('event.manage', 'Configurer l''événement, les tarifs et les paramètres', 'Administration'),
  ('users.manage', 'Gérer les utilisateurs, rôles et permissions', 'Administration'),
  ('data.manage', 'Traiter les demandes RGPD (export, anonymisation)', 'Administration'),
  ('audit.read', 'Consulter l''historique des opérations', 'Administration');

insert into public.roles (code, name, description, sort_order) values
  ('super_admin', 'Super administrateur', 'Accès complet : utilisateurs, configuration, finances, salles.', 1),
  ('ticketing_manager', 'Gestionnaire de billetterie', 'Réservations, participants, placements, billets, communications.', 2),
  ('finance_manager', 'Responsable financier', 'Vérification des justificatifs, validation des paiements, remboursements, rapports financiers.', 3),
  ('placement_manager', 'Responsable placement', 'Salles, attribution et modification des places, impression des plans.', 4),
  ('checkin_agent', 'Agent d''accueil', 'Scan des QR codes, recherche des participants, validation des entrées.', 5),
  ('observer', 'Observateur', 'Consultation des statistiques en lecture seule.', 6);

insert into public.role_permissions (role_id, permission_code)
select r.id, p.code from public.roles r cross join public.permissions p where r.code = 'super_admin';

insert into public.role_permissions (role_id, permission_code)
select r.id, x.code from public.roles r
join (values
  ('ticketing_manager', 'dashboard.read'), ('ticketing_manager', 'reports.read'), ('ticketing_manager', 'bookings.read'),
  ('ticketing_manager', 'bookings.write'), ('ticketing_manager', 'participants.read'), ('ticketing_manager', 'participants.write'),
  ('ticketing_manager', 'payments.read'), ('ticketing_manager', 'placement.read'), ('ticketing_manager', 'placement.write'),
  ('ticketing_manager', 'tickets.read'), ('ticketing_manager', 'tickets.issue'), ('ticketing_manager', 'communications.send'),
  ('ticketing_manager', 'checkin.scan'),
  ('finance_manager', 'dashboard.read'), ('finance_manager', 'reports.read'), ('finance_manager', 'reports.financial'),
  ('finance_manager', 'bookings.read'), ('finance_manager', 'participants.read'), ('finance_manager', 'payments.read'),
  ('finance_manager', 'payments.validate'), ('finance_manager', 'payments.refund'),
  ('placement_manager', 'dashboard.read'), ('placement_manager', 'reports.read'), ('placement_manager', 'participants.read'),
  ('placement_manager', 'placement.read'), ('placement_manager', 'placement.write'), ('placement_manager', 'rooms.manage'),
  ('checkin_agent', 'checkin.scan'),
  ('observer', 'dashboard.read')
) as x(role_code, code) on x.role_code = r.code;

-- Sel de pseudonymisation des adresses IP (généré, jamais exposé)
insert into public.settings (event_id, key, value, is_public)
values (null, 'security.ip_salt', jsonb_build_object('salt', public.gen_token(32)), false);

-- ----------------------------------------------------- Modèles d'e-mails ----
-- Variables disponibles : {{first_name}}, {{full_name}}, {{reference}}, {{event_name}},
-- {{event_date}}, {{event_time}}, {{doors_time}}, {{venue}}, {{address}}, {{pass_name}},
-- {{category_label}}, {{seats_count}}, {{total}}, {{amount_paid}}, {{amount_due}},
-- {{payment_method}}, {{expires_at}}, {{tracking_url}}, {{reason}}, {{contact_email}},
-- {{organization_name}}, {{dress_code}}, {{access_conditions}}, {{custom_subject}}.
-- Blocs générés (non modifiables, déjà sécurisés) : {{{participants_block}}},
-- {{{payment_instructions_block}}}, {{{tickets_block}}}, {{{placement_block}}},
-- {{{tracking_button}}}, {{{custom_message_block}}}.
create or replace function public.seed_email_templates(p_event_id uuid)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_count int;
begin
  insert into public.email_templates (event_id, code, name, description, subject, body_html, attach_tickets) values
  (p_event_id, 'booking_confirmation', 'E1 — Confirmation de réservation', 'Envoyé immédiatement après l''enregistrement.',
   'Votre réservation {{reference}} — {{event_name}}',
   '<h1>Merci {{first_name}} !</h1>
<p>Votre réservation pour le <strong>{{event_name}}</strong> est bien enregistrée.</p>
<p class="ref">Référence : <strong>{{reference}}</strong></p>
{{{participants_block}}}
<p>Montant à régler : <strong>{{total}}</strong> — moyen choisi : <strong>{{payment_method}}</strong>.</p>
{{{payment_instructions_block}}}
<p>Vos places sont réservées temporairement jusqu''au <strong>{{expires_at}}</strong>. Votre billet définitif vous sera envoyé après validation du paiement par notre équipe.</p>
{{{tracking_button}}}', false),

  (p_event_id, 'proof_received', 'E2 — Justificatif reçu', 'Confirme la réception d''un justificatif ou d''une référence de paiement.',
   'Justificatif reçu — réservation {{reference}}',
   '<h1>Justificatif bien reçu</h1>
<p>Bonjour {{first_name}},</p>
<p>Nous avons bien reçu les informations de paiement de votre réservation <strong>{{reference}}</strong>. Elles sont en cours de vérification par notre équipe.</p>
<p>Vous recevrez vos billets dès la validation du paiement.</p>
{{{tracking_button}}}', false),

  (p_event_id, 'payment_validated', 'E3 — Paiement validé', 'Confirme le paiement et transmet les billets électroniques.',
   'Paiement validé : vos billets pour le {{event_name}}',
   '<h1>Votre place est confirmée !</h1>
<p>Bonjour {{first_name}},</p>
<p>Votre paiement pour la réservation <strong>{{reference}}</strong> a été validé. Vous trouverez ci-dessous vos billets électroniques (également joints en PDF).</p>
{{{placement_block}}}
{{{tickets_block}}}
<p>Présentez le QR code de chaque billet à l''entrée, sur votre téléphone ou imprimé. Chaque participant dispose de son propre billet.</p>
<p>{{access_conditions}}</p>', true),

  (p_event_id, 'payment_correction', 'E4 — Paiement à corriger', 'Demande la correction d''une information ou d''un justificatif.',
   'Action requise : paiement de votre réservation {{reference}}',
   '<h1>Une correction est nécessaire</h1>
<p>Bonjour {{first_name}},</p>
<p>Nous n''avons pas pu valider le paiement de votre réservation <strong>{{reference}}</strong> :</p>
<blockquote>{{reason}}</blockquote>
<p>Merci de transmettre une information ou un justificatif corrigé depuis votre espace de suivi.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}', false),

  (p_event_id, 'payment_reminder', 'E5 — Rappel de paiement', 'Rappel automatique avant l''expiration de la réservation.',
   'Rappel : finalisez le paiement de votre réservation {{reference}}',
   '<h1>N''oubliez pas votre paiement</h1>
<p>Bonjour {{first_name}},</p>
<p>Il reste <strong>{{amount_due}}</strong> à régler pour votre réservation <strong>{{reference}}</strong>. Sans paiement avant le <strong>{{expires_at}}</strong>, vos places seront libérées.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}', false),

  (p_event_id, 'placement_changed', 'E6 — Modification de placement', 'Communique les nouvelles informations de salle, table et siège.',
   'Mise à jour de votre placement — {{event_name}}',
   '<h1>Votre placement a été mis à jour</h1>
<p>Bonjour {{first_name}},</p>
<p>L''organisation a modifié le placement de votre réservation <strong>{{reference}}</strong>. Voici vos nouvelles informations :</p>
{{{placement_block}}}
<p><strong>Important :</strong> les billets précédents ne sont plus valables. Utilisez uniquement les nouveaux billets ci-dessous.</p>
{{{tickets_block}}}', true),

  (p_event_id, 'event_reminder', 'E7 — Rappel événementiel', 'Informations pratiques avant l''événement.',
   'Rappel : le {{event_name}} approche',
   '<h1>Le grand soir approche !</h1>
<p>Bonjour {{first_name}},</p>
<p>Nous avons hâte de vous accueillir au <strong>{{event_name}}</strong> le <strong>{{event_date}}</strong> à <strong>{{event_time}}</strong>.</p>
<p>Lieu : {{venue}} — {{address}}<br>Ouverture des portes : {{doors_time}}<br>Tenue : {{dress_code}}</p>
{{{placement_block}}}
{{{tickets_block}}}
<p>{{access_conditions}}</p>', true),

  (p_event_id, 'booking_cancelled', 'E8a — Annulation', 'Informe de l''annulation d''une réservation.',
   'Annulation de votre réservation {{reference}}',
   '<h1>Réservation annulée</h1>
<p>Bonjour {{first_name}},</p>
<p>Votre réservation <strong>{{reference}}</strong> pour le {{event_name}} a été annulée.</p>
<blockquote>{{reason}}</blockquote>
<p>Les billets associés ne sont plus valables. Pour toute question, contactez-nous : {{contact_email}}.</p>', false),

  (p_event_id, 'booking_expired', 'E8b — Expiration', 'Informe de l''expiration d''une réservation non payée.',
   'Expiration de votre réservation {{reference}}',
   '<h1>Réservation expirée</h1>
<p>Bonjour {{first_name}},</p>
<p>Faute de paiement dans le délai imparti, votre réservation <strong>{{reference}}</strong> a expiré et les places ont été libérées.</p>
<p>Si vous avez effectué un paiement, contactez-nous rapidement : {{contact_email}}.</p>', false),

  (p_event_id, 'thank_you', 'E9 — Remerciement', 'Message envoyé après l''événement.',
   'Merci pour votre présence au {{event_name}}',
   '<h1>Merci !</h1>
<p>Bonjour {{first_name}},</p>
<p>Toute l''équipe de {{organization_name}} vous remercie d''avoir participé au <strong>{{event_name}}</strong>. Nous espérons que vous avez passé une excellente soirée.</p>
<p>Belles fêtes de fin d''année !</p>', false),

  (p_event_id, 'tracking_link', 'Lien de suivi', 'Renvoi du lien sécurisé de suivi à la demande du participant.',
   'Votre lien de suivi — réservation {{reference}}',
   '<h1>Votre lien de suivi</h1>
<p>Bonjour {{first_name}},</p>
<p>Voici le lien sécurisé permettant de suivre votre réservation <strong>{{reference}}</strong>. Les liens envoyés précédemment ne sont plus valables.</p>
{{{tracking_button}}}
<p>Si vous n''êtes pas à l''origine de cette demande, ignorez ce message.</p>', false),

  (p_event_id, 'waitlist_joined', 'Liste d''attente — inscription', 'Confirme l''inscription en liste d''attente.',
   'Inscription en liste d''attente — {{event_name}}',
   '<h1>Vous êtes sur liste d''attente</h1>
<p>Bonjour {{first_name}},</p>
<p>Il n''y a plus de place compatible disponible pour le moment. Votre demande <strong>{{reference}}</strong> est inscrite sur liste d''attente.</p>
<p>Nous vous écrirons dès qu''une place se libère. <strong>N''effectuez aucun paiement avant cette confirmation.</strong></p>
{{{tracking_button}}}', false),

  (p_event_id, 'waitlist_offer', 'Liste d''attente — place disponible', 'Une place s''est libérée : instructions de paiement.',
   'Une place s''est libérée pour le {{event_name}}',
   '<h1>Bonne nouvelle !</h1>
<p>Bonjour {{first_name}},</p>
<p>Une place s''est libérée : votre réservation <strong>{{reference}}</strong> est désormais en attente de paiement, jusqu''au <strong>{{expires_at}}</strong>.</p>
<p>Montant : <strong>{{total}}</strong> — moyen choisi : <strong>{{payment_method}}</strong>.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}', false),

  (p_event_id, 'tickets_resend', 'Envoi des billets', 'Renvoi ou nouvelle émission des billets.',
   'Vos billets — {{event_name}}',
   '<h1>Vos billets</h1>
<p>Bonjour {{first_name}},</p>
<p>Voici vos billets à jour pour le <strong>{{event_name}}</strong> (réservation {{reference}}). Seule la dernière version de chaque billet est valable.</p>
{{{placement_block}}}
{{{tickets_block}}}', true),

  (p_event_id, 'custom_message', 'Message libre', 'Communication groupée rédigée par l''équipe.',
   '{{custom_subject}}',
   '<p>Bonjour {{first_name}},</p>
{{{custom_message_block}}}
<p>L''équipe {{organization_name}}</p>', false)
  on conflict (event_id, code) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- -------------------------------------------------------------- Événement ---
do $$
declare
  v_event uuid;
  v_student uuid;
  v_staff uuid;
  v_room uuid;
begin
  insert into public.events (slug, name, organization_name, description, status)
  values ('gala-noel-mbn', 'Gala de Noël MBN', 'MBN Global Education',
          'Une soirée d''exception pour célébrer ensemble la fin d''année.', 'draft')
  returning id into v_event;

  insert into public.participant_categories (event_id, code, label, description, requires_verification, sort_order)
  values (v_event, 'student', 'Étudiant', 'Étudiant(e) d''un établissement du réseau MBN.', false, 1)
  returning id into v_student;
  insert into public.participant_categories (event_id, code, label, description, requires_verification, sort_order)
  values (v_event, 'staff', 'Membre de l''administration', 'Personnel administratif ou pédagogique. Appartenance vérifiée par un gestionnaire.', true, 2)
  returning id into v_staff;
  insert into public.participant_categories (event_id, code, label, description, requires_verification, sort_order)
  values (v_event, 'guest', 'Invité(e) extérieur(e)', 'Accompagnant(e) d''un pass couple, extérieur(e) au réseau MBN.', false, 3);

  insert into public.ticket_types (event_id, category_id, code, name, description, price_cents, seats_count, sort_order) values
    (v_event, v_student, 'solo', 'Pass Solo', 'Une place pour le gala.', 500, 1, 1),
    (v_event, v_student, 'couple', 'Pass Couple', 'Deux places côte à côte, pour vous et la personne de votre choix.', 800, 2, 2),
    (v_event, v_staff, 'solo', 'Pass Solo', 'Une place pour le gala.', 500, 1, 1),
    (v_event, v_staff, 'couple', 'Pass Couple', 'Deux places côte à côte, pour vous et la personne de votre choix.', 1000, 2, 2);

  -- Paramètres configurables (laissés vides : à compléter dans l'administration)
  insert into public.settings (event_id, key, value, is_public) values
    (v_event, 'payment.methods', jsonb_build_object(
       'wero', jsonb_build_object('enabled', true, 'beneficiary', '', 'phone', '', 'instructions', ''),
       'paypal', jsonb_build_object('enabled', true, 'email', '', 'link', '', 'instructions', ''),
       'bank_transfer', jsonb_build_object('enabled', true, 'holder', '', 'iban', '', 'bic', '', 'bank_name', '', 'instructions', ''),
       'cash', jsonb_build_object('enabled', true, 'collector', '', 'location', '', 'hours', '', 'instructions', '')
     ), true),
    (v_event, 'legal', jsonb_build_object(
       'publisher_name', 'MBN Global Education', 'publisher_address', '', 'publisher_registration', '',
       'publication_director', '', 'host_frontend', 'Netlify, Inc. — 512 2nd Street, Suite 200, San Francisco, CA 94107, États-Unis',
       'host_backend', 'Supabase, Inc. — hébergement de la base de données (région à préciser)',
       'dpo_contact', '', 'privacy_extra', ''
     ), true);

  -- Questions fréquentes (modifiables dans l'administration)
  insert into public.settings (event_id, key, value, is_public) values
    (v_event, 'faq', jsonb_build_array(
       jsonb_build_object('question', 'Comment réserver ma place ?', 'answer', 'Remplissez le formulaire de réservation en trois étapes : choix du profil et du pass, informations des participants, puis récapitulatif et moyen de paiement. Vous recevez immédiatement une référence de réservation et un lien de suivi personnel par e-mail.'),
       jsonb_build_object('question', 'Puis-je choisir ma place ?', 'answer', 'Non. Le placement est attribué automatiquement par l''organisation selon les règles de l''événement (salles, tables, places réservées). Votre salle, votre table et votre place vous sont communiquées une fois la réservation confirmée.'),
       jsonb_build_object('question', 'Comment fonctionne le pass couple ?', 'answer', 'Le pass couple concerne deux personnes. Elles sont placées côte à côte, à la même table, et chacune reçoit son propre billet nominatif avec un QR code distinct.'),
       jsonb_build_object('question', 'Quels moyens de paiement sont acceptés ?', 'answer', 'Les moyens proposés sont affichés lors de la réservation (Wero, PayPal, virement bancaire ou espèces, selon la configuration). Les coordonnées de paiement vous sont communiquées après l''enregistrement de votre réservation. Indiquez toujours votre référence de réservation avec votre paiement.'),
       jsonb_build_object('question', 'Quand ma réservation est-elle confirmée ?', 'answer', 'Chaque paiement est vérifié manuellement par l''équipe. Votre réservation est confirmée, et vos billets envoyés par e-mail, après cette validation. Pour la catégorie Administration, l''appartenance est également vérifiée par un gestionnaire.'),
       jsonb_build_object('question', 'Mes places sont-elles bloquées en attendant le paiement ?', 'answer', 'Oui, vos places sont réservées temporairement jusqu''à la date limite indiquée dans votre e-mail de confirmation. Sans paiement dans ce délai, la réservation expire et les places sont libérées.'),
       jsonb_build_object('question', 'J''ai perdu mon lien de suivi.', 'answer', 'Rendez-vous sur la page « Suivre ma réservation » et indiquez votre référence et votre adresse e-mail : un nouveau lien vous sera envoyé. Les liens précédents ne seront plus valables.'),
       jsonb_build_object('question', 'Que dois-je présenter à l''entrée ?', 'answer', 'Chaque participant présente son billet avec QR code, sur téléphone ou imprimé. Un billet ne permet qu''une seule entrée. Si un billet vous a été renvoyé, seule la version la plus récente est valable.'),
       jsonb_build_object('question', 'Que se passe-t-il si l''événement est complet ?', 'answer', 'Vous pouvez vous inscrire sur liste d''attente. Si une place compatible se libère, vous recevez un e-mail avec les instructions de paiement. N''effectuez aucun paiement avant cette confirmation.'),
       jsonb_build_object('question', 'Puis-je annuler ma réservation ?', 'answer', 'Contactez l''organisation à l''adresse indiquée sur le site en précisant votre référence. Les conditions applicables sont détaillées dans les conditions de participation.')
     ), true);

  -- Salles et plans types provisoires (à remplacer par les plans réels)
  insert into public.rooms (event_id, code, name, capacity, fill_order, admin_priority_seats, plan_width, plan_height, notes)
  values (v_event, 'S204', 'Salle 204', 100, 1, 0, 1400, 1000, 'Salle principale — plan type provisoire à valider.')
  returning id into v_room;
  perform public.generate_room_template(v_room, 'round', 10, 10, 5);
  perform public.apply_admin_quota(v_room, 20);

  insert into public.rooms (event_id, code, name, capacity, fill_order, admin_priority_seats, plan_width, plan_height, notes)
  values (v_event, 'S205', 'Salle 205', 30, 2, 0, 1000, 700, 'Salle secondaire — plan type provisoire à valider.')
  returning id into v_room;
  perform public.generate_room_template(v_room, 'round', 5, 6, 3);
  perform public.apply_admin_quota(v_room, 6);

  insert into public.rooms (event_id, code, name, capacity, fill_order, admin_priority_seats, plan_width, plan_height, notes)
  values (v_event, 'S203', 'Salle 203', 30, 3, 0, 1000, 700, 'Salle complémentaire — plan type provisoire à valider.')
  returning id into v_room;
  perform public.generate_room_template(v_room, 'round', 5, 6, 3);
  perform public.apply_admin_quota(v_room, 6);

  perform public.seed_email_templates(v_event);
end $$;


-- ==================================================================
-- 20261209001400_storage_realtime_grants.sql
-- ==================================================================
-- =============================================================================
-- MBN Event Manager — Migration 014 : stockage, temps réel et droits d'accès
-- Principe du moindre privilège :
--   * anon          : uniquement les 6 fonctions publiques ;
--   * authenticated : lecture des tables filtrée par RLS + fonctions admin
--                     (chacune vérifie elle-même la permission requise) ;
--   * service_role  : Edge Functions (file d'e-mails, justificatifs, tâches).
-- =============================================================================

-- ----------------------------------------------------------------- Storage --
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('payment-proofs', 'payment-proofs', false, 5242880,
   array['application/pdf', 'image/jpeg', 'image/png', 'image/webp', 'image/heic']),
  ('event-assets', 'event-assets', true, 5242880,
   array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

-- Justificatifs : bucket privé. Lecture (URL signée temporaire) réservée aux
-- personnes habilitées ; écriture uniquement par l'Edge Function (service_role).
create policy "proofs_read_finance" on storage.objects for select to authenticated
  using (bucket_id = 'payment-proofs' and public.has_permission('payments.read'));

-- Visuels de l'événement : lecture publique, écriture par les administrateurs
create policy "assets_public_read" on storage.objects for select to anon, authenticated
  using (bucket_id = 'event-assets');
create policy "assets_admin_insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'event-assets' and public.has_permission('event.manage'));
create policy "assets_admin_update" on storage.objects for update to authenticated
  using (bucket_id = 'event-assets' and public.has_permission('event.manage'));
create policy "assets_admin_delete" on storage.objects for delete to authenticated
  using (bucket_id = 'event-assets' and public.has_permission('event.manage'));

-- ---------------------------------------------------------------- Realtime --
-- Tables sans colonne secrète : servent de signal pour rafraîchir les écrans.
do $$
declare
  v_table text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach v_table in array array['checkins', 'payments', 'seat_assignments'] loop
      if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime'
                      and schemaname = 'public' and tablename = v_table) then
        execute format('alter publication supabase_realtime add table public.%I', v_table);
      end if;
    end loop;
  end if;
end $$;

-- ------------------------------------------------------------ Tables -------
revoke all on all tables in schema public from anon;
revoke insert, update, delete, truncate, references, trigger on all tables in schema public from authenticated;
grant select on all tables in schema public to authenticated;
revoke all on all sequences in schema public from anon, authenticated;

-- Colonnes secrètes jamais lisibles via l'API, même par l'équipe
revoke select on public.bookings from authenticated;
grant select (id, event_id, reference, ticket_type_id, category_id, ticket_type_snapshot, seats_count, total_cents, currency,
              payment_method, status, payment_status, category_verification, amount_paid_cents, amount_refunded_cents,
              expires_at, source, created_by, consent_accepted_at, consent_version, user_comment, needs_attention,
              attention_reason, confirmed_at, cancelled_at, cancel_reason, expired_at, anonymized_at, is_demo,
              created_at, updated_at)
  on public.bookings to authenticated;
revoke select on public.tickets from authenticated;
grant select (id, event_id, booking_id, participant_id, seat_assignment_id, reference, version, status, snapshot,
              supersedes_ticket_id, issued_at, issued_by, revoked_at, revoked_by, revoke_reason)
  on public.tickets to authenticated;
revoke select on public.rate_limits, public.storage_deletions from authenticated;

-- --------------------------------------------------------- Fonctions -------
revoke execute on all functions in schema public from public, anon, authenticated;
alter default privileges in schema public revoke execute on functions from public;

-- API publique (sans compte)
grant execute on function
  public.get_public_event(text),
  public.create_booking(jsonb),
  public.get_booking_by_token(text, text),
  public.declare_payment(text, text, text, text),
  public.get_ticket_by_token(text),
  public.request_tracking_link(text, text)
to anon, authenticated;

-- Fonctions utilisées par les politiques RLS
grant execute on function
  public.has_permission(text),
  public.has_any_permission(text[]),
  public.is_staff(),
  public.request_role(),
  public.jwt_claims()
to authenticated;

-- Back-office : chaque fonction contrôle la permission nécessaire
do $$
declare
  v_fn record;
begin
  for v_fn in
    select p.oid::regprocedure as sig
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and (p.proname like 'admin\_%' or p.proname like 'checkin\_%')
       and p.proname not in ('checkin_ticket', 'checkin_participant_payload')
  loop
    execute format('grant execute on function %s to authenticated', v_fn.sig);
  end loop;
end $$;

-- Edge Functions et tâches planifiées
grant execute on all functions in schema public to service_role;


-- ==================================================================
-- 20261210000100_on_site_payment.sql
-- ==================================================================
-- =============================================================================
-- Paiement sur place (décision du 10/12/2026)
-- -----------------------------------------------------------------------------
-- Le participant choisit seulement son mode de paiement (Wero, PayPal, virement
-- ou espèces) : aucun paiement en ligne. Des encadreurs passent sur le terrain
-- avec la liste des inscrits, encaissent devant le participant et enregistrent
-- le paiement (admin_record_payment), ce qui confirme la réservation et envoie
-- les billets.
--
-- Conséquences :
--   • events.hold_duration_hours devient facultatif. NULL = pas d'expiration
--     automatique : les places restent bloquées jusqu'à l'encaissement ou à
--     une annulation par l'équipe. C'est la valeur par défaut, car la date de
--     passage des encadreurs n'est pas connue à l'avance. Une durée (1 à 720 h)
--     peut toujours être configurée ; l'expiration et le rappel automatiques
--     ne s'appliquent alors qu'à cette durée.
--     (now() + make_interval(hours => NULL) vaut NULL : les fonctions existantes
--     qui calculent expires_at produisent donc naturellement « sans échéance ».)
--   • les e-mails et la FAQ ne parlent plus de coordonnées de paiement ni de
--     justificatif ;
--   • admin_list_collection : liste des inscrits à encaisser pour la tournée ;
--   • admin_mark_collection_absent : trace un passage sans encaissement.
-- =============================================================================

alter table public.events alter column hold_duration_hours drop not null;
alter table public.events alter column hold_duration_hours set default null;
update public.events set hold_duration_hours = null;
update public.bookings set expires_at = null where status = 'pending' and payment_status in ('unpaid', 'refused');

-- --------------------------------------------------------------- E-mails ----
update public.email_templates set body_html =
'<h1>Merci {{first_name}} !</h1>
<p>Votre inscription au <strong>{{event_name}}</strong> est bien enregistrée.</p>
<p class="ref">Référence : <strong>{{reference}}</strong></p>
{{{participants_block}}}
{{{payment_instructions_block}}}
<p>Vos places sont bloquées en attendant le passage d''un encadreur. Votre billet vous est envoyé par e-mail dès que le paiement est encaissé.</p>
{{{tracking_button}}}'
where code = 'booking_confirmation';

update public.email_templates set
  description = 'Rappel automatique avant l''expiration, uniquement si une durée de blocage est configurée.',
  body_html =
'<h1>Votre paiement est attendu</h1>
<p>Bonjour {{first_name}},</p>
<p>Il reste <strong>{{amount_due}}</strong> à régler pour votre inscription <strong>{{reference}}</strong>. Sans paiement avant le <strong>{{expires_at}}</strong>, vos places seront libérées.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}'
where code = 'payment_reminder';

update public.email_templates set body_html =
'<h1>Bonne nouvelle !</h1>
<p>Bonjour {{first_name}},</p>
<p>Une place s''est libérée : votre inscription <strong>{{reference}}</strong> est désormais en attente de paiement.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}'
where code = 'waitlist_offer';

update public.email_templates set
  name = 'E3 — Paiement encaissé',
  description = 'Confirme l''encaissement et transmet les billets électroniques.',
  subject = 'Paiement reçu : vos billets pour le {{event_name}}',
  body_html =
'<h1>Votre place est confirmée !</h1>
<p>Bonjour {{first_name}},</p>
<p>Le paiement de votre inscription <strong>{{reference}}</strong> a bien été encaissé. Vous trouverez ci-dessous vos billets électroniques (également joints en PDF).</p>
{{{placement_block}}}
{{{tickets_block}}}
<p>Présentez le QR code de chaque billet à l''entrée, sur votre téléphone ou imprimé. Chaque participant dispose de son propre billet.</p>
<p>{{access_conditions}}</p>'
where code = 'payment_validated';

-- ------------------------------------------------------------------- FAQ ----
update public.settings set value = (
  select jsonb_agg(
    case
      when item ->> 'question' = 'Comment réserver ma place ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Scannez le QR code de votre profil (Étudiant ou Administration), puis remplissez le formulaire en trois étapes : pass, informations des participants, puis mode de paiement. Vous recevez immédiatement une référence et un lien de suivi personnel par e-mail.')
      when item ->> 'question' = 'Quels moyens de paiement sont acceptés ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Vous choisissez votre mode de paiement (Wero, PayPal, virement ou espèces) lors de l''inscription, mais vous ne payez rien en ligne. Un encadreur passe avec la liste des inscrits et encaisse le paiement devant vous.')
      when item ->> 'question' = 'Quand ma réservation est-elle confirmée ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Dès que l''encadreur a encaissé votre paiement sur place. Vos billets vous sont alors envoyés par e-mail. Pour la catégorie Administration, l''appartenance est également vérifiée par un gestionnaire.')
      when item ->> 'question' = 'Mes places sont-elles bloquées en attendant le paiement ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Oui. Vos places restent bloquées jusqu''au passage d''un encadreur. Si l''organisation a fixé une date limite, elle figure dans votre e-mail de confirmation.')
      when item ->> 'question' = 'Que se passe-t-il si l''événement est complet ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Vous pouvez vous inscrire sur liste d''attente. Si une place compatible se libère, vous recevez un e-mail et un encadreur passe encaisser le paiement.')
      else item
    end order by ord)
  from jsonb_array_elements(value) with ordinality as t(item, ord)
)
where key = 'faq' and jsonb_typeof(value) = 'array';

-- ------------------------------------------------- Tournée d'encaissement ----
-- Inscrits dont le paiement reste à encaisser (réservations en attente).
create or replace function public.admin_list_collection(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := lower(nullif(trim(p_params ->> 'search'), ''));
  v_rows jsonb;
begin
  perform public.require_permission('payments.validate');
  select coalesce(jsonb_agg(r order by r ->> 'last_name', r ->> 'first_name'), '[]'::jsonb) into v_rows
  from (
    select jsonb_build_object(
      'booking_id', b.id, 'reference', b.reference, 'status', b.status, 'payment_status', b.payment_status,
      'payment_method', b.payment_method, 'total_cents', b.total_cents,
      'amount_due_cents', greatest(b.total_cents - (b.amount_paid_cents - b.amount_refunded_cents), 0),
      'pass_name', b.ticket_type_snapshot ->> 'name', 'category_code', b.ticket_type_snapshot ->> 'category_code',
      'category_label', b.ticket_type_snapshot ->> 'category_label', 'seats_count', b.seats_count,
      'created_at', b.created_at, 'expires_at', b.expires_at,
      'first_name', p.first_name, 'last_name', p.last_name, 'email', p.email, 'phone', p.phone,
      'class_name', p.class_name, 'job_title', p.job_title, 'campus', p.campus,
      'companions', (select coalesce(jsonb_agg(q.first_name || ' ' || q.last_name order by q.position), '[]'::jsonb)
                       from public.participants q where q.booking_id = b.id and q.position > 1),
      'last_absence_at', (select max(a.created_at) from public.audit_logs a
                           where a.entity_id = b.id and a.action = 'collection.absent')
    ) as r
    from public.bookings b
    join public.participants p on p.booking_id = b.id and p.position = 1
    where b.event_id = p_event_id and b.status = 'pending'
      and b.payment_status in ('unpaid', 'refused', 'partially_paid', 'verifying')
      and (v_search is null or lower(p.first_name || ' ' || p.last_name || ' ' || b.reference || ' ' || coalesce(p.class_name, '')
                                      || ' ' || coalesce(p.job_title, '')) like '%' || v_search || '%')
  ) s;
  return v_rows;
end;
$$;

-- Passage sans encaissement (absent, pas prêt…) : tracé dans le journal et
-- dans les notes de la réservation, sans changer son statut.
create or replace function public.admin_mark_collection_absent(p_booking_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_note text := public.clean_text(p_note, 500);
begin
  perform public.require_permission('payments.validate');
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  if v_b.status <> 'pending' then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Cette inscription n''est plus en attente de paiement.');
  end if;
  perform public.admin_add_note(p_booking_id,
    'Passage d''encaissement sans paiement' || coalesce(' : ' || v_note, '.'));
  perform public.log_audit(v_b.event_id, 'collection.absent', 'booking', p_booking_id,
    jsonb_build_object('note', v_note));
  return public.booking_row(p_booking_id);
end;
$$;

revoke all on function public.admin_list_collection(uuid, jsonb) from public, anon;
revoke all on function public.admin_mark_collection_absent(uuid, text) from public, anon;
grant execute on function public.admin_list_collection(uuid, jsonb) to authenticated;
grant execute on function public.admin_mark_collection_absent(uuid, text) to authenticated;
grant execute on function public.admin_list_collection(uuid, jsonb) to service_role;
grant execute on function public.admin_mark_collection_absent(uuid, text) to service_role;


-- ------------------------------------------------ Coordonnées non publiques ----
-- Paiement sur place : le participant ne voit que le mode choisi et le texte
-- libre « instructions ». IBAN, numéro Wero, adresse PayPal… restent réservés
-- à l'équipe (écran Encaissement), qui les communique sur place si besoin.
create or replace function public.payment_instructions(p_event_id uuid, p_method public.payment_method)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'enabled', coalesce((select (value -> p_method::text ->> 'enabled')::boolean from public.settings
                          where event_id = p_event_id and key = 'payment.methods'), false),
    'instructions', (select value -> p_method::text -> 'instructions' from public.settings
                      where event_id = p_event_id and key = 'payment.methods')
  )) || jsonb_build_object('method', p_method, 'label', public.payment_method_label(p_method))
$$;

create or replace function public.get_public_event(p_slug text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_event public.events;
  v_avail_student jsonb;
  v_avail_staff jsonb;
  v_methods jsonb;
begin
  v_event := public.resolve_public_event(p_slug);
  if v_event.id is null then
    return null;
  end if;

  v_avail_student := public.placement_availability(v_event.id, 'student');
  v_avail_staff := public.placement_availability(v_event.id, 'staff');

  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('enabled', true, 'instructions', m.value -> 'instructions')) || jsonb_build_object('code', m.key, 'method', m.key, 'label', public.payment_method_label(m.key::public.payment_method))
                            order by array_position(array['wero', 'paypal', 'bank_transfer', 'cash'], m.key)), '[]'::jsonb)
    into v_methods
    from public.settings s, jsonb_each(s.value) m
   where s.event_id = v_event.id and s.key = 'payment.methods' and coalesce((m.value ->> 'enabled')::boolean, false);

  return jsonb_build_object(
    'event', jsonb_build_object(
      'id', v_event.id, 'slug', v_event.slug, 'name', v_event.name,
      'organization_name', v_event.organization_name, 'description', v_event.description,
      'status', v_event.status, 'timezone', v_event.timezone, 'currency', v_event.currency,
      'starts_at', v_event.starts_at, 'ends_at', v_event.ends_at, 'doors_open_at', v_event.doors_open_at,
      'venue_name', v_event.venue_name, 'address', v_event.address, 'dress_code', v_event.dress_code,
      'access_conditions', v_event.access_conditions, 'participation_terms', v_event.participation_terms,
      'contact_email', v_event.contact_email, 'contact_phone', v_event.contact_phone,
      'logo_url', v_event.logo_url, 'poster_url', v_event.poster_url,
      'booking_opens_at', v_event.booking_opens_at, 'booking_closes_at', v_event.booking_closes_at,
      'hold_duration_hours', v_event.hold_duration_hours, 'terms_version', v_event.terms_version,
      'data_retention_days', v_event.data_retention_days,
      'is_demo', v_event.is_demo
    ),
    'booking_state', public.booking_window_state(v_event),
    'capacity', jsonb_build_object(
      'total', (select coalesce(sum(capacity), 0) from public.rooms where event_id = v_event.id and is_active),
      'available', (select count(*) from public.seats s join public.rooms r on r.id = s.room_id
                     left join public.room_tables t on t.id = s.table_id
                    where s.event_id = v_event.id and r.is_active and s.state = 'active' and s.zone <> 'reserved'
                      and not coalesce(t.is_blocked, false)
                      and not exists (select 1 from public.seat_assignments sa where sa.seat_id = s.id and sa.status <> 'released'))
    ),
    'availability', jsonb_build_object('student', v_avail_student, 'staff', v_avail_staff),
    'categories', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'code', c.code, 'label', c.label, 'description', c.description,
        'requires_verification', c.requires_verification,
        'passes', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'id', tt.id, 'code', tt.code, 'name', tt.name, 'description', tt.description,
            'price_cents', tt.price_cents, 'seats_count', tt.seats_count,
            'available', case when tt.seats_count = 2
                              then coalesce(((case c.code when 'staff' then v_avail_staff else v_avail_student end) ->> 'couple_available')::boolean, false)
                              else coalesce(((case c.code when 'staff' then v_avail_staff else v_avail_student end) ->> 'free_seats')::int, 0) >= 1 end
          ) order by tt.sort_order, tt.seats_count), '[]'::jsonb)
          from public.ticket_types tt where tt.category_id = c.id and tt.is_active
        )
      ) order by c.sort_order), '[]'::jsonb)
      from public.participant_categories c
      where c.event_id = v_event.id and c.is_active and c.code in ('student', 'staff')
    ),
    'partner_categories', (
      select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'label', c.label) order by c.sort_order), '[]'::jsonb)
      from public.participant_categories c where c.event_id = v_event.id and c.is_active
    ),
    'payment_methods', v_methods,
    'legal', coalesce((select value from public.settings where event_id = v_event.id and key = 'legal' and is_public), '{}'::jsonb),
    'faq', coalesce((select value from public.settings where event_id = v_event.id and key = 'faq' and is_public), '[]'::jsonb)
  );
end;
$$;

-- Coordonnées complètes des moyens de paiement, pour l'équipe sur le terrain
-- (écran Encaissement) : jamais exposées au public.
create or replace function public.admin_collection_payment_details(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('payments.validate');
  return coalesce((
    select jsonb_agg(m.value || jsonb_build_object('method', m.key, 'label', public.payment_method_label(m.key::public.payment_method))
                     order by array_position(array['wero', 'paypal', 'bank_transfer', 'cash'], m.key))
      from public.settings s, jsonb_each(s.value) m
     where s.event_id = p_event_id and s.key = 'payment.methods' and coalesce((m.value ->> 'enabled')::boolean, false)
  ), '[]'::jsonb);
end;
$$;
revoke all on function public.admin_collection_payment_details(uuid) from public, anon;
grant execute on function public.admin_collection_payment_details(uuid) to authenticated, service_role;


-- ==================================================================
-- 20261211000100_participant_seat_map.sql
-- ==================================================================
-- Plan de salle personnel : une fois la réservation confirmée et les places
-- attribuées, le participant voit, dans son suivi et sur son billet, le plan
-- de sa salle avec SA place mise en évidence (référence, table, numéro).
-- Confidentialité : les autres sièges sont rendus de façon neutre (ni nom, ni
-- référence, ni état occupé / libre).

create or replace function public.participant_seat_map(p_booking_id uuid, p_participant_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  with mine as (
    select s.id as seat_id, s.room_id, p.id as participant_id, p.first_name, p.last_name, p.position, s.code as seat_code
      from public.seat_assignments sa
      join public.bookings b on b.id = sa.booking_id and b.status = 'confirmed'
      join public.participants p on p.id = sa.participant_id
      join public.seats s on s.id = sa.seat_id
     where sa.booking_id = p_booking_id and sa.status <> 'released'
       and (p_participant_id is null or sa.participant_id = p_participant_id)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'room_code', r.code, 'room_name', r.name, 'width', r.plan_width, 'height', r.plan_height,
    'elements', coalesce((select l.elements from public.room_layouts l where l.room_id = r.id and l.is_current), '[]'::jsonb),
    'tables', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'label', t.label, 'kind', t.kind, 'x', t.x, 'y', t.y, 'width', t.width, 'height', t.height,
        'rotation', t.rotation, 'mine', exists (select 1 from mine m join public.seats s2 on s2.id = m.seat_id where s2.table_id = t.id)
      ) order by t.sort_order, t.label), '[]'::jsonb)
      from public.room_tables t where t.room_id = r.id
    ),
    'seats', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'x', s.x, 'y', s.y, 'n', s.seat_number,
        'mine', m.seat_id is not null,
        'code', case when m.seat_id is not null then s.code end,
        'holder', case when m.seat_id is not null then m.first_name || ' ' || m.last_name end
      ) order by s.code), '[]'::jsonb)
      from public.seats s left join mine m on m.seat_id = s.id
      where s.room_id = r.id and s.state <> 'disabled'
    ),
    'my_seats', (
      select jsonb_agg(jsonb_build_object('seat_code', m.seat_code, 'table_label', t.label, 'seat_number', s.seat_number,
                                          'name', m.first_name || ' ' || m.last_name) order by m.position)
        from mine m join public.seats s on s.id = m.seat_id join public.room_tables t on t.id = s.table_id
       where m.room_id = r.id
    )
  ) order by r.fill_order, r.code), '[]'::jsonb)
  from public.rooms r
  where r.id in (select room_id from mine)
$$;
revoke all on function public.participant_seat_map(uuid, uuid) from public, anon, authenticated;

-- Depuis le lien de suivi (référence + jeton secret)
create or replace function public.get_my_seat_map(p_reference text, p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
begin
  perform public.check_rate_limit('track:ip:' || public.request_ip_hash(), 60, 600);
  v_b := public.find_booking_by_token(p_reference, p_token);
  return jsonb_build_object('reference', v_b.reference, 'rooms', public.participant_seat_map(v_b.id));
end;
$$;

-- Depuis un billet actif (jeton du QR code) : uniquement la place de ce billet
create or replace function public.get_ticket_seat_map(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_t public.tickets;
  v_token text := regexp_replace(btrim(coalesce(p_token, '')), '^(MBNT1\.)', '');
begin
  perform public.check_rate_limit('ticket:ip:' || public.request_ip_hash(), 120, 600);
  select * into v_t from public.tickets where qr_token = v_token and status = 'active';
  if not found or length(v_token) < 20 then
    perform public.raise_app_error('TICKET_NOT_FOUND', 'Billet introuvable.');
  end if;
  return jsonb_build_object('reference', v_t.reference, 'rooms', public.participant_seat_map(v_t.booking_id, v_t.participant_id));
end;
$$;

revoke all on function public.get_my_seat_map(text, text), public.get_ticket_seat_map(text) from public;
grant execute on function public.get_my_seat_map(text, text), public.get_ticket_seat_map(text) to anon, authenticated, service_role;


-- ==================================================================
-- 20261211000200_event_venue.sql
-- ==================================================================
-- Informations communiquées par l'organisation (11/12/2026) :
-- lieu du gala : 38 avenue de Lingenfeld, 77200 Torcy ; date : 18/12/2026.
-- L'heure de début n'a pas encore été communiquée : elle n'est pas inventée
-- (la date sera enregistrée avec l'heure dès qu'elle sera connue, ou saisie
-- dans Paramètres › Événement).
update public.events
   set venue_name = coalesce(nullif(venue_name, ''), '38 avenue de Lingenfeld, Torcy'),
       address = coalesce(nullif(address, ''), '38 avenue de Lingenfeld, 77200 Torcy')
 where slug = 'gala-noel-mbn';

