-- Placement manuel : scénarios 16, 17, 27 + garde-fous couples, réorganisation, éditeur
select tests.open_event();
create temp table u as select
  tests.create_user('placement@example.test', array['placement_manager']) as placer,
  tests.create_user('finance@example.test', array['finance_manager']) as finance,
  tests.create_user('obs@example.test', array['observer']) as observer;

create temp table b as select 's1'::text as k, tests.book('student', 'solo') as res;
insert into b select 's2', tests.book('student', 'solo');
insert into b select 'c1', tests.book('student', 'couple');
create temp view bid as select k, (res ->> 'booking_id')::uuid as id from b;
create temp view seat_of as
  select p.booking_id, p.position, p.id as participant_id, sa.seat_id, s.code
    from public.participants p join public.seat_assignments sa on sa.participant_id = p.id and sa.status <> 'released'
    join public.seats s on s.id = sa.seat_id;

-- Permissions
select tests.claims((select observer from u));
select tests.throws($$select public.admin_move_participant((select participant_id from seat_of where booking_id = (select id from bid where k = 's1')),
                     (select id from public.seats where code = 'S205-T03-P01'), '{}')$$, 'PERMISSION_DENIED', 'un observateur ne peut pas déplacer');

-- Scénario 16 : modification manuelle d'une place
select tests.claims((select placer from u));
select public.admin_move_participant((select participant_id from seat_of where booking_id = (select id from bid where k = 's1')),
                                     (select id from public.seats where code = 'S205-T03-P01'), '{}');
select tests.eq((select code from seat_of where booking_id = (select id from bid where k = 's1')), 'S205-T03-P01', 'scénario 16 : déplacement manuel (changement de salle)');
select tests.ok((select locked from public.seat_assignments where booking_id = (select id from bid where k = 's1') and status <> 'released'),
                'placement manuel verrouillé par défaut');
select tests.throws($$select public.admin_move_participant((select participant_id from seat_of where booking_id = (select id from bid where k = 's2')),
                     (select id from public.seats where code = 'S205-T03-P01'), '{}')$$, 'SEAT_OCCUPIED', 'impossible d''attribuer un siège occupé');

-- Scénario 17 : échange de deux sièges
create temp table before_swap as select k, (select code from seat_of where booking_id = bid.id) as code from bid where k in ('s1', 's2');
select public.admin_swap_seats((select seat_id from seat_of where booking_id = (select id from bid where k = 's1')),
                               (select seat_id from seat_of where booking_id = (select id from bid where k = 's2')), '{}');
select tests.eq((select code from seat_of where booking_id = (select id from bid where k = 's1')), (select code from before_swap where k = 's2'), 'scénario 17 : échange A→B');
select tests.eq((select code from seat_of where booking_id = (select id from bid where k = 's2')), (select code from before_swap where k = 's1'), 'scénario 17 : échange B→A');

-- Couple : impossible de séparer sans confirmation explicite
select tests.throws($$select public.admin_move_participant((select participant_id from seat_of where booking_id = (select id from bid where k = 'c1') and position = 1),
                     (select id from public.seats where code = 'S203-T05-P01'), '{}')$$, 'COUPLE_WOULD_BE_SEPARATED', 'séparation d''un couple bloquée');
select tests.throws($$select public.admin_move_couple((select id from bid where k = 'c1'),
                     (select id from public.seats where code = 'S203-T05-P01'), (select id from public.seats where code = 'S203-T05-P03'), '{}')$$,
                    'SEATS_NOT_ADJACENT', 'déplacement d''un couple vers deux sièges non adjacents refusé');
select public.admin_move_couple((select id from bid where k = 'c1'),
                                (select id from public.seats where code = 'S203-T05-P01'), (select id from public.seats where code = 'S203-T05-P02'), '{}');
select tests.eq((select string_agg(code, ',' order by position) from seat_of where booking_id = (select id from bid where k = 'c1')), 'S203-T05-P01,S203-T05-P02',
                'déplacement simultané d''un couple vers deux sièges adjacents');

-- Scénario 27 : modification d'un placement après émission du billet
select tests.pay((select id from bid where k = 's2'), (select finance from u));
create temp table t_before as select id, qr_token, snapshot ->> 'seat_code' as seat from public.tickets where booking_id = (select id from bid where k = 's2');
select tests.claims((select placer from u));
select public.admin_move_participant((select participant_id from seat_of where booking_id = (select id from bid where k = 's2')),
                                     (select id from public.seats where code = 'S205-T03-P05'), '{}');
