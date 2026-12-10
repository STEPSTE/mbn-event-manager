# Guide de configuration des e-mails

Les e-mails aux participants sont envoyés par **Resend**, depuis l'Edge Function
`scheduler`, qui est la seule à détenir la clé API. Chaque e-mail passe par une
**file d'attente en base** (`email_jobs`) : rien n'est perdu si Resend est
momentanément indisponible, et rien n'est envoyé deux fois.

## 1. Configurer Resend

1. Créez un compte Resend, puis *Domains › Add Domain* avec un domaine (ou un
   sous-domaine dédié, par exemple `billetterie.mbn-education.fr`) que
   l'organisation contrôle.
2. Ajoutez chez l'hébergeur DNS les enregistrements indiqués par Resend :
   **SPF** et **DKIM** (obligatoires), **DMARC** (fortement recommandé, par exemple
   `v=DMARC1; p=quarantine; rua=mailto:dmarc@votre-domaine.fr`).
3. Attendez le statut *Verified*.
4. *API Keys › Create API Key* : permission *Sending access*, limitée au domaine.
5. Enregistrez les secrets côté Supabase (jamais dans Netlify ni dans le code) :

```bash
supabase secrets set RESEND_API_KEY=re_xxx EMAIL_FROM="Gala de Noël MBN <billetterie@billetterie.mbn-education.fr>"
```

`EMAIL_FROM` doit utiliser le domaine vérifié. Les réponses des participants
partent vers l'adresse de contact de l'événement (*Paramètres › Événement*).

**E-mails d'authentification du personnel** (invitation, mot de passe oublié) :
Supabase les envoie lui-même. Renseignez le SMTP de Resend dans *Authentication ›
Emails › SMTP Settings* (hôte `smtp.resend.com`, port 465, utilisateur `resend`,
mot de passe = une clé API Resend).

## 2. Fonctionnement de la file

1. Une action métier (réservation, validation de paiement, déplacement…) ajoute
   un message à la file, dans **la même transaction**. Une **clé d'idempotence**
   empêche les doublons : rejouer une automatisation ou recalculer un billet ne
   produit pas de second e-mail.
