-- Moteur de placement : scénarios 13, 14, 15, 19, 30
select tests.open_event();

-- Scénario 14 : priorité de l'administration sur les places avant
create temp table b as select 'staff1'::text as k, tests.book('staff', 'solo') as res;
select tests.eq((select s.zone::text from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                  where sa.booking_id = (select (res ->> 'booking_id')::uuid from b where k = 'staff1')), 'admin',
                'scénario 14 : un membre de l''administration est placé en zone prioritaire');
select tests.ok((select s.front_distance <= (select min(front_distance) + 1 from public.seats where room_id = s.room_id and zone = 'admin')
                   from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                  where sa.booking_id = (select (res ->> 'booking_id')::uuid from b where k = 'staff1')),
                'scénario 14 : au plus près de l''avant');

-- Scénario 15 : répartition de l'administration entre les salles
insert into b select 'staff2', tests.book('staff', 'solo');
insert into b select 'staff3', tests.book('staff', 'solo');
select tests.eq((select count(distinct s.room_id)::int from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                   join b on (b.res ->> 'booking_id')::uuid = sa.booking_id where b.k like 'staff%'), 3,
                'scénario 15 : les trois premiers membres de l''administration sont répartis dans les trois salles');
-- 32 membres de l'administration : répartition proportionnelle aux quotas (20/6/6)
insert into b select 'staffx' || g, tests.book('staff', 'solo') from generate_series(4, 32) g;
select tests.eq((select count(*)::int from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                  join public.rooms r on r.id = s.room_id join public.bookings bk on bk.id = sa.booking_id
                  join public.participant_categories c on c.id = bk.category_id where r.code = 'S204' and c.code = 'staff'), 20,
                'quota respecté : 20 administratifs en salle 204');
select tests.eq((select count(*)::int from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                  join public.rooms r on r.id = s.room_id where r.code = 'S205'), 6, 'quota respecté : 6 en salle 205');
select tests.ok((select bool_and(s.zone = 'admin') from public.seat_assignments sa join public.seats s on s.id = sa.seat_id), 'tous en zone prioritaire');

-- Étudiants : ordre de remplissage des salles, jamais sur une place prioritaire avant libération
insert into b select 'st1', tests.book('student', 'solo');
select tests.eq((select r.code from public.seat_assignments sa join public.seats s on s.id = sa.seat_id join public.rooms r on r.id = s.room_id
                  where sa.booking_id = (select (res ->> 'booking_id')::uuid from b where k = 'st1')), 'S204',
                'étudiant placé en priorité dans la salle principale (S204)');

-- Scénario 13 : placement adjacent d'un couple
insert into b select 'couple1', tests.book('student', 'couple');
select tests.ok(public.seats_are_adjacent(
                  (select min(seat_id::text)::uuid from public.seat_assignments where booking_id = (select (res ->> 'booking_id')::uuid from b where k = 'couple1')),
                  (select max(seat_id::text)::uuid from public.seat_assignments where booking_id = (select (res ->> 'booking_id')::uuid from b where k = 'couple1'))),
                'scénario 13 : les deux membres du couple sont sur des sièges adjacents');
select tests.eq((select count(distinct s.room_id)::int from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                  where sa.booking_id = (select (res ->> 'booking_id')::uuid from b where k = 'couple1')), 1, 'couple dans la même salle');

-- Remplissage complet : 128 places hors zones prioritaires pour les étudiants
insert into b select 'stx' || g, tests.book('student', 'solo') from generate_series(1, 125) g;
select tests.eq((select count(*)::int from public.seat_assignments where status <> 'released'), 160, '160 places attribuées');
select tests.eq((select count(distinct seat_id)::int from public.seat_assignments where status <> 'released'), 160, 'aucun siège attribué deux fois');
select tests.ok(not exists (select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                              join public.bookings bk on bk.id = sa.booking_id join public.participant_categories c on c.id = bk.category_id
                             where c.code = 'student' and s.zone = 'admin'), 'aucun étudiant sur une place prioritaire non libérée');
select tests.ok((select bool_and(n <= capacity) from (select r.capacity, count(sa.id) n from public.rooms r join public.seats s on s.room_id = r.id
                  left join public.seat_assignments sa on sa.seat_id = s.id and sa.status <> 'released' group by r.id) x),
                'capacité de chaque salle respectée');

-- Scénario 19 : tentative de dépassement des 160 places
select tests.throws($$select tests.book('student', 'solo')$$, 'NO_SEATS_AVAILABLE', 'scénario 19 : 161e place refusée (étudiant)');
select tests.throws($$select tests.book('staff', 'solo')$$, 'NO_SEATS_AVAILABLE', 'scénario 19 : 161e place refusée (administration)');
select tests.eq((select count(*)::int from public.bookings where status in ('pending', 'confirmed')), 160 - 1, '159 réservations (dont un couple) pour 160 places');
select tests.eq((public.get_public_event(null) -> 'capacity' ->> 'available')::int, 0, 'disponibilité publique = 0');
select tests.ok(not ((public.get_public_event(null) -> 'categories' -> 0 -> 'passes' -> 0 ->> 'available')::boolean), 'pass affiché indisponible');

-- Liste d'attente
select tests.eq((select tests.book('student', 'couple', 'wero', '{"accept_waitlist": true}'::jsonb) ->> 'status'), 'waitlisted',
                'inscription en liste d''attente proposée quand la salle est complète');
select tests.eq((select count(*)::int from public.waitlist where status = 'waiting'), 1, 'réservation en liste d''attente');
select tests.ok(not exists (select 1 from public.seat_assignments sa join public.bookings bk on bk.id = sa.booking_id
                             where bk.status = 'waitlisted' and sa.status <> 'released'), 'aucun siège pour une réservation en liste d''attente');
