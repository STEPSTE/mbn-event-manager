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