2. Chaque minute, la tâche planifiée appelle `scheduler`, qui réserve un lot de
   messages (`FOR UPDATE SKIP LOCKED` : deux exécutions simultanées ne prennent
   jamais le même message), les met en forme, joint les billets PDF si le modèle
   le prévoit, puis les transmet à Resend (avec une clé d'idempotence propre à
   chaque tentative, pour qu'un appel réseau rejoué ne produise pas de doublon).
3. Résultat :
   - **succès** : statut « Envoyé », identifiant Resend conservé ;
   - **erreur temporaire** (réseau, limite de débit, erreur 5xx) : nouvelle
     tentative après 2, 4, 8, 16… minutes (au plus 4 heures d'écart), dans la
     limite de **5 tentatives** ;
   - **erreur définitive** (adresse refusée…) : statut « Échec » immédiat ;
   - **clé API refusée ou expéditeur invalide** : le lot est interrompu dès la
     première erreur ; les messages restants repartent en file avec le motif
     « Envoi suspendu » (inutile d'épuiser leurs tentatives contre une
     configuration erronée).
4. Un message bloqué en cours de traitement depuis plus de 15 minutes (par
   exemple après une coupure) est automatiquement remis en file.
5. Un rappel devenu sans objet (paiement reçu entre-temps, réservation annulée)
   est ignoré sans être envoyé.

Un échec d'envoi **n'annule jamais** une opération : un paiement validé reste
validé et le billet reste valide, consultable depuis le lien de suivi.

**Aucun envoi n'est simulé** : sans `RESEND_API_KEY`, les messages restent en
file (visibles dans le back-office) jusqu'à ce que la clé soit configurée.

Le jeton secret du lien de suivi n'est jamais copié dans la file : le lien est
reconstitué côté serveur au moment de l'envoi, puis effacé du message.

## 3. Modèles

| Code | E-mail | Billets PDF joints |
| --- | --- | --- |
| `booking_confirmation` | E1 — Confirmation de réservation (instructions de paiement, lien de suivi) | non |
| `proof_received` | E2 — Justificatif reçu | non |
| `payment_validated` | E3 — Paiement validé | **oui** |
| `payment_correction` | E4 — Paiement à corriger | non |
| `payment_reminder` | E5 — Rappel de paiement | non |
| `placement_changed` | E6 — Modification de placement | **oui** (nouvelle version) |
| `event_reminder` | E7 — Rappel événementiel | **oui** |
| `booking_cancelled` | E8a — Annulation | non |
| `booking_expired` | E8b — Expiration | non |
| `thank_you` | E9 — Remerciement | non |
| `tickets_resend` | Envoi des billets (à la demande) | **oui** |
| `tracking_link` | Lien de suivi (« j'ai perdu mon lien ») | non |
| `waitlist_joined` | Liste d'attente — inscription | non |
| `waitlist_offer` | Liste d'attente — place disponible | non |
| `custom_message` | Message libre (envois groupés) | non |

Les modèles se modifient dans *Communications › Modèles* (permission
`communications.templates`) :

- variables entre doubles accolades (`{{first_name}}`, `{{reference}}`,
  `{{event_date}}`, `{{expires_at}}`…) insérables depuis l'éditeur ; une
  variable inconnue est signalée avant l'enregistrement ;
- blocs prêts à l'emploi : `{{payment_instructions_block}}`,
  `{{tracking_button}}`, `{{placement_block}}`, `{{tickets_block}}`,
  `{{participants_block}}` ;
- **aperçu** avec les données d'une vraie réservation, dans un cadre isolé ;
- les balises de script et les attributs d'événement sont refusés (protection
  XSS) ; les valeurs des participants sont toujours échappées ;
- un modèle peut être désactivé.

Les informations non renseignées (date, lieu…) s'affichent « à confirmer » : les
e-mails n'inventent jamais de coordonnées de paiement manquantes.

## 4. Délais des envois automatiques

Réglables dans *Paramètres › Automatisations* :

| Envoi | Réglage | Défaut |
| --- | --- | --- |
| Rappel de paiement | heures avant l'expiration de la réservation | 24 h |
| Rappel événementiel | heures avant le début | 48 h |
| Remerciement | heures après la fin | 24 h |

## 5. Suivi et relances

*Communications › File d'envoi* :

- filtre par statut (en file, en cours, envoyé, échec, annulé) ;
- **relancer** un message en échec, **annuler** un message en attente ;
- **Traiter la file maintenant** : déclenche immédiatement l'envoi, sans
  attendre la tâche planifiée.

La fiche de chaque réservation liste aussi ses e-mails et leur statut. Le
tableau de bord signale les e-mails en échec.

## 6. Envois groupés

*Communications › Envoyer* : choisissez un modèle ou un message libre, filtrez
les destinataires (statut, catégorie, salle…), vérifiez l'estimation du nombre
de destinataires, puis envoyez. Les messages passent par la même file, avec les
mêmes garanties.

## 7. En local

La pile locale (`npm run local:stack`) traite la file avec le **même code** de
rendu, mais dépose les messages dans `.local-stack/outbox/` au lieu de les
envoyer : un dossier par message, avec `message.html`, `message.json` (en-têtes,
version texte) et les billets PDF joints.

## 8. Dépannage

| Symptôme | Cause probable |
| --- | --- |
| Messages qui restent « en attente » | tâche `mbn-scheduler` absente ou inactive, `CRON_SECRET` différent entre Vault et les secrets des fonctions, ou `RESEND_API_KEY` absente |
| Échecs « domain not verified » | `EMAIL_FROM` n'utilise pas le domaine vérifié dans Resend |
| E-mails classés en indésirables | DKIM ou DMARC manquants, expéditeur sans rapport avec le domaine |
| Invitations du personnel non reçues | SMTP Supabase non configuré (limite du service intégré) |
