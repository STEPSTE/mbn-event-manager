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
