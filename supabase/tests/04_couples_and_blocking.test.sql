-- Scénario 30 : couple lorsqu'il ne reste aucune paire adjacente ; places bloquées,
-- zones réservées, tables bloquées, libération des places prioritaires
select tests.open_event();

-- On ne laisse libres que des sièges isolés (numéros impairs d'une table de 10)
update public.seats set state = 'blocked', block_reason = 'test'
 where not (code like 'S204-T06-P%' and seat_number % 2 = 1);
select tests.eq((public.get_public_event(null) -> 'availability' -> 'student' ->> 'free_seats')::int, 5, '5 sièges libres isolés');
select tests.ok(not (public.get_public_event(null) -> 'availability' -> 'student' ->> 'couple_available')::boolean,
                'aucune paire adjacente disponible : pass couple indisponible');
select tests.throws($$select tests.book('student', 'couple')$$, 'NO_SEATS_AVAILABLE',
                    'scénario 30 : un couple n''est jamais séparé automatiquement');
select tests.eq((select count(*)::int from public.seat_assignments where status <> 'released'), 0, 'aucune place consommée par la tentative');
select tests.eq((select tests.book('student', 'couple', 'wero', '{"accept_waitlist": true}'::jsonb) ->> 'status'), 'waitlisted',
                'scénario 30 : proposition de liste d''attente');
select tests.eq((select tests.book('student', 'solo') ->> 'status'), 'pending', 'un solo peut encore être placé sur un siège isolé');

-- Places bloquées et zones réservées exclues
select tests.ok(not exists (select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                             where sa.status <> 'released' and s.state <> 'active'), 'aucune attribution sur une place bloquée');
update public.seats set state = 'active', block_reason = null;
update public.seats set zone = 'reserved' where code like 'S204-T06-%' and zone <> 'admin' and not exists (
  select 1 from public.seat_assignments sa where sa.seat_id = seats.id and sa.status <> 'released');
update public.room_tables set is_blocked = true where label = 'T07' and room_id = (select id from public.rooms where code = 'S204');
select count(*) from (select tests.book('student', 'solo') from generate_series(1, 40)) x;
select tests.ok(not exists (select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                             where sa.status <> 'released' and s.zone = 'reserved'), 'zone réservée exclue de l''attribution automatique');
select tests.ok(not exists (select 1 from public.seat_assignments sa join public.seats s on s.id = sa.seat_id join public.room_tables t on t.id = s.table_id
                             where sa.status <> 'released' and t.is_blocked), 'table bloquée exclue de l''attribution automatique');

-- Liste d'attente : proposition automatique dès qu'une paire se libère
select tests.ok((select status = 'waitlisted' from public.bookings where id = (select booking_id from public.waitlist limit 1)), 'couple toujours en attente');
select public.process_waitlist(tests.event_id());
select tests.eq((select status::text from public.bookings where id = (select booking_id from public.waitlist limit 1)), 'pending',
                'des places adjacentes se libèrent : la liste d''attente est servie automatiquement');
select tests.ok(exists (select 1 from public.email_jobs where template_code = 'waitlist_offer'), 'e-mail « une place s''est libérée » programmé');

-- Libération des places prioritaires inutilisées à la date configurée
update public.seats set state = 'blocked' where zone <> 'admin'
  and not exists (select 1 from public.seat_assignments sa where sa.seat_id = seats.id and sa.status <> 'released');
select tests.throws($$select tests.book('student', 'solo')$$, 'NO_SEATS_AVAILABLE', 'places prioritaires fermées aux étudiants avant libération');
update public.events set admin_priority_release_at = now() - interval '1 minute' where id = tests.event_id();
create temp table late as select tests.book('student', 'solo') as res;
select tests.eq((select s.zone::text from public.seat_assignments sa join public.seats s on s.id = sa.seat_id
                  where sa.booking_id = (select (res ->> 'booking_id')::uuid from late)), 'admin',
                'après la date de libération, les places prioritaires inutilisées sont ouvertes aux étudiants');
