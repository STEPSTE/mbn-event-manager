-- =============================================================================
-- MBN Event Manager — Migration 004 : moteur d'attribution automatique (§8)
--
-- Principes appliqués :
--  * le participant ne choisit jamais sa place ;
--  * l'administration est prioritaire sur les zones « admin » / l'avant ;
--  * l'administration est répartie entre les salles (stratégie « balanced »,
--    proportionnelle aux quotas de chaque salle) ;
--  * les étudiants suivent l'ordre de remplissage des salles ;
--  * un couple occupe deux sièges réellement adjacents (même table/rangée,
--    donc même salle) et n'est JAMAIS séparé automatiquement ;
--  * places bloquées, désactivées, zones réservées et tables bloquées exclues ;
--  * unicité garantie par index uniques partiels + verrou transactionnel.
-- =============================================================================

-- Verrou transactionnel de placement pour un événement (sérialise les attributions)
create or replace function public.lock_event_placement(p_event_id uuid)
returns void
language sql
as $$
  select pg_advisory_xact_lock(hashtextextended('mbn.placement:' || p_event_id::text, 0));
$$;

-- --------------------------------------- Capacité des salles (impérative) ---
create or replace function public.enforce_room_capacity()
returns trigger
language plpgsql
as $$
declare
  v_capacity int;
  v_count int;
begin
  select capacity into v_capacity from public.rooms where id = new.room_id;
  select count(*) into v_count from public.seats where room_id = new.room_id and state <> 'disabled';
  if v_count > v_capacity then
    perform public.raise_app_error('ROOM_CAPACITY_EXCEEDED',
      format('La salle ne peut pas contenir plus de %s places utilisables (%s demandées).', v_capacity, v_count));
  end if;
  return null;
end;
$$;

create constraint trigger trg_seats_capacity
  after insert or update of state, room_id on public.seats
  deferrable initially deferred
  for each row execute function public.enforce_room_capacity();

create or replace function public.enforce_room_capacity_on_room()
returns trigger
language plpgsql
as $$
declare
  v_count int;
begin
  select count(*) into v_count from public.seats where room_id = new.id and state <> 'disabled';
  if v_count > new.capacity then
    perform public.raise_app_error('ROOM_CAPACITY_EXCEEDED',
      format('Impossible de réduire la capacité à %s : %s places utilisables existent déjà dans la salle.', new.capacity, v_count));
  end if;
  return new;
end;
$$;

create trigger trg_rooms_capacity
  before update of capacity on public.rooms
  for each row execute function public.enforce_room_capacity_on_room();

-- Une attribution active ne peut viser qu'un siège actif ; cohérence événement.
create or replace function public.check_assignment_integrity()
returns trigger
language plpgsql
as $$
declare
  v_seat record;
  v_participant record;
begin
  if new.status = 'released' then
    return new;
  end if;
  select s.event_id, s.state, s.code into v_seat from public.seats s where s.id = new.seat_id;
  new.seat_code := v_seat.code;
  select p.event_id, p.booking_id into v_participant from public.participants p where p.id = new.participant_id;
  if v_seat.event_id <> new.event_id or v_participant.event_id <> new.event_id or v_participant.booking_id <> new.booking_id then
    perform public.raise_app_error('ASSIGNMENT_INCONSISTENT', 'Incohérence entre le siège, le participant et la réservation.');
  end if;
  if tg_op = 'INSERT' and v_seat.state <> 'active' then
    perform public.raise_app_error('SEAT_UNAVAILABLE', 'Ce siège est bloqué ou désactivé.');
  end if;
  return new;
end;
$$;

create trigger trg_assignment_integrity
  before insert or update on public.seat_assignments
  for each row execute function public.check_assignment_integrity();

-- ------------------------------------------------ Géométrie des salles ------
-- Recalcule la distance à l'avant de la salle et les adjacences réelles.
-- Deux sièges sont adjacents s'ils appartiennent à la même table/rangée et que
-- leur distance est inférieure au seuil de la salle (les sièges se faisant
-- face de part et d'autre d'une table rectangulaire ne sont donc pas adjacents).
create or replace function public.rebuild_room_geometry(p_room_id uuid)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_room public.rooms%rowtype;
  v_fx numeric;
  v_fy numeric;
begin
  select * into v_room from public.rooms where id = p_room_id;
  if not found then
    return;
  end if;
  v_fx := coalesce(v_room.front_x, v_room.plan_width / 2.0);
  v_fy := coalesce(v_room.front_y, 0);

  update public.seats
     set front_distance = round(sqrt(power(x - v_fx, 2) + power(y - v_fy, 2))::numeric, 2)
   where room_id = p_room_id;

  delete from public.seat_adjacencies where room_id = p_room_id;
  insert into public.seat_adjacencies (seat_a, seat_b, room_id)
  select a.id, b.id, p_room_id
    from public.seats a
    join public.seats b on b.table_id = a.table_id and a.id < b.id
   where a.room_id = p_room_id
     and sqrt(power(a.x - b.x, 2) + power(a.y - b.y, 2)) <= v_room.adjacency_distance;