select tests.eq((select status::text from public.tickets where id = (select id from t_before)), 'revoked', 'scénario 27 : ancienne version du billet révoquée');
select tests.ok((select t.version = 2 and t.snapshot ->> 'seat_code' = 'S205-T03-P05' and t.qr_token <> (select qr_token from t_before)
                   from public.tickets t where t.booking_id = (select id from bid where k = 's2') and t.status = 'active'),
                'nouvelle version du billet avec le nouveau siège et un nouveau QR');
select tests.ok((select supersedes_ticket_id = (select id from t_before) from public.tickets where booking_id = (select id from bid where k = 's2') and status = 'active'),
                'historique des versions conservé');
select tests.ok(exists (select 1 from public.email_jobs where template_code = 'placement_changed' and booking_id = (select id from bid where k = 's2')),
                'e-mail 6 (modification de placement) programmé');
select tests.ok(exists (select 1 from public.audit_logs where action = 'placement.moved' and entity_id = (select id from bid where k = 's2')),
                'modification tracée dans l''historique');

-- Blocage d'un siège occupé refusé ; blocage d'une table
select tests.throws($$select public.admin_set_seats_state(array[(select id from public.seats where code = 'S205-T03-P05')], 'blocked', 'test')$$,
                    'SEAT_OCCUPIED', 'impossible de bloquer une place occupée');
select tests.ok((public.admin_set_seats_state(array[(select id from public.seats where code = 'S205-T04-P01')], 'blocked', 'Pilier') ->> 'updated')::int = 1,
                'blocage d''une place libre');

-- Réorganisation : aperçu sans effet, application contrôlée
update public.seat_assignments set locked = false;
create temp table prev as select public.admin_reorganize(tests.event_id(), '{}'::jsonb, false) as plan;
create temp table snapshot_seats as select participant_id, seat_id from public.seat_assignments where status <> 'released';
select tests.ok((select jsonb_array_length(plan -> 'moves') >= 1 from prev), 'l''aperçu propose des déplacements');
select tests.ok(not exists (select 1 from snapshot_seats s join public.seat_assignments sa on sa.participant_id = s.participant_id and sa.status <> 'released'
                             where sa.seat_id <> s.seat_id), 'l''aperçu ne modifie rien');
select tests.ok(not exists (select 1 from prev, jsonb_array_elements(plan -> 'moves') m
                             where (m ->> 'booking_id')::uuid = (select id from bid where k = 's2')),
                'les participants disposant d''un billet ne sont pas déplacés silencieusement');
select tests.throws($$select public.admin_reorganize(tests.event_id(), '{}'::jsonb, true, 'mauvaise-empreinte')$$, 'PLAN_CHANGED', 'application refusée si l''aperçu est obsolète');
select public.admin_reorganize(tests.event_id(), '{}'::jsonb, true, (select plan ->> 'hash' from prev));
select tests.ok(public.seats_are_adjacent((select min(seat_id::text)::uuid from seat_of where booking_id = (select id from bid where k = 'c1')),
                                          (select max(seat_id::text)::uuid from seat_of where booking_id = (select id from bid where k = 'c1'))),
                'après réorganisation, le couple reste adjacent');
select tests.eq((select count(distinct seat_id)::int from public.seat_assignments where status <> 'released'),
                (select count(*)::int from public.seat_assignments where status <> 'released'), 'aucun doublon après réorganisation');

-- Libération d'une place
select public.admin_release_seat((select seat_id from seat_of where booking_id = (select id from bid where k = 's1')), 'Test');
select tests.ok((select needs_attention from public.bookings where id = (select id from bid where k = 's1')), 'réservation signalée après libération');
select tests.eq((public.admin_auto_place(tests.event_id(), null) ->> 'placed')::int, 1, 'placement automatique des participants sans place');

-- Éditeur de plan : capacité et places occupées protégées
select tests.throws($$select public.admin_save_room_layout((select id from public.rooms where code = 'S205'), '{"tables": []}'::jsonb)$$,
                    'TABLE_OCCUPIED', 'suppression d''une table occupée refusée');
select tests.throws($$select public.admin_save_room_layout((select id from public.rooms where code = 'S203'),
                     jsonb_build_object('tables', jsonb_build_array(jsonb_build_object('label', 'R01', 'kind', 'row', 'x', 500, 'y', 300, 'width', 1400, 'height', 20,
                       'seat_count', 31, 'seats', (select jsonb_agg(jsonb_build_object('seat_number', g, 'x', 40 * g, 'y', 300)) from generate_series(1, 31) g)))))$$,
                    'ROOM_CAPACITY_EXCEEDED', 'plan dépassant la capacité de la salle refusé');
select tests.clear_claims();
