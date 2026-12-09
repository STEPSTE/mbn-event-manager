-- Paiements et billets : scénarios 9, 10, 11, 12 + vérification de catégorie,
-- paiements partiels, remboursements, idempotence des e-mails
select tests.open_event();
create temp table u as select
  tests.create_user('finance@example.test', array['finance_manager']) as finance,
  tests.create_user('billetterie@example.test', array['ticketing_manager']) as manager,
  tests.create_user('accueil@example.test', array['checkin_agent']) as agent;

create temp table b as select 'solo'::text as k, tests.book('student', 'solo', 'bank_transfer') as res;
insert into b select 'couple', tests.book('student', 'couple', 'paypal');
insert into b select 'staff', tests.book('staff', 'couple', 'cash');
create temp view bid as select k, (res ->> 'booking_id')::uuid as id, res ->> 'reference' as ref, res ->> 'tracking_token' as tok from b;

-- Seule une personne habilitée peut valider un paiement
select tests.claims((select agent from u));
select tests.throws($$select public.admin_record_payment((select id from bid where k = 'solo'), 500, 'bank_transfer', 'X', null)$$,
                    'PERMISSION_DENIED', 'un agent d''accueil ne peut pas valider de paiement');
select tests.claims((select manager from u));
select tests.throws($$select public.admin_record_payment((select id from bid where k = 'solo'), 500, 'bank_transfer', 'X', null)$$,
                    'PERMISSION_DENIED', 'un gestionnaire de billetterie ne valide pas les paiements (séparation des rôles)');

-- Scénario 10 : refus d'un justificatif (correction demandée)
select tests.clear_claims();
select public.declare_payment(ref, tok, 'VIR-001', null) from bid where k = 'solo';
select tests.claims((select finance from u));
select public.admin_reject_payment((select id from public.payments where transaction_reference = 'VIR-001'), 'Montant illisible sur le justificatif', true);
select tests.eq((select payment_status::text from public.bookings where id = (select id from bid where k = 'solo')), 'refused',
                'scénario 10 : justificatif refusé => paiement « refusé »');
select tests.ok(exists (select 1 from public.email_jobs where template_code = 'payment_correction'
                         and booking_id = (select id from bid where k = 'solo')), 'e-mail 4 (paiement à corriger) programmé');
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'solo')), 'pending', 'réservation toujours en attente');

-- Scénario 9 + 11 : validation manuelle et génération automatique du billet
select tests.clear_claims();
select public.declare_payment(ref, tok, 'VIR-002', 'nouveau virement') from bid where k = 'solo';
select tests.claims((select finance from u));
select public.admin_validate_payment((select id from public.payments where transaction_reference = 'VIR-002'), null, 'Reçu sur le compte');
select tests.eq((select payment_status::text from public.bookings where id = (select id from bid where k = 'solo')), 'paid', 'scénario 9 : paiement validé manuellement');
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'solo')), 'confirmed', 'réservation confirmée');
select tests.ok((select validated_by = (select finance from u) and validated_at is not null from public.payments where transaction_reference = 'VIR-002'),
                'identité du gestionnaire et horodatage conservés');
select tests.eq((select count(*)::int from public.tickets where booking_id = (select id from bid where k = 'solo') and status = 'active'), 1,
                'scénario 11 : billet généré automatiquement');
select tests.eq((select status::text from public.seat_assignments where booking_id = (select id from bid where k = 'solo') and status <> 'released'),
                'confirmed', 'placement confirmé');
select tests.ok((select length(qr_token) >= 30 and snapshot ->> 'seat_code' like 'S20%' from public.tickets where booking_id = (select id from bid where k = 'solo')),
                'billet : jeton QR opaque + instantané du placement');
select tests.ok((select not (qr_token ~* 'alice|test|@') from public.tickets where booking_id = (select id from bid where k = 'solo')),
                'le QR ne contient aucune donnée personnelle');
select tests.eq((select count(*)::int from public.email_jobs where template_code = 'payment_validated' and booking_id = (select id from bid where k = 'solo')), 1,
                'e-mail 3 (paiement validé + billets) programmé');

-- Le suivi public expose désormais le placement et les billets
select tests.ok((select public.get_booking_by_token(ref, tok) -> 'participants' -> 0 -> 'placement' ->> 'seat_code' like 'S20%' from bid where k = 'solo'),
                'placement visible après confirmation');
