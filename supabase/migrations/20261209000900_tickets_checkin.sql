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
