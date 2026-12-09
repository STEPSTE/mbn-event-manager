-- Tableau de bord, rapports (scénario 29 : exports) et paramètres
select tests.open_event();
create temp table u as select
  tests.create_user('finance@example.test', array['finance_manager']) as finance,
  tests.create_user('obs@example.test', array['observer']) as observer,
  tests.create_user('placement@example.test', array['placement_manager']) as placer,
  tests.create_user('root@example.test', array['super_admin']) as root;

create temp table b as select tests.book('student', 'couple') as res;
insert into b select tests.book('staff', 'solo');
insert into b select tests.book('student', 'solo');
select tests.pay((res ->> 'booking_id')::uuid, (select finance from u)) from b limit 1;

-- Observateur : statistiques sans données financières ni personnelles
select tests.claims((select observer from u));
create temp table d_obs as select public.admin_dashboard(tests.event_id()) as d;
select tests.eq((select (d -> 'kpi' ->> 'capacity_total')::int from d_obs), 160, 'capacité totale');
select tests.eq((select (d -> 'kpi' ->> 'bookings_active')::int from d_obs), 3, 'nombre de réservations');
select tests.eq((select (d -> 'kpi' ->> 'participants_registered')::int from d_obs), 4, 'nombre de participants (distinct des réservations)');
select tests.eq((select (d -> 'kpi' ->> 'participants_confirmed')::int from d_obs), 2, 'participants confirmés');
select tests.eq((select (d -> 'kpi' ->> 'seats_temporary')::int from d_obs), 2, 'places temporairement réservées');
select tests.eq((select (d -> 'kpi' ->> 'seats_available')::int from d_obs), 156, 'places disponibles');
select tests.ok((select not (d -> 'kpi' ? 'revenue_confirmed_cents') from d_obs), 'observateur : chiffre d''affaires masqué');
select tests.throws($$select public.admin_report(tests.event_id(), 'participants_all')$$, 'PERMISSION_DENIED', 'observateur : pas de listes nominatives');

-- Responsable financier : indicateurs financiers et rapports
select tests.claims((select finance from u));
create temp table d_fin as select public.admin_dashboard(tests.event_id()) as d;
select tests.eq((select (d -> 'kpi' ->> 'revenue_confirmed_cents')::int from d_fin), 800, 'chiffre d''affaires confirmé');
select tests.eq((select (d -> 'kpi' ->> 'remaining_due_cents')::int from d_fin), 1000, 'montant restant à encaisser');
select tests.eq((select (d -> 'kpi' ->> 'tickets_active')::int from d_fin), 2, 'billets générés');
select tests.ok((select jsonb_array_length(d -> 'room_fill') = 3 from d_fin), 'remplissage par salle');
select tests.ok((select jsonb_array_length(d -> 'bookings_per_day') >= 1 from d_fin), 'évolution des réservations par jour');

select tests.eq((select jsonb_array_length(public.admin_report(tests.event_id(), 'payments_validated') -> 'rows')), 1, 'rapport : paiements validés');
select tests.eq((select jsonb_array_length(public.admin_report(tests.event_id(), 'payments_pending') -> 'rows')), 2, 'rapport : paiements en attente');
select tests.ok((select jsonb_array_length(public.admin_report(tests.event_id(), 'financial') -> 'rows') >= 5), 'rapport financier');
select tests.eq((select jsonb_array_length(public.admin_report(tests.event_id(), 'participants_all') -> 'rows')), 4, 'liste générale des participants');
select tests.eq((select jsonb_array_length(public.admin_report(tests.event_id(), 'participants_staff') -> 'rows')), 1, 'liste de l''administration');
select tests.eq((select jsonb_array_length(public.admin_report(tests.event_id(), 'participants_students') -> 'rows')), 3, 'liste des étudiants');
select tests.eq((select jsonb_array_length(public.admin_report(tests.event_id(), 'absent') -> 'rows')), 2, 'liste des absents (confirmés non présents)');
select tests.ok((select (public.admin_report(tests.event_id(), 'by_room') -> 'columns') @> '[{"key": "room"}]'), 'liste par salle');
select tests.ok((public.admin_report(tests.event_id(), 'final_summary') ->> 'title') like 'Rapport final%', 'rapport final');
select tests.throws($$select public.admin_report(tests.event_id(), 'inconnu')$$, 'INVALID_REPORT', 'rapport inconnu refusé');

-- Responsable placement : pas de rapport financier
select tests.claims((select placer from u));
select tests.throws($$select public.admin_report(tests.event_id(), 'financial')$$, 'PERMISSION_DENIED', 'placement : rapport financier interdit');
select tests.eq((select jsonb_array_length(public.admin_report(tests.event_id(), 'seating_plan') -> 'rows')), 4, 'plan de placement imprimable');

-- Paramètres : modification de l'événement et des tarifs (super administrateur)
select tests.claims((select root from u));
select public.admin_update_event(tests.event_id(), '{"hold_duration_hours": 48, "dress_code": "Tenue de soirée"}');
select tests.eq((select hold_duration_hours from public.events where id = tests.event_id()), 48, 'durée de blocage configurable');
select tests.throws($$select public.admin_update_event(tests.event_id(), '{"id": "00000000-0000-0000-0000-000000000000"}')$$, 'INVALID_PAYLOAD', 'champ non modifiable refusé');
select tests.throws($$select public.admin_update_event(tests.event_id(), '{"hold_duration_hours": 0}')$$, '%check%', 'contraintes de validation appliquées');
select public.admin_update_ticket_type(tests.ticket_type('staff', 'couple'), '{"price_cents": 1200}');
select tests.ok(exists (select 1 from public.audit_logs where action = 'pricing.updated' and details ->> 'old_price_cents' = '1000'), 'changement de tarif tracé');
select public.admin_update_setting(tests.event_id(), 'payment.methods', '{"wero": {"enabled": false}, "paypal": {"enabled": true, "email": "x@example.test"}}');
select tests.eq(jsonb_array_length(public.get_public_event(null) -> 'payment_methods'), 1, 'moyens de paiement activables');
select tests.throws($$select public.admin_update_setting(tests.event_id(), 'security.ip_salt', '{}')$$, 'INVALID_PAYLOAD', 'paramètres internes non modifiables');
select tests.ok(jsonb_array_length(public.admin_list_audit(tests.event_id(), '{}') -> 'rows') > 5, 'historique des opérations consultable');
select tests.clear_claims();
