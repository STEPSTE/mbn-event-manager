-- Parcours public : scénarios 1 à 8 (pass et moyens de paiement), validations serveur
select tests.open_event();

-- Événement public
select tests.ok(public.get_public_event(null) -> 'event' ->> 'name' = 'Gala de Noël MBN', 'événement publié visible');
select tests.eq((public.get_public_event(null) -> 'capacity' ->> 'total')::int, 160, 'capacité publique = 160');
select tests.eq(jsonb_array_length(public.get_public_event(null) -> 'categories'), 2, 'deux catégories proposées (étudiant / administration)');
select tests.eq(jsonb_array_length(public.get_public_event(null) -> 'payment_methods'), 4, 'quatre moyens de paiement');
select tests.ok(not (public.get_public_event(null)::text like '%ip_salt%'), 'aucun paramètre privé exposé');

-- Scénarios 1 à 4 : les quatre pass
create temp table r as select 1 as n, tests.book('student', 'solo', 'wero') as res;
insert into r select 2, tests.book('student', 'couple', 'paypal');
insert into r select 3, tests.book('staff', 'solo', 'bank_transfer');
insert into r select 4, tests.book('staff', 'couple', 'cash');
select tests.eq((select (res ->> 'total_cents')::int from r where n = 1), 500, 'scénario 1 : étudiant solo à 5 €');
select tests.eq((select (res ->> 'total_cents')::int from r where n = 2), 800, 'scénario 2 : étudiant couple à 8 €');
select tests.eq((select (res ->> 'total_cents')::int from r where n = 3), 500, 'scénario 3 : administration solo à 5 €');
select tests.eq((select (res ->> 'total_cents')::int from r where n = 4), 1000, 'scénario 4 : administration couple à 10 €');
select tests.eq((select res ->> 'payment_method' from r where n = 1), 'wero', 'scénario 5 : paiement Wero');
select tests.eq((select res ->> 'payment_method' from r where n = 2), 'paypal', 'scénario 6 : paiement PayPal');
select tests.eq((select res ->> 'payment_method' from r where n = 3), 'bank_transfer', 'scénario 7 : virement bancaire');
select tests.eq((select res ->> 'payment_method' from r where n = 4), 'cash', 'scénario 8 : espèces');

select tests.ok((select bool_and(res ->> 'reference' ~ '^GALA-[A-Z0-9]{6}$') from r), 'référence unique au format GALA-XXXXXX');
select tests.ok((select bool_and(length(res ->> 'tracking_token') >= 30) from r), 'jeton de suivi sécurisé renvoyé');
select tests.ok((select bool_and(res ->> 'status' = 'pending' and res ->> 'payment_status' = 'unpaid') from r), 'statut « en attente de paiement »');
select tests.ok((select bool_and(res ->> 'expires_at' is null) from r),
                'paiement sur place : places bloquées sans échéance automatique par défaut');

-- Participants et places temporaires
select tests.eq((select count(*)::int from public.participants p join r on (r.res ->> 'booking_id')::uuid = p.booking_id), 6, '6 participants pour 4 réservations');
select tests.eq((select count(*)::int from public.seat_assignments sa join r on (r.res ->> 'booking_id')::uuid = sa.booking_id where sa.status = 'temporary'), 6,
                '6 places bloquées temporairement (attribution automatique)');
select tests.eq((select category_verification::text from public.bookings where id = (select (res ->> 'booking_id')::uuid from r where n = 3)), 'pending',
                'catégorie administration à vérifier par un gestionnaire');
select tests.eq((select category_verification::text from public.bookings where id = (select (res ->> 'booking_id')::uuid from r where n = 1)), 'not_required',
                'catégorie étudiant sans vérification');

-- E-mail 1 en file d'attente
select tests.eq((select count(*)::int from public.email_jobs j join r on (r.res ->> 'booking_id')::uuid = j.booking_id where j.template_code = 'booking_confirmation'), 4,
                'e-mail de confirmation programmé pour chaque réservation');
select tests.ok(not exists (select 1 from public.email_jobs where payload ? 'tracking_token'), 'aucun jeton stocké dans la file d''e-mails');

-- Suivi sécurisé
select tests.eq((public.get_booking_by_token(r.res ->> 'reference', r.res ->> 'tracking_token') -> 'booking' ->> 'reference'), r.res ->> 'reference',
                'suivi sécurisé par référence + jeton') from r where n = 2;
select tests.eq(jsonb_array_length(public.get_booking_by_token(r.res ->> 'reference', r.res ->> 'tracking_token') -> 'participants'), 2,
                'suivi : deux participants pour un couple') from r where n = 2;
select tests.ok((public.get_booking_by_token(r.res ->> 'reference', r.res ->> 'tracking_token') -> 'participants' -> 0 -> 'placement') = 'null'::jsonb,
                'placement non communiqué avant confirmation') from r where n = 2;
select tests.eq((public.get_booking_by_token(r.res ->> 'reference', r.res ->> 'tracking_token') -> 'payment_instructions' ->> 'label'),
                'Virement bancaire', 'mode de paiement choisi affiché') from r where n = 3;
select tests.ok((public.get_booking_by_token(r.res ->> 'reference', r.res ->> 'tracking_token') -> 'payment_instructions' ->> 'iban') is null,
                'paiement sur place : IBAN jamais exposé au participant') from r where n = 3;
select tests.ok(not exists (select 1 from jsonb_array_elements(public.get_public_event() -> 'payment_methods') m where m ? 'iban' or m ? 'phone' or m ? 'email'),
                'page publique : aucune coordonnée de paiement exposée');
