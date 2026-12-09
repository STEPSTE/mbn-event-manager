-- Contrôle des entrées : scénarios 21, 22 (séquentiel), 23
select tests.open_event();
create temp table u as select
  tests.create_user('finance@example.test', array['finance_manager']) as finance,
  tests.create_user('accueil@example.test', array['checkin_agent']) as agent,
  tests.create_user('chef@example.test', array['super_admin']) as chief,
  tests.create_user('obs@example.test', array['observer']) as observer;

create temp table b as select 'ok'::text as k, tests.book('student', 'couple') as res;
insert into b select 'cancel', tests.book('student', 'solo');
insert into b select 'unpaid', tests.book('student', 'solo');
create temp view bid as select k, (res ->> 'booking_id')::uuid as id from b;
select tests.pay(id, (select finance from u)) from bid where k in ('ok', 'cancel');
create temp table tk as select b.k, t.id, t.qr_token, t.participant_id from public.tickets t join bid b on b.id = t.booking_id;

-- Permission
select tests.claims((select observer from u));
select tests.throws($$select public.checkin_scan((select qr_token from tk where k = 'ok' limit 1), 'test')$$, 'PERMISSION_DENIED', 'scan réservé aux agents habilités');

-- Scénario 21 : billet valide
select tests.claims((select agent from u));
create temp table s1 as select public.checkin_scan('MBNT1.' || (select qr_token from tk where k = 'ok' order by participant_id limit 1), 'Porte A') as r;
select tests.eq((select r ->> 'result' from s1), 'valid', 'scénario 21 : billet valide accepté');
select tests.ok((select r -> 'participant' ->> 'seat_code' like 'S20%' and r -> 'participant' ->> 'room_name' is not null from s1),
                'affiche salle, table et siège');
-- Scénario 22 : second scan => déjà utilisé, avec l'heure du premier passage
create temp table s2 as select public.checkin_scan((select qr_token from tk where k = 'ok' order by participant_id limit 1), 'Porte B') as r;
select tests.eq((select r ->> 'result' from s2), 'already_used', 'scénario 22 : second scan refusé');
select tests.ok((select (r ->> 'first_checkin_at') is not null from s2), 'heure du premier passage affichée');
select tests.eq((select count(*)::int from public.checkins where status = 'active'), 1, 'un seul passage enregistré');
-- URL de billet acceptée
select tests.eq((select public.checkin_scan('https://gala.example.test/billet/' || (select qr_token from tk where k = 'ok' order by participant_id desc limit 1)) ->> 'result'),
                'valid', 'QR au format URL accepté (second billet du couple)');

-- Scénario 23 : billet annulé
select tests.claims((select chief from u));
select public.admin_cancel_booking((select id from bid where k = 'cancel'), 'Annulation test', false);
select tests.claims((select agent from u));
select tests.eq((select public.checkin_scan((select qr_token from tk where k = 'cancel')) ->> 'result'), 'cancelled', 'scénario 23 : billet annulé refusé');
select tests.eq((select public.checkin_scan('MBNT1.inconnu-inconnu-inconnu-inconnu') ->> 'result'), 'unknown', 'billet inconnu');
select tests.eq((select public.checkin_scan('n''importe quoi') ->> 'result'), 'unknown', 'QR non reconnu');

-- Billet révoqué (ancienne version) : refusé
select tests.claims((select chief from u));
select public.admin_revoke_ticket((select id from tk where k = 'ok' order by participant_id desc limit 1), 'Test révocation', true);
select tests.claims((select agent from u));
create temp table s3 as select public.checkin_scan((select qr_token from tk where k = 'ok' order by participant_id desc limit 1)) as r;
select tests.eq((select r ->> 'result' from s3), 'revoked', 'ancienne version révoquée refusée');

-- Billet d'une réservation non confirmée : aucun billet => recherche manuelle « non confirmé »
select tests.eq((select public.checkin_manual((select p.id from public.participants p where p.booking_id = (select id from bid where k = 'unpaid'))) ->> 'result'),
                'not_confirmed', 'participant non confirmé : entrée refusée');

-- Recherche manuelle et statistiques
select tests.ok(jsonb_array_length(public.checkin_search(tests.event_id(), 'Alice', null)) >= 1, 'recherche manuelle par nom');
select tests.ok(jsonb_array_length(public.checkin_search(tests.event_id(), (select res ->> 'reference' from b where k = 'ok'), null)) = 2, 'recherche par référence');
select tests.eq((public.checkin_stats(tests.event_id(), null) ->> 'present')::int, 2, 'compteur de présents');

-- Annulation d'un passage : réservée aux responsables
select tests.throws($$select public.checkin_cancel((select id from public.checkins where status = 'active' limit 1), 'erreur')$$, 'PERMISSION_DENIED',
                    'un agent ne peut pas annuler un passage');
select tests.claims((select chief from u));
select public.checkin_cancel((select id from public.checkins where status = 'active' order by checked_in_at limit 1), 'Scan par erreur');
select tests.eq((select count(*)::int from public.checkins where status = 'active'), 1, 'passage annulé par un responsable');
select tests.claims((select agent from u));
select tests.eq((select public.checkin_manual((select participant_id from tk where k = 'ok' order by participant_id limit 1), 'Accueil') ->> 'result'),
                'valid', 'validation manuelle après annulation');
select tests.clear_claims();
