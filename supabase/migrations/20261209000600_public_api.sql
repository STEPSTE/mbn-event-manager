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
