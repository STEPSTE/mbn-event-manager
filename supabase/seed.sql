-- =============================================================================
-- DONNÉES DE DÉMONSTRATION — développement local et tests uniquement.
-- Exécuté par « supabase db reset » (local) et par « npm run local:stack ».
-- NE JAMAIS EXÉCUTER EN PRODUCTION. Toutes les données sont fictives et
-- l'événement est marqué « démonstration » (bandeau visible, e-mails annotés).
-- Aucun compte administrateur n'est créé ici (aucun mot de passe en clair).
-- =============================================================================
do $$
declare
  v_event uuid := (select id from public.events where slug = 'gala-noel-mbn');
  v_validator uuid;
  v_first text[] := array['Camille','Léa','Hugo','Inès','Lucas','Chloé','Nathan','Manon','Yanis','Sarah','Louis','Jade','Adam',
                          'Emma','Théo','Lina','Noah','Zoé','Rayan','Alice','Mathis','Nina','Sacha','Maëlys','Ethan','Lou',
                          'Gabriel','Anaïs','Raphaël','Clara','Malo','Romane','Elias','Juliette','Samuel','Margaux'];
  v_last text[] := array['Martin','Bernard','Dubois','Thomas','Robert','Richard','Petit','Durand','Leroy','Moreau','Simon',
                         'Laurent','Lefebvre','Michel','Garcia','David','Bertrand','Roux','Vincent','Fournier','Morel',
                         'Girard','André','Mercier','Dupont','Lambert','Bonnet','François','Martinez','Legrand'];
  v_schools text[] := array['MBN Business School','MBN Digital Campus','MBN École de Design','MBN Institut Santé'];
  v_classes text[] := array['Bachelor 1','Bachelor 2','Bachelor 3','Master 1','Master 2','BTS 1','BTS 2'];
  v_jobs text[] := array['Scolarité','Direction pédagogique','Relations entreprises','Communication','Service financier','Admissions'];
  v_methods text[] := array['wero','paypal','bank_transfer','cash'];
  v_result jsonb;
  v_booking uuid;
  v_cat text;
  v_pass text;
  v_payload jsonb;
  v_parts jsonb;
  i int;
  v_kind int;
