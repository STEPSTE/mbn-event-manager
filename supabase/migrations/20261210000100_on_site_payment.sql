-- =============================================================================
-- Paiement sur place (décision du 10/12/2026)
-- -----------------------------------------------------------------------------
-- Le participant choisit seulement son mode de paiement (Wero, PayPal, virement
-- ou espèces) : aucun paiement en ligne. Des encadreurs passent sur le terrain
-- avec la liste des inscrits, encaissent devant le participant et enregistrent
-- le paiement (admin_record_payment), ce qui confirme la réservation et envoie
-- les billets.
--
-- Conséquences :
--   • events.hold_duration_hours devient facultatif. NULL = pas d'expiration
--     automatique : les places restent bloquées jusqu'à l'encaissement ou à
--     une annulation par l'équipe. C'est la valeur par défaut, car la date de
--     passage des encadreurs n'est pas connue à l'avance. Une durée (1 à 720 h)
--     peut toujours être configurée ; l'expiration et le rappel automatiques
--     ne s'appliquent alors qu'à cette durée.
--     (now() + make_interval(hours => NULL) vaut NULL : les fonctions existantes
--     qui calculent expires_at produisent donc naturellement « sans échéance ».)
--   • les e-mails et la FAQ ne parlent plus de coordonnées de paiement ni de
--     justificatif ;
--   • admin_list_collection : liste des inscrits à encaisser pour la tournée ;
--   • admin_mark_collection_absent : trace un passage sans encaissement.
-- =============================================================================

alter table public.events alter column hold_duration_hours drop not null;
alter table public.events alter column hold_duration_hours set default null;
update public.events set hold_duration_hours = null;
update public.bookings set expires_at = null where status = 'pending' and payment_status in ('unpaid', 'refused');

-- --------------------------------------------------------------- E-mails ----
update public.email_templates set body_html =
'<h1>Merci {{first_name}} !</h1>
<p>Votre inscription au <strong>{{event_name}}</strong> est bien enregistrée.</p>
<p class="ref">Référence : <strong>{{reference}}</strong></p>
{{{participants_block}}}
{{{payment_instructions_block}}}
<p>Vos places sont bloquées en attendant le passage d''un encadreur. Votre billet vous est envoyé par e-mail dès que le paiement est encaissé.</p>
{{{tracking_button}}}'
where code = 'booking_confirmation';

update public.email_templates set
  description = 'Rappel automatique avant l''expiration, uniquement si une durée de blocage est configurée.',
  body_html =
'<h1>Votre paiement est attendu</h1>
<p>Bonjour {{first_name}},</p>
<p>Il reste <strong>{{amount_due}}</strong> à régler pour votre inscription <strong>{{reference}}</strong>. Sans paiement avant le <strong>{{expires_at}}</strong>, vos places seront libérées.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}'
where code = 'payment_reminder';

update public.email_templates set body_html =
'<h1>Bonne nouvelle !</h1>
<p>Bonjour {{first_name}},</p>
<p>Une place s''est libérée : votre inscription <strong>{{reference}}</strong> est désormais en attente de paiement.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}'
where code = 'waitlist_offer';

update public.email_templates set
  name = 'E3 — Paiement encaissé',
  description = 'Confirme l''encaissement et transmet les billets électroniques.',
  subject = 'Paiement reçu : vos billets pour le {{event_name}}',
  body_html =
'<h1>Votre place est confirmée !</h1>
<p>Bonjour {{first_name}},</p>
<p>Le paiement de votre inscription <strong>{{reference}}</strong> a bien été encaissé. Vous trouverez ci-dessous vos billets électroniques (également joints en PDF).</p>
{{{placement_block}}}
{{{tickets_block}}}
<p>Présentez le QR code de chaque billet à l''entrée, sur votre téléphone ou imprimé. Chaque participant dispose de son propre billet.</p>
<p>{{access_conditions}}</p>'
where code = 'payment_validated';