select tests.eq((select jsonb_array_length(public.get_booking_by_token(ref, tok) -> 'tickets') from bid where k = 'solo'), 1, 'lien de billet disponible');
select tests.eq((select public.get_ticket_by_token(t.qr_token) -> 'ticket' ->> 'status' from public.tickets t where t.booking_id = (select id from bid where k = 'solo')),
                'active', 'billet consultable par son jeton');

-- Scénario 12 : deux billets pour un couple, QR distincts ; paiement partiel
select public.admin_record_payment((select id from bid where k = 'couple'), 300, 'paypal', 'PP-1', 'acompte');
select tests.eq((select payment_status::text from public.bookings where id = (select id from bid where k = 'couple')), 'partially_paid', 'paiement partiel enregistré');
select tests.throws($$select public.admin_record_payment((select id from bid where k = 'couple'), 9999, 'paypal', 'PP-X', null)$$,
                    'INVALID_AMOUNT', 'montant supérieur au reste à payer refusé');
select public.admin_record_payment((select id from bid where k = 'couple'), 500, 'paypal', 'PP-2', 'solde');
select tests.eq((select count(*)::int from public.tickets where booking_id = (select id from bid where k = 'couple') and status = 'active'), 2,
                'scénario 12 : deux billets individuels pour un pass couple');
select tests.eq((select count(distinct qr_token)::int from public.tickets where booking_id = (select id from bid where k = 'couple')), 2,
                'deux QR codes différents');

-- Administration : confirmation conditionnée à la vérification de catégorie
select public.admin_record_payment((select id from bid where k = 'staff'), 1000, 'cash', null, 'espèces au bureau');
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'staff')), 'pending',
                'administration payée mais non vérifiée : pas de confirmation automatique');
select tests.ok((select needs_attention from public.bookings where id = (select id from bid where k = 'staff')), 'réservation signalée aux gestionnaires');
select public.admin_verify_category((select id from bid where k = 'staff'), true, 'Badge vérifié');
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'staff')), 'confirmed',
                'confirmation après vérification de l''appartenance à l''administration');
select tests.eq((select count(*)::int from public.tickets where booking_id = (select id from bid where k = 'staff')), 2, 'billets émis');

-- Idempotence : relancer la confirmation n'envoie pas de doublon
select public.refresh_booking_state(id) from bid;
select tests.eq((select count(*)::int from public.email_jobs where template_code = 'payment_validated' and booking_id = (select id from bid where k = 'couple')), 1,
                'aucun e-mail en double lors d''un recalcul');
select tests.eq((select count(*)::int from public.tickets where booking_id = (select id from bid where k = 'couple')), 2, 'aucun billet en double');

-- Remboursement hors plateforme + annulation
select tests.throws($$select public.admin_record_refund((select id from bid where k = 'couple'), 100, 'paypal', null)$$, 'REASON_REQUIRED', 'motif de remboursement obligatoire');
select tests.claims((select manager from u));
select public.admin_cancel_booking((select id from bid where k = 'couple'), 'Demande du participant', true);
select tests.claims((select finance from u));
select public.admin_record_refund((select id from bid where k = 'couple'), 800, 'paypal', 'Remboursé via PayPal le jour même');
select tests.eq((select payment_status::text from public.bookings where id = (select id from bid where k = 'couple')), 'refunded', 'remboursement enregistré');
select tests.ok((select bool_and(status = 'cancelled') from public.tickets where booking_id = (select id from bid where k = 'couple')), 'billets annulés');
select tests.eq((select count(*)::int from public.seat_assignments where booking_id = (select id from bid where k = 'couple') and status <> 'released'), 0,
                'places libérées après annulation');
select tests.ok(exists (select 1 from public.email_jobs where template_code = 'booking_cancelled' and booking_id = (select id from bid where k = 'couple')),
                'e-mail 8 (annulation) programmé');
select tests.ok(exists (select 1 from public.audit_logs where action = 'payment.refunded'), 'opérations financières journalisées');

-- Réactivation impossible sans place compatible, possible sinon
select tests.claims((select manager from u));
select tests.eq((select public.admin_reactivate_booking((select id from bid where k = 'couple')) ->> 'status'), 'pending', 'réservation annulée réactivable');
select tests.clear_claims();
