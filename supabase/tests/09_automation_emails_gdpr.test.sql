-- Automatisations : scénario 20 (expiration), 26 (échec d'envoi d'e-mail), idempotence, RGPD
select tests.open_event();
create temp table u as select
  tests.create_user('finance@example.test', array['finance_manager']) as finance,
  tests.create_user('root@example.test', array['super_admin']) as root;

create temp table b as select 'unpaid'::text as k, tests.book('student', 'couple') as res;
insert into b select 'verifying', tests.book('student', 'solo', 'wero', '{"transaction_reference": "W-1"}');
insert into b select 'paid', tests.book('student', 'solo');
insert into b select 'remind', tests.book('student', 'solo');
create temp view bid as select k, (res ->> 'booking_id')::uuid as id from b;
select tests.pay(id, (select finance from u)) from bid where k = 'paid';

-- Rappel de paiement avant échéance
update public.bookings set expires_at = now() + interval '2 hours' where id = (select id from bid where k = 'remind');
select tests.claims(null, 'service_role');
select public.run_maintenance();
select tests.ok(exists (select 1 from public.email_jobs where template_code = 'payment_reminder' and booking_id = (select id from bid where k = 'remind')),
                'e-mail 5 (rappel de paiement) programmé avant l''échéance');
select public.run_maintenance();
select tests.eq((select count(*)::int from public.email_jobs where template_code = 'payment_reminder'), 1, 'automatisation idempotente : pas de rappel en double');

-- Scénario 20 : expiration
update public.bookings set expires_at = now() - interval '1 minute' where id in (select id from bid where k in ('unpaid', 'verifying'));
select public.run_maintenance();
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'unpaid')), 'expired', 'scénario 20 : réservation non payée expirée');
select tests.eq((select count(*)::int from public.seat_assignments where booking_id = (select id from bid where k = 'unpaid') and status <> 'released'), 0,
                'places libérées automatiquement');
select tests.ok(exists (select 1 from public.email_jobs where template_code = 'booking_expired' and booking_id = (select id from bid where k = 'unpaid')),
                'participant informé de l''expiration (e-mail 8)');
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'verifying')), 'pending',
                'paiement en cours de vérification : réservation protégée');
select tests.ok((select needs_attention from public.bookings where id = (select id from bid where k = 'verifying')), 'réservation protégée signalée');
select tests.eq((select status::text from public.bookings where id = (select id from bid where k = 'paid')), 'confirmed', 'réservation payée jamais expirée');
select public.run_maintenance();
select tests.eq((select count(*)::int from public.email_jobs where template_code = 'booking_expired'), 1, 'pas de second e-mail d''expiration');

-- Scénario 26 : échec d'envoi d'un e-mail
create temp table claimed as select public.email_claim_jobs(50) as jobs;
select tests.ok(jsonb_array_length((select jobs from claimed)) >= 5, 'le worker réserve les messages en attente');
select tests.ok((select bool_and(j -> 'template' ->> 'subject' is not null) from claimed, jsonb_array_elements(jobs) j), 'contexte de rendu complet (modèle inclus)');
select tests.ok((select j -> 'booking' ->> 'tracking_token' is not null from claimed, jsonb_array_elements(jobs) j where j -> 'job' ->> 'template_code' = 'booking_confirmation' limit 1),
                'le lien de suivi est reconstruit au moment de l''envoi');
select tests.eq(jsonb_array_length(public.email_claim_jobs(50)), 0, 'un message réservé ne peut être pris deux fois (SKIP LOCKED)');
create temp table vjob as select (j -> 'job' ->> 'id')::uuid as id from claimed, jsonb_array_elements(jobs) j
  where j -> 'job' ->> 'template_code' = 'payment_validated' limit 1;