-- ------------------------------------------------------------------- FAQ ----
update public.settings set value = (
  select jsonb_agg(
    case
      when item ->> 'question' = 'Comment réserver ma place ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Scannez le QR code de votre profil (Étudiant ou Administration), puis remplissez le formulaire en trois étapes : pass, informations des participants, puis mode de paiement. Vous recevez immédiatement une référence et un lien de suivi personnel par e-mail.')
      when item ->> 'question' = 'Quels moyens de paiement sont acceptés ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Vous choisissez votre mode de paiement (Wero, PayPal, virement ou espèces) lors de l''inscription, mais vous ne payez rien en ligne. Un encadreur passe avec la liste des inscrits et encaisse le paiement devant vous.')
      when item ->> 'question' = 'Quand ma réservation est-elle confirmée ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Dès que l''encadreur a encaissé votre paiement sur place. Vos billets vous sont alors envoyés par e-mail. Pour la catégorie Administration, l''appartenance est également vérifiée par un gestionnaire.')
      when item ->> 'question' = 'Mes places sont-elles bloquées en attendant le paiement ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Oui. Vos places restent bloquées jusqu''au passage d''un encadreur. Si l''organisation a fixé une date limite, elle figure dans votre e-mail de confirmation.')
      when item ->> 'question' = 'Que se passe-t-il si l''événement est complet ?' then jsonb_build_object('question', item ->> 'question', 'answer',
        'Vous pouvez vous inscrire sur liste d''attente. Si une place compatible se libère, vous recevez un e-mail et un encadreur passe encaisser le paiement.')
      else item
    end order by ord)
  from jsonb_array_elements(value) with ordinality as t(item, ord)
)
where key = 'faq' and jsonb_typeof(value) = 'array';

