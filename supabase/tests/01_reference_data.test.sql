-- Données de référence : salles, capacités, tarifs, rôles, plans provisoires
select tests.eq((select count(*)::int from public.rooms where event_id = tests.event_id()), 3, 'trois salles configurées');
select tests.eq((select sum(capacity)::int from public.rooms where event_id = tests.event_id() and is_active), 160, 'capacité globale calculée = 160');
select tests.eq((select capacity from public.rooms where code = 'S204'), 100, 'Salle 204 : 100 places');
select tests.eq((select capacity from public.rooms where code = 'S205'), 30, 'Salle 205 : 30 places');
select tests.eq((select capacity from public.rooms where code = 'S203'), 30, 'Salle 203 : 30 places');
select tests.eq((select count(*)::int from public.seats where event_id = tests.event_id()), 160, '160 sièges physiques générés');
select tests.eq((select count(distinct code)::int from public.seats), 160, 'identifiants de sièges uniques');
select tests.ok(exists (select 1 from public.seats where code = 'S204-T01-P01'), 'format d''identifiant S204-T01-P01');
select tests.eq((select fill_order from public.rooms where code = 'S204'), 1, 'Salle 204 prioritaire dans l''ordre de remplissage');

select tests.eq((select price_cents from public.ticket_types where id = tests.ticket_type('student', 'solo')), 500, 'Étudiant solo = 5 €');
select tests.eq((select price_cents from public.ticket_types where id = tests.ticket_type('student', 'couple')), 800, 'Étudiant couple = 8 €');
select tests.eq((select price_cents from public.ticket_types where id = tests.ticket_type('staff', 'solo')), 500, 'Administration solo = 5 €');
select tests.eq((select price_cents from public.ticket_types where id = tests.ticket_type('staff', 'couple')), 1000, 'Administration couple = 10 €');
select tests.eq((select seats_count from public.ticket_types where id = tests.ticket_type('staff', 'couple')), 2, 'pass couple = 2 places');

select tests.eq((select count(*)::int from public.seats s join public.rooms r on r.id = s.room_id where r.code = 'S204' and s.zone = 'admin'), 20, '20 places prioritaires administration en salle 204');
select tests.eq((select count(*)::int from public.seats s join public.rooms r on r.id = s.room_id where r.code = 'S205' and s.zone = 'admin'), 6, '6 places prioritaires en salle 205');
select tests.eq((select count(*)::int from public.seats s join public.rooms r on r.id = s.room_id where r.code = 'S203' and s.zone = 'admin'), 6, '6 places prioritaires en salle 203');
select tests.ok((select avg(front_distance) from public.seats where zone = 'admin' and room_id = (select id from public.rooms where code = 'S204'))
              < (select avg(front_distance) from public.seats where zone = 'general' and room_id = (select id from public.rooms where code = 'S204')),
               'les places prioritaires sont à l''avant de la salle');

-- Adjacences : chaque siège d'une table ronde a exactement 2 voisins
select tests.ok((select bool_and(n = 2) from (
  select s.id, (select count(*) from public.seat_adjacencies a where a.seat_a = s.id or a.seat_b = s.id) as n from public.seats s) x),
  'chaque siège de table ronde possède deux voisins adjacents');
select tests.ok(not exists (select 1 from public.seat_adjacencies a join public.seats x on x.id = a.seat_a join public.seats y on y.id = a.seat_b
                             where x.table_id <> y.table_id), 'aucune adjacence entre deux tables différentes');

select tests.eq((select count(*)::int from public.roles), 6, 'six rôles applicatifs');
select tests.eq((select count(*)::int from public.role_permissions rp join public.roles r on r.id = rp.role_id where r.code = 'super_admin'),
                (select count(*)::int from public.permissions), 'le super administrateur dispose de toutes les permissions');
select tests.ok(not exists (select 1 from public.role_permissions rp join public.roles r on r.id = rp.role_id
                             where r.code = 'checkin_agent' and rp.permission_code <> 'checkin.scan'), 'agent d''accueil : scan uniquement');
select tests.eq((select count(*)::int from public.email_templates where event_id = tests.event_id()), 15, 'modèles d''e-mails installés');
select tests.eq((select status from public.events where id = tests.event_id()), 'draft', 'événement créé en brouillon (aucune date inventée)');
select tests.ok((select starts_at is null from public.events where id = tests.event_id()), 'heure de début non inventée (à confirmer par l''organisation)');
select tests.eq((select address from public.events where id = tests.event_id()), '38 avenue de Lingenfeld, 77200 Torcy', 'lieu communiqué par l''organisation enregistré');
select tests.ok((select layout_validated = false from public.rooms where code = 'S204'), 'plans marqués « provisoires » tant qu''ils ne sont pas validés');

-- Une réservation publique est refusée tant que l'événement est en brouillon
select tests.ok(public.get_public_event(null) is null, 'aucun événement public tant qu''il est en brouillon');
select tests.throws($$select public.create_booking(tests.payload('student', 'solo'))$$, 'BOOKING_CLOSED', 'réservation refusée en brouillon');

-- Capacité : impossible d'ajouter un siège au-delà de la capacité de la salle
select tests.throws($$
  insert into public.seats (event_id, room_id, table_id, seat_number, code)
  select s.event_id, s.room_id, s.table_id, 99, 'S205-T01-P99' from public.seats s where s.code = 'S205-T01-P01';
  set constraints all immediate;
$$, 'ROOM_CAPACITY_EXCEEDED', 'capacité de salle impérative (trigger)');
select tests.throws($$update public.rooms set capacity = 20 where code = 'S205'$$, 'ROOM_CAPACITY_EXCEEDED', 'réduction de capacité sous le nombre de sièges refusée');
