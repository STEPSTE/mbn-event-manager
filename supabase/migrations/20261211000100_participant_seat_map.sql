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