-- ------------------------------------------------- Tournée d'encaissement ----
-- Inscrits dont le paiement reste à encaisser (réservations en attente).
create or replace function public.admin_list_collection(p_event_id uuid, p_params jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_search text := lower(nullif(trim(p_params ->> 'search'), ''));
  v_rows jsonb;
begin
  perform public.require_permission('payments.validate');
  select coalesce(jsonb_agg(r order by r ->> 'last_name', r ->> 'first_name'), '[]'::jsonb) into v_rows
  from (
    select jsonb_build_object(
      'booking_id', b.id, 'reference', b.reference, 'status', b.status, 'payment_status', b.payment_status,
      'payment_method', b.payment_method, 'total_cents', b.total_cents,
      'amount_due_cents', greatest(b.total_cents - (b.amount_paid_cents - b.amount_refunded_cents), 0),
      'pass_name', b.ticket_type_snapshot ->> 'name', 'category_code', b.ticket_type_snapshot ->> 'category_code',
      'category_label', b.ticket_type_snapshot ->> 'category_label', 'seats_count', b.seats_count,
      'created_at', b.created_at, 'expires_at', b.expires_at,
      'first_name', p.first_name, 'last_name', p.last_name, 'email', p.email, 'phone', p.phone,
      'class_name', p.class_name, 'job_title', p.job_title, 'campus', p.campus,
      'companions', (select coalesce(jsonb_agg(q.first_name || ' ' || q.last_name order by q.position), '[]'::jsonb)
                       from public.participants q where q.booking_id = b.id and q.position > 1),
      'last_absence_at', (select max(a.created_at) from public.audit_logs a
                           where a.entity_id = b.id and a.action = 'collection.absent')
    ) as r
    from public.bookings b
    join public.participants p on p.booking_id = b.id and p.position = 1
    where b.event_id = p_event_id and b.status = 'pending'
      and b.payment_status in ('unpaid', 'refused', 'partially_paid', 'verifying')
      and (v_search is null or lower(p.first_name || ' ' || p.last_name || ' ' || b.reference || ' ' || coalesce(p.class_name, '')
                                      || ' ' || coalesce(p.job_title, '')) like '%' || v_search || '%')
  ) s;
  return v_rows;
end;
$$;

-- Passage sans encaissement (absent, pas prêt…) : tracé dans le journal et
-- dans les notes de la réservation, sans changer son statut.
create or replace function public.admin_mark_collection_absent(p_booking_id uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_b public.bookings;
  v_note text := public.clean_text(p_note, 500);
begin
  perform public.require_permission('payments.validate');
  select * into v_b from public.bookings where id = p_booking_id for update;
  if not found then
    perform public.raise_app_error('BOOKING_NOT_FOUND', 'Réservation introuvable.');
  end if;
  if v_b.status <> 'pending' then
    perform public.raise_app_error('INVALID_BOOKING_STATE', 'Cette inscription n''est plus en attente de paiement.');
  end if;
  perform public.admin_add_note(p_booking_id,
    'Passage d''encaissement sans paiement' || coalesce(' : ' || v_note, '.'));
  perform public.log_audit(v_b.event_id, 'collection.absent', 'booking', p_booking_id,
    jsonb_build_object('note', v_note));
  return public.booking_row(p_booking_id);
end;
$$;

revoke all on function public.admin_list_collection(uuid, jsonb) from public, anon;
revoke all on function public.admin_mark_collection_absent(uuid, text) from public, anon;
grant execute on function public.admin_list_collection(uuid, jsonb) to authenticated;
grant execute on function public.admin_mark_collection_absent(uuid, text) to authenticated;
grant execute on function public.admin_list_collection(uuid, jsonb) to service_role;
grant execute on function public.admin_mark_collection_absent(uuid, text) to service_role;


-- ------------------------------------------------ Coordonnées non publiques ----
-- Paiement sur place : le participant ne voit que le mode choisi et le texte
-- libre « instructions ». IBAN, numéro Wero, adresse PayPal… restent réservés
-- à l'équipe (écran Encaissement), qui les communique sur place si besoin.
create or replace function public.payment_instructions(p_event_id uuid, p_method public.payment_method)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'enabled', coalesce((select (value -> p_method::text ->> 'enabled')::boolean from public.settings
                          where event_id = p_event_id and key = 'payment.methods'), false),
    'instructions', (select value -> p_method::text -> 'instructions' from public.settings
                      where event_id = p_event_id and key = 'payment.methods')
  )) || jsonb_build_object('method', p_method, 'label', public.payment_method_label(p_method))
$$;

