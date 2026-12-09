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
