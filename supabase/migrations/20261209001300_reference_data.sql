-- =============================================================================
-- MBN Event Manager — Migration 013 : données de référence (production)
-- Rôles, permissions, événement « Gala de Noël MBN » en BROUILLON, catégories,
-- tarifs validés, trois salles avec plans types PROVISOIRES, paramètres vides
-- à compléter, modèles d'e-mails.
-- Aucune information événementielle n'est inventée : date, lieu, coordonnées
-- de paiement et mentions légales sont laissés vides et configurables.
-- =============================================================================

-- --------------------------------------------------------- Permissions ------
insert into public.permissions (code, description, category) values
  ('dashboard.read', 'Consulter le tableau de bord et les statistiques', 'Pilotage'),
  ('reports.read', 'Consulter et exporter les rapports (listes, présence, plans)', 'Pilotage'),
  ('reports.financial', 'Consulter et exporter les rapports financiers', 'Finances'),
  ('bookings.read', 'Consulter les réservations', 'Réservations'),
  ('bookings.write', 'Créer, modifier, annuler les réservations', 'Réservations'),
  ('participants.read', 'Consulter les participants', 'Participants'),
  ('participants.write', 'Modifier les informations des participants', 'Participants'),
  ('payments.read', 'Consulter les paiements et justificatifs', 'Finances'),
  ('payments.validate', 'Valider ou refuser les paiements', 'Finances'),
  ('payments.refund', 'Enregistrer les remboursements', 'Finances'),
  ('placement.read', 'Consulter les plans de placement', 'Placement'),
  ('placement.write', 'Attribuer et modifier les places', 'Placement'),
  ('rooms.manage', 'Gérer les salles et éditer les plans', 'Placement'),
  ('tickets.read', 'Consulter et télécharger les billets', 'Billets'),
  ('tickets.issue', 'Générer, renvoyer et révoquer les billets', 'Billets'),
  ('checkin.scan', 'Scanner les billets et valider les entrées', 'Accueil'),
  ('checkin.cancel', 'Annuler un passage enregistré', 'Accueil'),
  ('communications.send', 'Envoyer des communications et consulter l''historique', 'Communications'),
  ('communications.templates', 'Modifier les modèles d''e-mails', 'Communications'),
  ('event.manage', 'Configurer l''événement, les tarifs et les paramètres', 'Administration'),
  ('users.manage', 'Gérer les utilisateurs, rôles et permissions', 'Administration'),
  ('data.manage', 'Traiter les demandes RGPD (export, anonymisation)', 'Administration'),
  ('audit.read', 'Consulter l''historique des opérations', 'Administration');

insert into public.roles (code, name, description, sort_order) values
  ('super_admin', 'Super administrateur', 'Accès complet : utilisateurs, configuration, finances, salles.', 1),
  ('ticketing_manager', 'Gestionnaire de billetterie', 'Réservations, participants, placements, billets, communications.', 2),
  ('finance_manager', 'Responsable financier', 'Vérification des justificatifs, validation des paiements, remboursements, rapports financiers.', 3),
  ('placement_manager', 'Responsable placement', 'Salles, attribution et modification des places, impression des plans.', 4),
  ('checkin_agent', 'Agent d''accueil', 'Scan des QR codes, recherche des participants, validation des entrées.', 5),
  ('observer', 'Observateur', 'Consultation des statistiques en lecture seule.', 6);

insert into public.role_permissions (role_id, permission_code)
select r.id, p.code from public.roles r cross join public.permissions p where r.code = 'super_admin';

insert into public.role_permissions (role_id, permission_code)
select r.id, x.code from public.roles r
join (values
  ('ticketing_manager', 'dashboard.read'), ('ticketing_manager', 'reports.read'), ('ticketing_manager', 'bookings.read'),
  ('ticketing_manager', 'bookings.write'), ('ticketing_manager', 'participants.read'), ('ticketing_manager', 'participants.write'),
  ('ticketing_manager', 'payments.read'), ('ticketing_manager', 'placement.read'), ('ticketing_manager', 'placement.write'),
  ('ticketing_manager', 'tickets.read'), ('ticketing_manager', 'tickets.issue'), ('ticketing_manager', 'communications.send'),
  ('ticketing_manager', 'checkin.scan'),
  ('finance_manager', 'dashboard.read'), ('finance_manager', 'reports.read'), ('finance_manager', 'reports.financial'),
  ('finance_manager', 'bookings.read'), ('finance_manager', 'participants.read'), ('finance_manager', 'payments.read'),
  ('finance_manager', 'payments.validate'), ('finance_manager', 'payments.refund'),
  ('placement_manager', 'dashboard.read'), ('placement_manager', 'reports.read'), ('placement_manager', 'participants.read'),
  ('placement_manager', 'placement.read'), ('placement_manager', 'placement.write'), ('placement_manager', 'rooms.manage'),
  ('checkin_agent', 'checkin.scan'),
  ('observer', 'dashboard.read')
) as x(role_code, code) on x.role_code = r.code;