create or replace function public.get_public_event(p_slug text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
declare
  v_event public.events;
  v_avail_student jsonb;
  v_avail_staff jsonb;
  v_methods jsonb;
begin
  v_event := public.resolve_public_event(p_slug);
  if v_event.id is null then
    return null;
  end if;

  v_avail_student := public.placement_availability(v_event.id, 'student');
  v_avail_staff := public.placement_availability(v_event.id, 'staff');

  select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('enabled', true, 'instructions', m.value -> 'instructions')) || jsonb_build_object('code', m.key, 'method', m.key, 'label', public.payment_method_label(m.key::public.payment_method))
                            order by array_position(array['wero', 'paypal', 'bank_transfer', 'cash'], m.key)), '[]'::jsonb)
    into v_methods
    from public.settings s, jsonb_each(s.value) m
   where s.event_id = v_event.id and s.key = 'payment.methods' and coalesce((m.value ->> 'enabled')::boolean, false);

  return jsonb_build_object(
    'event', jsonb_build_object(
      'id', v_event.id, 'slug', v_event.slug, 'name', v_event.name,
      'organization_name', v_event.organization_name, 'description', v_event.description,
      'status', v_event.status, 'timezone', v_event.timezone, 'currency', v_event.currency,
      'starts_at', v_event.starts_at, 'ends_at', v_event.ends_at, 'doors_open_at', v_event.doors_open_at,
      'venue_name', v_event.venue_name, 'address', v_event.address, 'dress_code', v_event.dress_code,
      'access_conditions', v_event.access_conditions, 'participation_terms', v_event.participation_terms,
      'contact_email', v_event.contact_email, 'contact_phone', v_event.contact_phone,
      'logo_url', v_event.logo_url, 'poster_url', v_event.poster_url,
      'booking_opens_at', v_event.booking_opens_at, 'booking_closes_at', v_event.booking_closes_at,
      'hold_duration_hours', v_event.hold_duration_hours, 'terms_version', v_event.terms_version,
      'data_retention_days', v_event.data_retention_days,
      'is_demo', v_event.is_demo
    ),
    'booking_state', public.booking_window_state(v_event),
    'capacity', jsonb_build_object(
      'total', (select coalesce(sum(capacity), 0) from public.rooms where event_id = v_event.id and is_active),
      'available', (select count(*) from public.seats s join public.rooms r on r.id = s.room_id
                     left join public.room_tables t on t.id = s.table_id
                    where s.event_id = v_event.id and r.is_active and s.state = 'active' and s.zone <> 'reserved'
                      and not coalesce(t.is_blocked, false)
                      and not exists (select 1 from public.seat_assignments sa where sa.seat_id = s.id and sa.status <> 'released'))
    ),
    'availability', jsonb_build_object('student', v_avail_student, 'staff', v_avail_staff),
    'categories', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'code', c.code, 'label', c.label, 'description', c.description,
        'requires_verification', c.requires_verification,
        'passes', (
          select coalesce(jsonb_agg(jsonb_build_object(
            'id', tt.id, 'code', tt.code, 'name', tt.name, 'description', tt.description,
            'price_cents', tt.price_cents, 'seats_count', tt.seats_count,
            'available', case when tt.seats_count = 2
                              then coalesce(((case c.code when 'staff' then v_avail_staff else v_avail_student end) ->> 'couple_available')::boolean, false)
                              else coalesce(((case c.code when 'staff' then v_avail_staff else v_avail_student end) ->> 'free_seats')::int, 0) >= 1 end
          ) order by tt.sort_order, tt.seats_count), '[]'::jsonb)
          from public.ticket_types tt where tt.category_id = c.id and tt.is_active
        )
      ) order by c.sort_order), '[]'::jsonb)
      from public.participant_categories c
      where c.event_id = v_event.id and c.is_active and c.code in ('student', 'staff')
    ),
    'partner_categories', (
      select coalesce(jsonb_agg(jsonb_build_object('code', c.code, 'label', c.label) order by c.sort_order), '[]'::jsonb)
      from public.participant_categories c where c.event_id = v_event.id and c.is_active
    ),
    'payment_methods', v_methods,
    'legal', coalesce((select value from public.settings where event_id = v_event.id and key = 'legal' and is_public), '{}'::jsonb),
    'faq', coalesce((select value from public.settings where event_id = v_event.id and key = 'faq' and is_public), '[]'::jsonb)
  );
end;
$$;

-- Coordonnées complètes des moyens de paiement, pour l'équipe sur le terrain
-- (écran Encaissement) : jamais exposées au public.
create or replace function public.admin_collection_payment_details(p_event_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, extensions
as $$
begin
  perform public.require_permission('payments.validate');
  return coalesce((
    select jsonb_agg(m.value || jsonb_build_object('method', m.key, 'label', public.payment_method_label(m.key::public.payment_method))
                     order by array_position(array['wero', 'paypal', 'bank_transfer', 'cash'], m.key))
      from public.settings s, jsonb_each(s.value) m
     where s.event_id = p_event_id and s.key = 'payment.methods' and coalesce((m.value ->> 'enabled')::boolean, false)
  ), '[]'::jsonb);
end;
$$;
revoke all on function public.admin_collection_payment_details(uuid) from public, anon;
grant execute on function public.admin_collection_payment_details(uuid) to authenticated, service_role;
