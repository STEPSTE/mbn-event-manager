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