-- Sel de pseudonymisation des adresses IP (généré, jamais exposé)
insert into public.settings (event_id, key, value, is_public)
values (null, 'security.ip_salt', jsonb_build_object('salt', public.gen_token(32)), false);

-- ----------------------------------------------------- Modèles d'e-mails ----
-- Variables disponibles : {{first_name}}, {{full_name}}, {{reference}}, {{event_name}},
-- {{event_date}}, {{event_time}}, {{doors_time}}, {{venue}}, {{address}}, {{pass_name}},
-- {{category_label}}, {{seats_count}}, {{total}}, {{amount_paid}}, {{amount_due}},
-- {{payment_method}}, {{expires_at}}, {{tracking_url}}, {{reason}}, {{contact_email}},
-- {{organization_name}}, {{dress_code}}, {{access_conditions}}, {{custom_subject}}.
-- Blocs générés (non modifiables, déjà sécurisés) : {{{participants_block}}},
-- {{{payment_instructions_block}}}, {{{tickets_block}}}, {{{placement_block}}},
-- {{{tracking_button}}}, {{{custom_message_block}}}.
create or replace function public.seed_email_templates(p_event_id uuid)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_count int;
begin
  insert into public.email_templates (event_id, code, name, description, subject, body_html, attach_tickets) values
  (p_event_id, 'booking_confirmation', 'E1 — Confirmation de réservation', 'Envoyé immédiatement après l''enregistrement.',
   'Votre réservation {{reference}} — {{event_name}}',
   '<h1>Merci {{first_name}} !</h1>
<p>Votre réservation pour le <strong>{{event_name}}</strong> est bien enregistrée.</p>
<p class="ref">Référence : <strong>{{reference}}</strong></p>
{{{participants_block}}}
<p>Montant à régler : <strong>{{total}}</strong> — moyen choisi : <strong>{{payment_method}}</strong>.</p>
{{{payment_instructions_block}}}
<p>Vos places sont réservées temporairement jusqu''au <strong>{{expires_at}}</strong>. Votre billet définitif vous sera envoyé après validation du paiement par notre équipe.</p>
{{{tracking_button}}}', false),

  (p_event_id, 'proof_received', 'E2 — Justificatif reçu', 'Confirme la réception d''un justificatif ou d''une référence de paiement.',
   'Justificatif reçu — réservation {{reference}}',
   '<h1>Justificatif bien reçu</h1>
<p>Bonjour {{first_name}},</p>
<p>Nous avons bien reçu les informations de paiement de votre réservation <strong>{{reference}}</strong>. Elles sont en cours de vérification par notre équipe.</p>
<p>Vous recevrez vos billets dès la validation du paiement.</p>
{{{tracking_button}}}', false),

  (p_event_id, 'payment_validated', 'E3 — Paiement validé', 'Confirme le paiement et transmet les billets électroniques.',
   'Paiement validé : vos billets pour le {{event_name}}',
   '<h1>Votre place est confirmée !</h1>
<p>Bonjour {{first_name}},</p>
<p>Votre paiement pour la réservation <strong>{{reference}}</strong> a été validé. Vous trouverez ci-dessous vos billets électroniques (également joints en PDF).</p>
{{{placement_block}}}
{{{tickets_block}}}
<p>Présentez le QR code de chaque billet à l''entrée, sur votre téléphone ou imprimé. Chaque participant dispose de son propre billet.</p>
<p>{{access_conditions}}</p>', true),

  (p_event_id, 'payment_correction', 'E4 — Paiement à corriger', 'Demande la correction d''une information ou d''un justificatif.',
   'Action requise : paiement de votre réservation {{reference}}',
   '<h1>Une correction est nécessaire</h1>
<p>Bonjour {{first_name}},</p>
<p>Nous n''avons pas pu valider le paiement de votre réservation <strong>{{reference}}</strong> :</p>
<blockquote>{{reason}}</blockquote>
<p>Merci de transmettre une information ou un justificatif corrigé depuis votre espace de suivi.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}', false),

  (p_event_id, 'payment_reminder', 'E5 — Rappel de paiement', 'Rappel automatique avant l''expiration de la réservation.',
   'Rappel : finalisez le paiement de votre réservation {{reference}}',
   '<h1>N''oubliez pas votre paiement</h1>
<p>Bonjour {{first_name}},</p>
<p>Il reste <strong>{{amount_due}}</strong> à régler pour votre réservation <strong>{{reference}}</strong>. Sans paiement avant le <strong>{{expires_at}}</strong>, vos places seront libérées.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}', false),

  (p_event_id, 'placement_changed', 'E6 — Modification de placement', 'Communique les nouvelles informations de salle, table et siège.',
   'Mise à jour de votre placement — {{event_name}}',
   '<h1>Votre placement a été mis à jour</h1>
<p>Bonjour {{first_name}},</p>
<p>L''organisation a modifié le placement de votre réservation <strong>{{reference}}</strong>. Voici vos nouvelles informations :</p>
{{{placement_block}}}
<p><strong>Important :</strong> les billets précédents ne sont plus valables. Utilisez uniquement les nouveaux billets ci-dessous.</p>
{{{tickets_block}}}', true),

  (p_event_id, 'event_reminder', 'E7 — Rappel événementiel', 'Informations pratiques avant l''événement.',
   'Rappel : le {{event_name}} approche',
   '<h1>Le grand soir approche !</h1>
<p>Bonjour {{first_name}},</p>
<p>Nous avons hâte de vous accueillir au <strong>{{event_name}}</strong> le <strong>{{event_date}}</strong> à <strong>{{event_time}}</strong>.</p>
<p>Lieu : {{venue}} — {{address}}<br>Ouverture des portes : {{doors_time}}<br>Tenue : {{dress_code}}</p>
{{{placement_block}}}
{{{tickets_block}}}
<p>{{access_conditions}}</p>', true),

  (p_event_id, 'booking_cancelled', 'E8a — Annulation', 'Informe de l''annulation d''une réservation.',
   'Annulation de votre réservation {{reference}}',
   '<h1>Réservation annulée</h1>
<p>Bonjour {{first_name}},</p>
<p>Votre réservation <strong>{{reference}}</strong> pour le {{event_name}} a été annulée.</p>
<blockquote>{{reason}}</blockquote>
<p>Les billets associés ne sont plus valables. Pour toute question, contactez-nous : {{contact_email}}.</p>', false),

  (p_event_id, 'booking_expired', 'E8b — Expiration', 'Informe de l''expiration d''une réservation non payée.',
   'Expiration de votre réservation {{reference}}',
   '<h1>Réservation expirée</h1>
<p>Bonjour {{first_name}},</p>
<p>Faute de paiement dans le délai imparti, votre réservation <strong>{{reference}}</strong> a expiré et les places ont été libérées.</p>
<p>Si vous avez effectué un paiement, contactez-nous rapidement : {{contact_email}}.</p>', false),

  (p_event_id, 'thank_you', 'E9 — Remerciement', 'Message envoyé après l''événement.',
   'Merci pour votre présence au {{event_name}}',
   '<h1>Merci !</h1>
<p>Bonjour {{first_name}},</p>
<p>Toute l''équipe de {{organization_name}} vous remercie d''avoir participé au <strong>{{event_name}}</strong>. Nous espérons que vous avez passé une excellente soirée.</p>
<p>Belles fêtes de fin d''année !</p>', false),

  (p_event_id, 'tracking_link', 'Lien de suivi', 'Renvoi du lien sécurisé de suivi à la demande du participant.',
   'Votre lien de suivi — réservation {{reference}}',
   '<h1>Votre lien de suivi</h1>
<p>Bonjour {{first_name}},</p>
<p>Voici le lien sécurisé permettant de suivre votre réservation <strong>{{reference}}</strong>. Les liens envoyés précédemment ne sont plus valables.</p>
{{{tracking_button}}}
<p>Si vous n''êtes pas à l''origine de cette demande, ignorez ce message.</p>', false),

  (p_event_id, 'waitlist_joined', 'Liste d''attente — inscription', 'Confirme l''inscription en liste d''attente.',
   'Inscription en liste d''attente — {{event_name}}',
   '<h1>Vous êtes sur liste d''attente</h1>
<p>Bonjour {{first_name}},</p>
<p>Il n''y a plus de place compatible disponible pour le moment. Votre demande <strong>{{reference}}</strong> est inscrite sur liste d''attente.</p>
<p>Nous vous écrirons dès qu''une place se libère. <strong>N''effectuez aucun paiement avant cette confirmation.</strong></p>
{{{tracking_button}}}', false),

  (p_event_id, 'waitlist_offer', 'Liste d''attente — place disponible', 'Une place s''est libérée : instructions de paiement.',
   'Une place s''est libérée pour le {{event_name}}',
   '<h1>Bonne nouvelle !</h1>
<p>Bonjour {{first_name}},</p>
<p>Une place s''est libérée : votre réservation <strong>{{reference}}</strong> est désormais en attente de paiement, jusqu''au <strong>{{expires_at}}</strong>.</p>
<p>Montant : <strong>{{total}}</strong> — moyen choisi : <strong>{{payment_method}}</strong>.</p>
{{{payment_instructions_block}}}
{{{tracking_button}}}', false),

  (p_event_id, 'tickets_resend', 'Envoi des billets', 'Renvoi ou nouvelle émission des billets.',
   'Vos billets — {{event_name}}',
   '<h1>Vos billets</h1>
<p>Bonjour {{first_name}},</p>
<p>Voici vos billets à jour pour le <strong>{{event_name}}</strong> (réservation {{reference}}). Seule la dernière version de chaque billet est valable.</p>
{{{placement_block}}}
{{{tickets_block}}}', true),

  (p_event_id, 'custom_message', 'Message libre', 'Communication groupée rédigée par l''équipe.',
   '{{custom_subject}}',
   '<p>Bonjour {{first_name}},</p>
{{{custom_message_block}}}
<p>L''équipe {{organization_name}}</p>', false)
  on conflict (event_id, code) do nothing;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- -------------------------------------------------------------- Événement ---
do $$
declare
  v_event uuid;
  v_student uuid;
  v_staff uuid;
  v_room uuid;
begin
  insert into public.events (slug, name, organization_name, description, status)
  values ('gala-noel-mbn', 'Gala de Noël MBN', 'MBN Global Education',
          'Une soirée d''exception pour célébrer ensemble la fin d''année.', 'draft')
  returning id into v_event;

  insert into public.participant_categories (event_id, code, label, description, requires_verification, sort_order)
  values (v_event, 'student', 'Étudiant', 'Étudiant(e) d''un établissement du réseau MBN.', false, 1)
  returning id into v_student;
  insert into public.participant_categories (event_id, code, label, description, requires_verification, sort_order)
  values (v_event, 'staff', 'Membre de l''administration', 'Personnel administratif ou pédagogique. Appartenance vérifiée par un gestionnaire.', true, 2)
  returning id into v_staff;
  insert into public.participant_categories (event_id, code, label, description, requires_verification, sort_order)
  values (v_event, 'guest', 'Invité(e) extérieur(e)', 'Accompagnant(e) d''un pass couple, extérieur(e) au réseau MBN.', false, 3);

  insert into public.ticket_types (event_id, category_id, code, name, description, price_cents, seats_count, sort_order) values
    (v_event, v_student, 'solo', 'Pass Solo', 'Une place pour le gala.', 500, 1, 1),
    (v_event, v_student, 'couple', 'Pass Couple', 'Deux places côte à côte, pour vous et la personne de votre choix.', 800, 2, 2),
    (v_event, v_staff, 'solo', 'Pass Solo', 'Une place pour le gala.', 500, 1, 1),
    (v_event, v_staff, 'couple', 'Pass Couple', 'Deux places côte à côte, pour vous et la personne de votre choix.', 1000, 2, 2);

  -- Paramètres configurables (laissés vides : à compléter dans l'administration)
  insert into public.settings (event_id, key, value, is_public) values
    (v_event, 'payment.methods', jsonb_build_object(
       'wero', jsonb_build_object('enabled', true, 'beneficiary', '', 'phone', '', 'instructions', ''),
       'paypal', jsonb_build_object('enabled', true, 'email', '', 'link', '', 'instructions', ''),
       'bank_transfer', jsonb_build_object('enabled', true, 'holder', '', 'iban', '', 'bic', '', 'bank_name', '', 'instructions', ''),
       'cash', jsonb_build_object('enabled', true, 'collector', '', 'location', '', 'hours', '', 'instructions', '')
     ), true),
    (v_event, 'legal', jsonb_build_object(
       'publisher_name', 'MBN Global Education', 'publisher_address', '', 'publisher_registration', '',
       'publication_director', '', 'host_frontend', 'Netlify, Inc. — 512 2nd Street, Suite 200, San Francisco, CA 94107, États-Unis',
       'host_backend', 'Supabase, Inc. — hébergement de la base de données (région à préciser)',
       'dpo_contact', '', 'privacy_extra', ''
     ), true);

  -- Questions fréquentes (modifiables dans l'administration)
  insert into public.settings (event_id, key, value, is_public) values
    (v_event, 'faq', jsonb_build_array(
       jsonb_build_object('question', 'Comment réserver ma place ?', 'answer', 'Remplissez le formulaire de réservation en trois étapes : choix du profil et du pass, informations des participants, puis récapitulatif et moyen de paiement. Vous recevez immédiatement une référence de réservation et un lien de suivi personnel par e-mail.'),
       jsonb_build_object('question', 'Puis-je choisir ma place ?', 'answer', 'Non. Le placement est attribué automatiquement par l''organisation selon les règles de l''événement (salles, tables, places réservées). Votre salle, votre table et votre place vous sont communiquées une fois la réservation confirmée.'),
       jsonb_build_object('question', 'Comment fonctionne le pass couple ?', 'answer', 'Le pass couple concerne deux personnes. Elles sont placées côte à côte, à la même table, et chacune reçoit son propre billet nominatif avec un QR code distinct.'),
       jsonb_build_object('question', 'Quels moyens de paiement sont acceptés ?', 'answer', 'Les moyens proposés sont affichés lors de la réservation (Wero, PayPal, virement bancaire ou espèces, selon la configuration). Les coordonnées de paiement vous sont communiquées après l''enregistrement de votre réservation. Indiquez toujours votre référence de réservation avec votre paiement.'),
       jsonb_build_object('question', 'Quand ma réservation est-elle confirmée ?', 'answer', 'Chaque paiement est vérifié manuellement par l''équipe. Votre réservation est confirmée, et vos billets envoyés par e-mail, après cette validation. Pour la catégorie Administration, l''appartenance est également vérifiée par un gestionnaire.'),
       jsonb_build_object('question', 'Mes places sont-elles bloquées en attendant le paiement ?', 'answer', 'Oui, vos places sont réservées temporairement jusqu''à la date limite indiquée dans votre e-mail de confirmation. Sans paiement dans ce délai, la réservation expire et les places sont libérées.'),
       jsonb_build_object('question', 'J''ai perdu mon lien de suivi.', 'answer', 'Rendez-vous sur la page « Suivre ma réservation » et indiquez votre référence et votre adresse e-mail : un nouveau lien vous sera envoyé. Les liens précédents ne seront plus valables.'),
       jsonb_build_object('question', 'Que dois-je présenter à l''entrée ?', 'answer', 'Chaque participant présente son billet avec QR code, sur téléphone ou imprimé. Un billet ne permet qu''une seule entrée. Si un billet vous a été renvoyé, seule la version la plus récente est valable.'),
       jsonb_build_object('question', 'Que se passe-t-il si l''événement est complet ?', 'answer', 'Vous pouvez vous inscrire sur liste d''attente. Si une place compatible se libère, vous recevez un e-mail avec les instructions de paiement. N''effectuez aucun paiement avant cette confirmation.'),
       jsonb_build_object('question', 'Puis-je annuler ma réservation ?', 'answer', 'Contactez l''organisation à l''adresse indiquée sur le site en précisant votre référence. Les conditions applicables sont détaillées dans les conditions de participation.')
     ), true);

  -- Salles et plans types provisoires (à remplacer par les plans réels)
  insert into public.rooms (event_id, code, name, capacity, fill_order, admin_priority_seats, plan_width, plan_height, notes)
  values (v_event, 'S204', 'Salle 204', 100, 1, 0, 1400, 1000, 'Salle principale — plan type provisoire à valider.')
  returning id into v_room;
  perform public.generate_room_template(v_room, 'round', 10, 10, 5);
  perform public.apply_admin_quota(v_room, 20);

  insert into public.rooms (event_id, code, name, capacity, fill_order, admin_priority_seats, plan_width, plan_height, notes)
  values (v_event, 'S205', 'Salle 205', 30, 2, 0, 1000, 700, 'Salle secondaire — plan type provisoire à valider.')
  returning id into v_room;
  perform public.generate_room_template(v_room, 'round', 5, 6, 3);
  perform public.apply_admin_quota(v_room, 6);

  insert into public.rooms (event_id, code, name, capacity, fill_order, admin_priority_seats, plan_width, plan_height, notes)
  values (v_event, 'S203', 'Salle 203', 30, 3, 0, 1000, 700, 'Salle complémentaire — plan type provisoire à valider.')
  returning id into v_room;
  perform public.generate_room_template(v_room, 'round', 5, 6, 3);
  perform public.apply_admin_quota(v_room, 6);

  perform public.seed_email_templates(v_event);
end $$;