select tests.throws($$select public.get_booking_by_token((select res ->> 'reference' from r where n = 1), 'mauvais-jeton-mauvais-jeton-xx')$$,
                    'BOOKING_NOT_FOUND', 'jeton invalide refusé');

-- Déclaration d'une référence de transaction => « paiement à vérifier »
select tests.eq((select public.declare_payment(res ->> 'reference', res ->> 'tracking_token', 'WERO-123', 'payé ce matin') ->> 'payment_status' from r where n = 1),
                'verifying', 'déclaration de paiement => en cours de vérification');
select tests.eq((select count(*)::int from public.email_jobs where template_code = 'proof_received'), 1, 'e-mail 2 (justificatif reçu) programmé');
select tests.ok((select status = 'declared' from public.payments where transaction_reference = 'WERO-123'), 'un justificatif ne valide jamais automatiquement un paiement');
select tests.eq((select tests.book('student', 'solo', 'wero', '{"transaction_reference":"TX-999"}'::jsonb) ->> 'payment_status'), 'verifying',
                'référence fournie dès l''étape 3 => paiement à vérifier');

-- Validations serveur
select tests.throws($$select public.create_booking(tests.payload('student', 'solo', 'wero', 'pas-un-email'))$$, 'INVALID_EMAIL', 'e-mail invalide refusé');
select tests.throws($$select public.create_booking(tests.payload('student', 'solo') || '{"consent": false}')$$, 'CONSENT_REQUIRED', 'consentement obligatoire');
select tests.throws($$select public.create_booking(tests.payload('student', 'solo') || '{"website": "http://spam"}')$$, 'SPAM_DETECTED', 'champ piège anti-spam');
select tests.throws($$select public.create_booking(tests.payload('student', 'solo') || jsonb_build_object('started_at', (extract(epoch from now()) * 1000)::bigint))$$,
                    'SPAM_DETECTED', 'formulaire envoyé trop vite refusé');
select tests.throws($$select public.create_booking(tests.payload('student', 'solo') || '{"payment_method": "bitcoin"}')$$, 'INVALID_PAYMENT_METHOD', 'moyen de paiement inconnu refusé');
select tests.throws($$select public.create_booking(tests.payload('student', 'solo') || jsonb_build_object('ticket_type_id', tests.ticket_type('staff', 'solo')))$$,
                    'INVALID_TICKET_TYPE', 'pass d''une autre catégorie refusé');
select tests.throws($$select public.create_booking(tests.payload('student', 'couple') || jsonb_build_object('participants', (tests.payload('student', 'couple') -> 'participants') - 1))$$,
                    'INVALID_PARTICIPANT_COUNT', 'pass couple sans second participant refusé');
select tests.throws($$select public.create_booking(jsonb_set(tests.payload('student', 'solo'), '{participants,0,class_name}', 'null'))$$,
                    'INVALID_PARTICIPANT', 'classe obligatoire pour un étudiant');
select tests.throws($$select public.create_booking(jsonb_set(tests.payload('staff', 'solo'), '{participants,0,job_title}', 'null'))$$,
                    'INVALID_PARTICIPANT', 'fonction obligatoire pour l''administration');
select tests.throws($$select public.create_booking(jsonb_set(tests.payload('student', 'solo'), '{participants,0,phone}', '"abc"'))$$,
                    'INVALID_PHONE', 'téléphone invalide refusé');
select tests.throws($$select public.create_booking(tests.payload('student', 'solo') || '{"category": "guest"}')$$, 'INVALID_CATEGORY',
                    'catégorie « invité » non réservable directement');

-- Limitation des réservations multiples par e-mail (2 par défaut)
select public.create_booking(tests.payload('student', 'solo', 'wero', 'meme@example.test'));
select public.create_booking(tests.payload('student', 'solo', 'wero', 'meme@example.test'));
select tests.throws($$select public.create_booking(tests.payload('student', 'solo', 'wero', 'MEME@example.test'))$$, 'TOO_MANY_BOOKINGS',
                    'au-delà de 2 réservations actives par e-mail : refus');

-- Limitation de débit par adresse IP
select set_config('request.headers', '{"x-forwarded-for": "203.0.113.7"}', false);
select count(*) from (select public.create_booking(tests.payload('student', 'solo')) from generate_series(1, 6)) x;
select tests.throws($$select public.create_booking(tests.payload('student', 'solo'))$$, 'RATE_LIMITED', 'limitation du nombre de requêtes par IP');
select tests.ok(not exists (select 1 from public.rate_limits where key like '%203.0.113.7%'), 'adresse IP jamais stockée en clair');
select set_config('request.headers', '', false);

-- Modification tarifaire : non rétroactive
update public.ticket_types set price_cents = 1200 where id = tests.ticket_type('student', 'couple');
select tests.eq((select total_cents from public.bookings where id = (select (res ->> 'booking_id')::uuid from r where n = 2)), 800,
                'changement de tarif sans effet sur les réservations existantes');
select tests.eq((select tests.book('student', 'couple') ->> 'total_cents')::int, 1200, 'nouveau tarif appliqué aux nouvelles réservations');

-- Fenêtre de réservation
update public.events set booking_closes_at = now() - interval '1 minute', booking_opens_at = now() - interval '2 days' where id = tests.event_id();
select tests.throws($$select public.create_booking(tests.payload('student', 'solo'))$$, 'BOOKING_CLOSED', 'réservations closes après la date de clôture');
select tests.eq(public.get_public_event(null) ->> 'booking_state', 'closed', 'état public « fermé »');
