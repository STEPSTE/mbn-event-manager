-- Paiement sur place : tournée d'encaissement par les encadreurs
select tests.open_event();
create temp table u as select
  tests.create_user('finance@example.test', array['finance_manager']) as finance,
  tests.create_user('accueil@example.test', array['checkin_agent']) as agent,
  tests.create_user('root@example.test', array['super_admin']) as root;

create temp table b as select 'solo'::text as k, tests.book('student', 'solo', 'wero') as res;
insert into b select 'couple', tests.book('student', 'couple', 'cash');
create temp view bid as select k, (res ->> 'booking_id')::uuid as id, res ->> 'reference' as ref from b;

-- Par défaut : aucune échéance, donc ni expiration ni rappel automatique
select tests.ok((select hold_duration_hours is null from public.events where id = tests.event_id()), 'pas de durée de blocage par défaut');
select tests.ok((select bool_and(expires_at is null) from public.bookings where id in (select id from bid)), 'inscriptions sans échéance');
select public.job_expire_bookings();
select tests.ok((select bool_and(status = 'pending') from public.bookings where id in (select id from bid)), 'aucune expiration automatique');
select tests.eq(public.job_payment_reminders(), 0, 'aucun rappel de paiement sans échéance');

-- E-mail de confirmation : plus de coordonnées ni de justificatif
select tests.ok((select body_html like '%passage d''un encadreur%' from public.email_templates
                  where event_id = tests.event_id() and code = 'booking_confirmation'), 'e-mail 1 : paiement sur place expliqué');

-- Liste de la tournée réservée aux personnes habilitées
select tests.claims((select agent from u));
select tests.throws($$select public.admin_list_collection(tests.event_id())$$, 'PERMISSION_DENIED', 'agent d''accueil : liste d''encaissement interdite');
select tests.throws($$select public.admin_collection_payment_details(tests.event_id())$$, 'PERMISSION_DENIED', 'agent d''accueil : coordonnées de paiement interdites');
select tests.throws($$select public.admin_mark_collection_absent((select id from bid where k = 'solo'), null)$$, 'PERMISSION_DENIED',
                    'agent d''accueil : passage non traçable');

select tests.claims((select finance from u));
select tests.ok((select bool_or(m ->> 'iban' is not null) from jsonb_array_elements(public.admin_collection_payment_details(tests.event_id())) m),
                'équipe terrain : coordonnées complètes visibles (IBAN)');
select tests.eq(jsonb_array_length(public.admin_list_collection(tests.event_id())), 2, 'deux inscrits à encaisser');
select tests.eq((select (e ->> 'amount_due_cents')::int from jsonb_array_elements(public.admin_list_collection(tests.event_id())) e
                  where e ->> 'reference' = (select ref from bid where k = 'couple')), 800, 'montant à encaisser du pass duo');
select tests.eq((select jsonb_array_length(e -> 'companions') from jsonb_array_elements(public.admin_list_collection(tests.event_id())) e
                  where e ->> 'reference' = (select ref from bid where k = 'couple')), 1, 'second participant du duo affiché');
select tests.eq(jsonb_array_length(public.admin_list_collection(tests.event_id(), jsonb_build_object('search', (select ref from bid where k = 'solo')))), 1,
                'recherche par référence');

-- Absent : tracé, statut inchangé
select public.admin_mark_collection_absent((select id from bid where k = 'solo'), 'absent en cours');
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'solo')), 'pending', 'absent : inscription toujours en attente');
select tests.ok(exists (select 1 from public.booking_notes where booking_id = (select id from bid where k = 'solo') and body like '%absent en cours%'),
                'absent : note ajoutée à la réservation');
select tests.ok((select e ->> 'last_absence_at' is not null from jsonb_array_elements(public.admin_list_collection(tests.event_id())) e
                  where e ->> 'reference' = (select ref from bid where k = 'solo')), 'dernier passage sans paiement visible dans la liste');

-- Encaissé sur place : confirmation, billets, sortie de la liste
select public.admin_record_payment((select id from bid where k = 'solo'), 500, 'wero', null, 'Encaissé sur place');
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'solo')), 'confirmed', 'encaissement : réservation confirmée');
select tests.ok(exists (select 1 from public.tickets t join public.participants p on p.id = t.participant_id
                         where p.booking_id = (select id from bid where k = 'solo')), 'encaissement : billet émis');
select tests.ok(exists (select 1 from public.email_jobs where template_code = 'payment_validated' and booking_id = (select id from bid where k = 'solo')),
                'encaissement : e-mail avec billets programmé');
select tests.eq(jsonb_array_length(public.admin_list_collection(tests.event_id())), 1, 'l''inscrit payé sort de la liste');
select tests.throws($$select public.admin_mark_collection_absent((select id from bid where k = 'solo'), null)$$, 'INVALID_BOOKING_STATE',
                    'absent impossible sur une inscription déjà payée');

-- Une durée de blocage reste configurable
select tests.claims((select root from u));
select public.admin_update_event(tests.event_id(), '{"hold_duration_hours": 48}');
select tests.clear_claims();
create temp table b2 as select tests.book('student', 'solo', 'cash') as res;
select tests.ok((select (res ->> 'expires_at')::timestamptz between now() + interval '47 hours' and now() + interval '49 hours' from b2),
                'durée de blocage configurée : échéance appliquée');
select tests.claims((select root from u));
select public.admin_update_event(tests.event_id(), '{"hold_duration_hours": null}');
select tests.ok((select hold_duration_hours is null from public.events where id = tests.event_id()), 'retour à « sans échéance »');
