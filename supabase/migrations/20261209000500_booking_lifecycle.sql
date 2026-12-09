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