end;
$$;

-- ---------------------------------------------- Sièges libres et score ------
-- Retourne les sièges libres et éligibles pour une catégorie, avec un score
-- (plus il est bas, meilleur est le siège).
--   zone    : admin -> 0 pour l'administration ; 300 sinon (400 en zone étudiants)
--             étudiants : 0 en zone générale/étudiants ; 200 en zone admin libérée
--   salle   : administration « balanced » -> charge relative au quota ×1000
--             sinon -> ordre de remplissage ×1000
--   avant   : distance normalisée 0..100 (pondération 1 admin, 0,5 étudiants)
create or replace function public.placement_free_seats(
  p_event_id uuid,
  p_category text,
  p_room_ids uuid[] default null
)
returns table (seat_id uuid, room_id uuid, table_id uuid, seat_code text, score numeric)
language sql
stable
security definer
set search_path = public, extensions
as $$
  with ev as (
    select e.placement_strategy, e.admin_priority_release_at
    from public.events e where e.id = p_event_id
  ),
  rm as (
    select r.id, r.fill_order, r.admin_priority_seats,
      (select count(*) from public.seat_assignments sa
         join public.seats s2 on s2.id = sa.seat_id
         join public.bookings b on b.id = sa.booking_id
         join public.participant_categories pc on pc.id = b.category_id
        where s2.room_id = r.id and sa.status <> 'released' and pc.code = 'staff') as staff_count,
      greatest((select max(s3.front_distance) from public.seats s3 where s3.room_id = r.id), 1) as max_front
    from public.rooms r
    where r.event_id = p_event_id and r.is_active
      and (p_room_ids is null or r.id = any (p_room_ids))
  )
  select s.id, s.room_id, s.table_id, s.code,
    (
      case
        when p_category = 'staff' then case s.zone when 'admin' then 0 when 'student' then 400 else 300 end
        else case s.zone when 'admin' then 200 else 0 end
      end
      +
      case
        when p_category = 'staff' and ev.placement_strategy = 'balanced' then
          case when rm.admin_priority_seats > 0
               then (rm.staff_count::numeric / rm.admin_priority_seats) * 1000 + rm.fill_order * 10
               else 2000 + rm.staff_count * 10 + rm.fill_order * 10 end
        else rm.fill_order * 1000
      end
      +
      (s.front_distance / rm.max_front) * 100 * case when p_category = 'staff' then 1 else 0.5 end
    )::numeric(12, 4) as score
  from public.seats s
  join rm on rm.id = s.room_id
  join public.room_tables t on t.id = s.table_id
  cross join ev
  where s.state = 'active'
    and s.zone <> 'reserved'
    and not t.is_blocked
    and not exists (select 1 from public.seat_assignments sa where sa.seat_id = s.id and sa.status <> 'released')
    and not (
      p_category <> 'staff' and s.zone = 'admin'
      and (ev.admin_priority_release_at is null or now() < ev.admin_priority_release_at)
    )
$$;

-- Disponibilité par catégorie : nombre de sièges libres et existence d'une paire
create or replace function public.placement_availability(p_event_id uuid, p_category text)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  with f as (select * from public.placement_free_seats(p_event_id, p_category, null))
  select jsonb_build_object(
    'free_seats', (select count(*) from f),
    'couple_available', exists (
      select 1 from public.seat_adjacencies adj
      join f a on a.seat_id = adj.seat_a
      join f b on b.seat_id = adj.seat_b
    )
  )
$$;

-- --------------------------------------------- Attribution d'une réservation -
-- Place les participants non placés d'une réservation. Retourne true si tous
-- les participants disposent d'un siège actif à l'issue de l'appel.
-- Pour un couple, ne place jamais les deux membres séparément.
create or replace function public.allocate_booking_seats(
  p_booking_id uuid,
  p_room_ids uuid[] default null,
  p_method text default 'auto'
)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_booking public.bookings%rowtype;
  v_category text;
  v_unplaced uuid[];
  v_partner_seat uuid;
  v_seat uuid;
  v_s1 uuid;
  v_s2 uuid;
  v_status public.assignment_status;