select public.email_complete_job((select id from vjob), false, null, 'Resend 503 Service Unavailable', 'Paiement validé');
select tests.eq((select status::text from public.email_jobs where id = (select id from vjob)), 'pending', 'scénario 26 : échec => nouvelle tentative programmée');
select tests.ok((select next_attempt_at > now() from public.email_jobs where id = (select id from vjob)), 'backoff exponentiel');
select tests.eq((select payment_status::text from public.bookings where id = (select id from bid where k = 'paid')), 'paid', 'l''échec d''envoi n''annule pas le paiement validé');
select tests.eq((select count(*)::int from public.tickets where booking_id = (select id from bid where k = 'paid') and status = 'active'), 1, 'billet toujours valide');
update public.email_jobs set attempts = max_attempts, next_attempt_at = now() where id = (select id from vjob);
select tests.eq(jsonb_array_length(public.email_claim_jobs(1)), 1, 'nouvelle tentative réservée');
select public.email_complete_job((select id from vjob), false, null, 'Resend 503', null);
select tests.eq((select status::text from public.email_jobs where id = (select id from vjob)), 'failed', 'échec définitif après le nombre maximal de tentatives');
select tests.ok(exists (select 1 from public.email_logs where job_id = (select id from vjob) and status = 'failed'), 'échec historisé');
select tests.clear_claims();
select tests.claims((select root from u));
select public.admin_retry_email_job((select id from vjob));
select tests.eq((select status::text from public.email_jobs where id = (select id from vjob)), 'pending', 'relance manuelle d''un envoi échoué');
select tests.claims(null, 'service_role');
select public.email_complete_job((j -> 'job' ->> 'id')::uuid, true, 'msg_' || (j -> 'job' ->> 'id'), null, 'ok') from jsonb_array_elements(public.email_claim_jobs(50)) j;
select public.email_complete_job((j -> 'job' ->> 'id')::uuid, true, 'msg_ok', null, 'ok') from claimed, jsonb_array_elements(jobs) j;
select tests.eq((select status::text from public.email_jobs where id = (select id from vjob)), 'sent', 'envoi réussi après relance');
select tests.eq((select count(*)::int from public.email_jobs where status = 'sent' and idempotency_key like 'payment_validated:%'), 1,
                'idempotence : un seul e-mail « paiement validé » envoyé');

-- Envoi groupé (permissions + idempotence par lot)
select tests.claims((select root from u));
select tests.ok((public.admin_send_email(tests.event_id(), '{"template_code": "custom_message", "subject": "Info", "message": "Bonjour"}') ->> 'queued')::int >= 2,
                'message groupé programmé');
select tests.throws($$select public.admin_send_email(tests.event_id(), '{"template_code": "custom_message"}')$$, 'INVALID_PAYLOAD', 'objet et message obligatoires');

-- RGPD : export et anonymisation
create temp table export as select public.admin_export_personal_data((select p.email from public.participants p where p.booking_id = (select id from bid where k = 'paid'))) as d;
select tests.eq((select jsonb_array_length(d -> 'participants') from export), 1, 'droit d''accès : export des données d''une personne');
select public.admin_anonymize_booking((select id from bid where k = 'paid'), 'Demande d''effacement (test)');
select tests.ok((select bool_and(email is null and phone is null and first_name = 'Anonyme') from public.participants where booking_id = (select id from bid where k = 'paid')),
                'droit à l''effacement : données personnelles anonymisées');
select tests.eq((select total_cents from public.bookings where id = (select id from bid where k = 'paid')), 500, 'montants financiers conservés');
select tests.throws($$select public.get_booking_by_token((select res ->> 'reference' from b where k = 'paid'), (select res ->> 'tracking_token' from b where k = 'paid'))$$,
                    'BOOKING_NOT_FOUND', 'lien de suivi invalidé après anonymisation');

-- Durée de conservation
update public.events set starts_at = now() - interval '400 days', ends_at = now() - interval '399 days', data_retention_days = 365 where id = tests.event_id();
select tests.claims(null, 'service_role');
select public.job_apply_retention();
select tests.eq((select count(*)::int from public.bookings where anonymized_at is null), 0, 'anonymisation automatique en fin de conservation');
select tests.clear_claims();
