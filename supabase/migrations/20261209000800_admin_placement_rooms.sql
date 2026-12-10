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
