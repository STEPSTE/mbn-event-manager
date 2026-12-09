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
