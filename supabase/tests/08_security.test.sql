-- Sécurité : scénarios 24 (accès non autorisé au back-office) et 25 (justificatif privé)
select tests.open_event();
create temp table u as select
  tests.create_user('finance@example.test', array['finance_manager']) as finance,
  tests.create_user('noroles@example.test', array[]::text[]) as noroles,
  tests.create_user('accueil@example.test', array['checkin_agent']) as agent;
create temp table b as select tests.book('student', 'solo') as res;
insert into storage.objects (bucket_id, name) values ('payment-proofs', (select (res ->> 'booking_id') || '/preuve.pdf' from b));
insert into public.payment_proofs (booking_id, storage_path, mime_type, size_bytes)
select (res ->> 'booking_id')::uuid, (res ->> 'booking_id') || '/preuve.pdf', 'application/pdf', 1234 from b;
grant select on b, u to anon, authenticated;

-- ------------------------------------------------------------- Anonyme ----
select tests.claims(null, 'anon');
set role anon;
select tests.throws($$select count(*) from public.bookings$$, 'permission denied%', 'scénario 24 : aucune lecture directe des réservations (anon)');
select tests.throws($$select count(*) from public.participants$$, 'permission denied%', 'aucune lecture directe des participants (anon)');
select tests.throws($$select count(*) from public.tickets$$, 'permission denied%', 'aucune lecture directe des billets (anon)');
select tests.throws($$insert into public.bookings (id) values (gen_random_uuid())$$, 'permission denied%', 'aucune écriture directe (anon)');
select tests.throws($$select public.admin_list_bookings(tests.event_id(), '{}')$$, 'permission denied%', 'fonctions d''administration inaccessibles (anon)');
select tests.throws($$select public.register_payment_proof('A', 'B', 'c', 'application/pdf', 1, 'x')$$, 'permission denied%',
                    'enregistrement de justificatif réservé à l''Edge Function');
select tests.throws($$select public.email_claim_jobs(10)$$, 'permission denied%', 'file d''e-mails inaccessible (anon)');
select tests.throws($$select public.run_maintenance()$$, 'permission denied%', 'tâches planifiées inaccessibles (anon)');
select tests.eq((select count(*)::int from storage.objects where bucket_id = 'payment-proofs'), 0, 'scénario 25 : justificatif privé invisible pour le public');
select tests.ok(public.get_public_event(null) is not null, 'API publique accessible (anon)');
reset role;

-- ------------------------------------------------- Compte sans rôle -------
select tests.claims((select noroles from u));
set role authenticated;
select tests.eq((select count(*)::int from public.bookings), 0, 'compte sans rôle : RLS ne renvoie aucune réservation');
select tests.throws($$select public.admin_list_bookings(tests.event_id(), '{}')$$, 'PERMISSION_DENIED', 'compte sans rôle : back-office refusé');
select tests.throws($$select public.admin_dashboard(tests.event_id())$$, 'PERMISSION_DENIED', 'compte sans rôle : tableau de bord refusé');
select tests.throws($$select public.admin_set_user_roles(auth.uid(), array['super_admin'])$$, 'PERMISSION_DENIED', 'aucune élévation de privilèges possible');
select tests.throws($$update public.bookings set total_cents = 0$$, 'permission denied%', 'aucune modification directe des tables');
select tests.eq((select count(*)::int from storage.objects where bucket_id = 'payment-proofs'), 0, 'justificatif invisible sans permission');
reset role;

-- --------------------------------------------------- Agent d'accueil ------
select tests.claims((select agent from u));
set role authenticated;
select tests.throws($$select public.admin_list_bookings(tests.event_id(), '{}')$$, 'PERMISSION_DENIED', 'agent d''accueil : pas d''accès aux réservations');
select tests.throws($$select public.admin_report(tests.event_id(), 'financial')$$, 'PERMISSION_DENIED', 'agent d''accueil : pas de rapport financier');
select tests.eq((select count(*)::int from public.payments), 0, 'agent d''accueil : paiements invisibles (RLS)');
reset role;

-- --------------------------------------------------- Responsable financier
select tests.claims((select finance from u));
set role authenticated;
select tests.eq((select count(*)::int from storage.objects where bucket_id = 'payment-proofs'), 1, 'responsable financier : accès au justificatif (URL signée)');
select tests.eq((select count(*)::int from public.bookings), 1, 'responsable financier : lecture des réservations via RLS');
select tests.throws($$select tracking_token from public.bookings$$, 'permission denied%', 'jeton de suivi jamais lisible, même par l''équipe');
select tests.throws($$select qr_token from public.tickets$$, 'permission denied%', 'jeton QR jamais lisible directement');
select tests.ok((public.admin_list_bookings(tests.event_id(), '{}') ->> 'total')::int = 1, 'back-office accessible avec la bonne permission');
reset role;

-- Profil désactivé : plus aucun accès
update public.profiles set is_active = false where id = (select finance from u);
select tests.claims((select finance from u));
set role authenticated;
select tests.throws($$select public.admin_list_bookings(tests.event_id(), '{}')$$, 'PERMISSION_DENIED', 'compte désactivé : accès révoqué immédiatement');
reset role;
select tests.clear_claims();

-- Super administrateur : garde-fous
update public.profiles set is_active = true;
create temp table sa as select tests.create_user('root@example.test', array['super_admin']) as id;
select tests.claims((select id from sa));
select tests.throws($$select public.admin_set_user_roles((select id from sa), array['observer'])$$, 'LAST_SUPER_ADMIN', 'impossible de retirer le dernier super administrateur');
select tests.throws($$select public.admin_set_user_active((select id from sa), false)$$, 'SELF_DEACTIVATION', 'impossible de se désactiver soi-même');
select tests.throws($$select public.bootstrap_super_admin('root@example.test')$$, 'ALREADY_BOOTSTRAPPED', 'initialisation du premier administrateur à usage unique');
select tests.throws($$select public.admin_update_email_template((select id from public.email_templates limit 1), '{"body_html": "<script>alert(1)</script>"}')$$,
                    'UNSAFE_TEMPLATE', 'modèle d''e-mail : scripts interdits (XSS)');
select tests.clear_claims();