begin
  select * into v_booking from public.bookings where id = p_booking_id for update;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  if v_booking.status in ('cancelled', 'expired') then
    return false;
  end if;

  perform public.lock_event_placement(v_booking.event_id);

  select pc.code into v_category from public.participant_categories pc where pc.id = v_booking.category_id;

  select array_agg(p.id order by p.position) into v_unplaced
    from public.participants p
   where p.booking_id = p_booking_id
     and not exists (select 1 from public.seat_assignments sa where sa.participant_id = p.id and sa.status <> 'released');

  if v_unplaced is null then
    return true;
  end if;

  v_status := case when v_booking.status = 'confirmed' then 'confirmed'::public.assignment_status else 'temporary'::public.assignment_status end;

  if array_length(v_unplaced, 1) = 1 then
    -- Partenaire déjà placé ? => uniquement un siège adjacent à son siège.
    select sa.seat_id into v_partner_seat
      from public.seat_assignments sa
     where sa.booking_id = p_booking_id and sa.status <> 'released' and sa.participant_id <> v_unplaced[1]
     limit 1;

    if v_partner_seat is not null then
      select f.seat_id into v_seat
        from public.placement_free_seats(v_booking.event_id, v_category, p_room_ids) f
        join public.seat_adjacencies adj
          on (adj.seat_a = v_partner_seat and adj.seat_b = f.seat_id)
          or (adj.seat_b = v_partner_seat and adj.seat_a = f.seat_id)
       order by f.score, f.seat_code
       limit 1;
    else
      -- Solo : on pénalise les sièges dont l'occupation casserait des paires libres
      with f as (select * from public.placement_free_seats(v_booking.event_id, v_category, p_room_ids))
      select f.seat_id into v_seat
        from f
       order by f.score + 15 * (
                select count(*) from public.seat_adjacencies adj
                  join f f2 on f2.seat_id = case when adj.seat_a = f.seat_id then adj.seat_b else adj.seat_a end
                 where adj.seat_a = f.seat_id or adj.seat_b = f.seat_id
              ), f.seat_code
       limit 1;
    end if;

    if v_seat is null then
      return false;
    end if;

    insert into public.seat_assignments (event_id, seat_id, participant_id, booking_id, status, method, assigned_by, confirmed_at)
    values (v_booking.event_id, v_seat, v_unplaced[1], p_booking_id, v_status, p_method, auth.uid(),
            case when v_status = 'confirmed' then now() end);
    return true;
  end if;

  -- Couple : meilleure paire de sièges adjacents libres
  with f as (select * from public.placement_free_seats(v_booking.event_id, v_category, p_room_ids))
  select a.seat_id, b.seat_id into v_s1, v_s2
    from public.seat_adjacencies adj
    join f a on a.seat_id = adj.seat_a
    join f b on b.seat_id = adj.seat_b
   order by a.score + b.score + 5 * (
              select count(*) from public.seat_adjacencies adj2
                join f f3 on f3.seat_id = case when adj2.seat_a in (a.seat_id, b.seat_id) then adj2.seat_b else adj2.seat_a end
               where (adj2.seat_a in (a.seat_id, b.seat_id) or adj2.seat_b in (a.seat_id, b.seat_id))
                 and f3.seat_id not in (a.seat_id, b.seat_id)
            ), least(a.seat_code, b.seat_code)
   limit 1;

  if v_s1 is null then
    return false; -- jamais de séparation automatique d'un couple
  end if;

  insert into public.seat_assignments (event_id, seat_id, participant_id, booking_id, status, method, assigned_by, confirmed_at)
  values
    (v_booking.event_id, v_s1, v_unplaced[1], p_booking_id, v_status, p_method, auth.uid(), case when v_status = 'confirmed' then now() end),
    (v_booking.event_id, v_s2, v_unplaced[2], p_booking_id, v_status, p_method, auth.uid(), case when v_status = 'confirmed' then now() end);
  return true;
end;
$$;

-- Libère les attributions actives d'une réservation
create or replace function public.release_booking_seats(p_booking_id uuid, p_reason text)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_count int;
begin
  update public.seat_assignments
     set status = 'released', released_at = now(), release_reason = p_reason
   where booking_id = p_booking_id and status <> 'released';
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Les deux sièges sont-ils adjacents ?
create or replace function public.seats_are_adjacent(p_a uuid, p_b uuid)
returns boolean
language sql
stable
set search_path = public, extensions
as $$
  select exists (
    select 1 from public.seat_adjacencies
    where seat_a = least(p_a, p_b) and seat_b = greatest(p_a, p_b)
  )
$$;

-- Vue de diagnostic : capacité globale = somme des capacités des salles actives
create or replace view public.event_capacity
with (security_invoker = true)
as
select e.id as event_id,
       coalesce(sum(r.capacity) filter (where r.is_active), 0)::int as configured_capacity,
       (select count(*) from public.seats s join public.rooms r2 on r2.id = s.room_id
         where s.event_id = e.id and r2.is_active and s.state = 'active')::int as active_seats
from public.events e
left join public.rooms r on r.event_id = e.id
group by e.id;
