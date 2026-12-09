-- =============================================================================
-- Utilitaires de test (base de test locale uniquement — jamais en production)
-- =============================================================================
create schema if not exists tests;
grant usage on schema tests to anon, authenticated, service_role;

-- Assertion : renvoie « ok - message » ou lève une erreur
create or replace function tests.ok(p_condition boolean, p_message text)
returns text language plpgsql as $$
begin
  if p_condition is distinct from true then
    raise exception 'ÉCHEC : %', p_message;
  end if;
  return 'ok - ' || p_message;
end $$;

create or replace function tests.eq(p_actual anyelement, p_expected anyelement, p_message text)
returns text language plpgsql as $$
begin
  if p_actual is distinct from p_expected then
    raise exception 'ÉCHEC : % (obtenu : %, attendu : %)', p_message, p_actual, p_expected;
  end if;
  return 'ok - ' || p_message;
end $$;

-- Vérifie qu'une instruction échoue avec le code métier attendu
create or replace function tests.throws(p_sql text, p_expected text, p_message text)
returns text language plpgsql as $$
declare
  v_msg text;
begin
  begin
    execute p_sql;
  exception when others then
    v_msg := sqlerrm;
    if v_msg = p_expected or v_msg like p_expected then
      return 'ok - ' || p_message;
    end if;
    raise exception 'ÉCHEC : % (erreur obtenue : %, attendue : %)', p_message, v_msg, p_expected;
  end;
  raise exception 'ÉCHEC : % (aucune erreur levée, attendue : %)', p_message, p_expected;
end $$;

-- Simule une requête de l'API : rôle + revendications JWT
create or replace function tests.claims(p_user uuid, p_role text default 'authenticated')
returns void language sql as $$
  select set_config('request.jwt.claims',
    case when p_user is null then json_build_object('role', p_role)::text
         else json_build_object('sub', p_user, 'role', p_role)::text end, false);
$$;

create or replace function tests.clear_claims()
returns void language sql as $$
  select set_config('request.jwt.claims', '', false);
$$;

-- Crée un utilisateur Auth fictif avec des rôles applicatifs
create or replace function tests.create_user(p_email text, p_roles text[])
returns uuid language plpgsql security definer as $$
declare
  v_id uuid;
begin
  insert into auth.users (email, raw_user_meta_data) values (p_email, jsonb_build_object('full_name', split_part(p_email, '@', 1)))
  returning id into v_id;
  insert into public.user_roles (user_id, role_id) select v_id, id from public.roles where code = any (p_roles);
  return v_id;
end $$;

create or replace function tests.event_id()
returns uuid language sql stable as $$ select id from public.events where slug = 'gala-noel-mbn' $$;

create or replace function tests.ticket_type(p_category text, p_code text)
returns uuid language sql stable as $$
  select tt.id from public.ticket_types tt join public.participant_categories c on c.id = tt.category_id
   where tt.event_id = tests.event_id() and c.code = p_category and tt.code = p_code
$$;

-- Ouvre l'événement aux réservations et renseigne des coordonnées de paiement FICTIVES
create or replace function tests.open_event()
returns void language sql security definer as $$
  update public.events set status = 'published', booking_opens_at = now() - interval '1 day',
         booking_closes_at = now() + interval '30 days', starts_at = now() + interval '40 days',
         ends_at = now() + interval '40 days 5 hours', venue_name = 'Lieu de test', address = 'Adresse de test',
         contact_email = 'contact@example.test', is_demo = true
   where id = tests.event_id();
  update public.settings set value = jsonb_build_object(
      'wero', jsonb_build_object('enabled', true, 'beneficiary', 'Bénéficiaire Test', 'phone', '+33 6 00 00 00 00'),
      'paypal', jsonb_build_object('enabled', true, 'email', 'paypal@example.test', 'link', ''),
      'bank_transfer', jsonb_build_object('enabled', true, 'holder', 'Titulaire Test', 'iban', 'FR76 0000 0000 0000 0000 0000 000', 'bic', 'TESTFRPP'),
      'cash', jsonb_build_object('enabled', true, 'collector', 'Bureau Test', 'location', 'Accueil', 'hours', '9h-17h'))
   where event_id = tests.event_id() and key = 'payment.methods';
$$;

-- Construit une charge utile de réservation valide
create or replace function tests.payload(
  p_category text, p_pass text, p_method text default 'wero', p_email text default null,
  p_extra jsonb default '{}'::jsonb
)
returns jsonb language sql volatile as $$
  select jsonb_build_object(
    'category', p_category,
    'ticket_type_id', tests.ticket_type(p_category, p_pass),
    'payment_method', p_method,
    'consent', true,
    'participants', case when p_pass = 'couple' then jsonb_build_array(
        jsonb_build_object('first_name', 'Alice', 'last_name', 'Test', 'email', coalesce(p_email, 'alice.' || public.gen_code(6) || '@example.test'),
                           'phone', '+33 6 12 34 56 78', 'institution', 'École Test', 'campus', 'Paris',
                           'class_name', 'Master 1', 'job_title', 'Service scolarité'),
        jsonb_build_object('first_name', 'Bruno', 'last_name', 'Test', 'category', p_category))
      else jsonb_build_array(
        jsonb_build_object('first_name', 'Alice', 'last_name', 'Test', 'email', coalesce(p_email, 'alice.' || public.gen_code(6) || '@example.test'),
                           'phone', '+33 6 12 34 56 78', 'institution', 'École Test', 'campus', 'Paris',
                           'class_name', 'Master 1', 'job_title', 'Service scolarité')) end
  ) || p_extra
$$;

-- Réservation publique (appel en tant qu'anonyme) ; renvoie la réponse JSON
create or replace function tests.book(p_category text, p_pass text, p_method text default 'wero', p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql as $$
declare
  v jsonb;
begin
  perform tests.claims(null, 'anon');
  v := public.create_booking(tests.payload(p_category, p_pass, p_method, null, p_extra));
  perform tests.clear_claims();
  return v;
end $$;

-- Valide intégralement le paiement d'une réservation (en tant que responsable financier)
create or replace function tests.pay(p_booking uuid, p_finance uuid)
returns jsonb language plpgsql as $$
declare
  v jsonb;
  v_b public.bookings;
begin
  select * into v_b from public.bookings where id = p_booking;
  perform tests.claims(p_finance);
  v := public.admin_record_payment(p_booking, v_b.total_cents - v_b.amount_paid_cents, v_b.payment_method, 'TX-TEST', 'test');
  perform tests.clear_claims();
  return v;
end $$;

grant execute on all functions in schema tests to anon, authenticated, service_role;