begin
  if v_event is null then
    raise exception 'Événement de référence introuvable : appliquer les migrations avant le jeu de démonstration.';
  end if;

  -- Événement de démonstration (dates relatives, lieu fictif)
  update public.events set
    status = 'published', is_demo = true,
    starts_at = date_trunc('day', now() + interval '21 days') + interval '19 hours 30 minutes',
    ends_at = date_trunc('day', now() + interval '22 days') + interval '1 hour 30 minutes',
    doors_open_at = date_trunc('day', now() + interval '21 days') + interval '19 hours',
    booking_opens_at = now() - interval '10 days', booking_closes_at = now() + interval '18 days',
    venue_name = 'Campus de démonstration', address = '1 rue Fictive, 75000 Paris (démo)',
    dress_code = 'Tenue de soirée (démo)', access_conditions = 'Données de démonstration : informations fictives.',
    contact_email = 'contact@demo.invalid', participation_terms = 'Conditions de démonstration — à remplacer par le texte officiel.',
    terms_version = 'demo-1'
  where id = v_event;

  update public.settings set value = jsonb_build_object(
      'wero', jsonb_build_object('enabled', true, 'beneficiary', 'DÉMO — Bénéficiaire fictif', 'phone', '+33 6 00 00 00 00', 'instructions', ''),
      'paypal', jsonb_build_object('enabled', true, 'email', 'paiement@demo.invalid', 'link', '', 'instructions', ''),
      'bank_transfer', jsonb_build_object('enabled', true, 'holder', 'DÉMO — Titulaire fictif', 'iban', 'FR76 0000 0000 0000 0000 0000 000',
                                          'bic', 'DEMOFRPP', 'bank_name', 'Banque de démonstration', 'instructions', ''),
      'cash', jsonb_build_object('enabled', true, 'collector', 'Bureau des étudiants (démo)', 'location', 'Accueil du campus (démo)',
                                 'hours', 'Lundi au vendredi, 10 h – 17 h (démo)', 'instructions', ''))
   where event_id = v_event and key = 'payment.methods';
  update public.settings set value = value || jsonb_build_object(
      'publisher_address', 'Adresse de démonstration', 'publication_director', 'Direction (démo)', 'dpo_contact', 'rgpd@demo.invalid')
   where event_id = v_event and key = 'legal';

  -- Compte technique sans mot de passe ni rôle (ne peut pas se connecter) :
  -- sert uniquement d'auteur des paiements validés de démonstration.
  insert into auth.users (email, raw_user_meta_data)
  values ('validation-demo@demo.invalid', jsonb_build_object('full_name', 'Jeu de démonstration'))
  returning id into v_validator;

  perform setseed(0.42);
  for i in 1 .. 64 loop
    v_cat := case when i % 5 = 0 then 'staff' else 'student' end;
    v_pass := case when i % 3 = 0 then 'couple' else 'solo' end;
    v_parts := jsonb_build_array(jsonb_build_object(
      'first_name', v_first[1 + (i * 7) % array_length(v_first, 1)],
      'last_name', v_last[1 + (i * 11) % array_length(v_last, 1)],
      'email', 'participant' || i || '@demo.invalid',
      'phone', '+33 6 ' || lpad(((i * 7919) % 100)::text, 2, '0') || ' 00 00 ' || lpad((i % 100)::text, 2, '0'),
      'institution', v_schools[1 + i % array_length(v_schools, 1)],
      'campus', case when i % 2 = 0 then 'Paris' else 'Lyon' end,
      'class_name', v_classes[1 + i % array_length(v_classes, 1)],
      'job_title', v_jobs[1 + i % array_length(v_jobs, 1)]));
    if v_pass = 'couple' then
      v_parts := v_parts || jsonb_build_array(jsonb_build_object(
        'first_name', v_first[1 + (i * 13) % array_length(v_first, 1)],
        'last_name', v_last[1 + (i * 17) % array_length(v_last, 1)],
        'category', case when i % 4 = 0 then 'guest' else v_cat end));
    end if;
    v_payload := jsonb_build_object(
      'category', v_cat,
      'ticket_type_id', (select tt.id from public.ticket_types tt join public.participant_categories c on c.id = tt.category_id
                          where tt.event_id = v_event and c.code = v_cat and tt.code = v_pass),
      'payment_method', v_methods[1 + i % 4],
      'participants', v_parts,
      'consent', true);
    v_result := public.create_booking_internal((select e from public.events e where e.id = v_event), v_payload, 'admin');
    v_booking := (v_result ->> 'booking_id')::uuid;
    update public.bookings set created_at = now() - make_interval(days => (64 - i) / 6, hours => i % 9), is_demo = true where id = v_booking;

    v_kind := i % 8;
    if v_cat = 'staff' and v_kind <> 7 then
      update public.bookings set category_verification = 'verified' where id = v_booking;
    end if;
    if v_kind in (0, 1, 2, 3, 4) then
      -- Paiement intégral validé → confirmation et billets
      insert into public.payments (event_id, booking_id, kind, status, method, amount_cents, transaction_reference, recorded_by, validated_by, validated_at)
      select v_event, b.id, 'payment', 'validated', b.payment_method, b.total_cents, 'DEMO-' || i, v_validator, v_validator, now() - interval '1 day'
        from public.bookings b where b.id = v_booking;
      perform public.refresh_booking_state(v_booking);
    elsif v_kind = 5 then
      -- Paiement déclaré, à vérifier
      insert into public.payments (event_id, booking_id, kind, status, method, amount_cents, transaction_reference, payer_comment)
      select v_event, b.id, 'payment', 'declared', b.payment_method, b.total_cents, 'TX-DEMO-' || i, 'Paiement effectué (démo)'
        from public.bookings b where b.id = v_booking;
      perform public.recompute_payment_status(v_booking);
    elsif v_kind = 6 and i > 40 then
      perform public.close_booking(v_booking, 'cancelled', 'Annulation à la demande du participant (démo)', false);
    end if;
  end loop;

  -- Aucun e-mail réel pour le jeu de démonstration
  update public.email_jobs set status = 'cancelled', last_error = 'Données de démonstration : non envoyé'
   where event_id = v_event and status = 'pending';
end $$;
