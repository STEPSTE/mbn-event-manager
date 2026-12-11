# Guide de configuration Supabase (production)

Toute la logique métier sensible (placement, paiements, billets, contrôle des
entrées, droits) est exécutée **dans PostgreSQL** par des fonctions
`SECURITY DEFINER` qui vérifient les permissions. Les tables sont protégées par
RLS en **lecture seule** pour le personnel habilité ; aucune écriture directe
n'est possible depuis le navigateur. Les trois Edge Functions ne gèrent que ce qui
exige un secret ou un fichier : envoi des e-mails, dépôt des justificatifs,
invitations du personnel.

## 1. Créer le projet

1. Créez un projet Supabase dans la région **UE** (données personnelles d'étudiants).
2. Notez dans *Project Settings › API* : l'URL du projet et la clé `anon`
   (publiques, destinées au frontend). La clé `service_role` ne doit **jamais**
   sortir de Supabase : les Edge Functions la reçoivent automatiquement.
3. Activez les extensions *pg_cron* et *pg_net* (*Database › Extensions*).

## 2. Appliquer les migrations

**Sans ligne de commande** : ouvrez `supabase/install-production.sql` (toutes les
migrations regroupées, dans l'ordre), copiez tout son contenu dans
*SQL Editor › New query* et cliquez *Run* — une seule fois, sur un projet vide.
Le fichier est régénéré à chaque nouvelle migration (voir
`scripts/build-install-sql.sh`).

**Avec la ligne de commande** :

```bash
supabase login
```

```bash
supabase link --project-ref <REF-DU-PROJET>
```

```bash
supabase db push
```

Les 14 migrations créent le schéma, les rôles et permissions, le moteur de
placement, l'API publique et d'administration, les buckets de stockage, la
publication temps réel et les données de référence :

- 3 salles (S204 : 100 places, S205 : 30, S203 : 30 ; total 160) avec un plan
  **provisoire** à tables rondes, à remplacer par les plans réels ;
- 2 catégories (Étudiant, Administration) et 4 pass (5 €, 8 €, 5 €, 10 €) ;
- 6 rôles et 23 permissions ;
- 15 modèles d'e-mails ;
- l'événement « Gala de Noël MBN » en **brouillon**, sans date ni lieu.

> **Ne chargez jamais `supabase/seed.sql` en production** : ce fichier contient
> les données de démonstration fictives (`supabase db push` ne l'exécute pas,
> sauf avec l'option `--include-seed`).

## 3. Authentification

Dans *Authentication › Providers › Email* et *Authentication › Settings* :

| Réglage | Valeur |
| --- | --- |
| Inscriptions publiques (*Allow new users to sign up*) | **désactivées** : le personnel est invité |
| Confirmation de l'e-mail | activée |
| Longueur minimale du mot de passe | 12 caractères, minuscules, majuscules et chiffres |
| Connexions anonymes | désactivées |

Dans *Authentication › URL Configuration* :

- **Site URL** : l'URL publique du site, par exemple `https://gala.example.org` ;
- **Redirect URLs** : `https://gala.example.org/admin/mot-de-passe` (invitation et
  réinitialisation du mot de passe).

Les participants n'ont **pas** de compte : ils suivent leur réservation par un
lien personnel (référence + jeton secret).

Configurez aussi un SMTP personnalisé pour les e-mails d'authentification
(*Authentication › Emails › SMTP Settings*) : le service intégré de Supabase est
limité à quelques messages par heure. Les identifiants SMTP de Resend conviennent
(voir le [guide des e-mails](04-EMAILS.md)).

## 4. Déployer les Edge Functions

```bash
supabase functions deploy scheduler --no-verify-jwt
```

```bash
supabase functions deploy submit-payment-proof --no-verify-jwt
```

```bash
supabase functions deploy admin-users
```

| Fonction | Appelée par | Contrôle d'accès |
| --- | --- | --- |
| `scheduler` | tâche planifiée (pg_cron) ou bouton « Traiter la file maintenant » | en-tête `x-cron-secret`, ou jeton d'un membre du personnel ayant `communications.send` |
| `submit-payment-proof` | participant, depuis son suivi | référence + jeton de suivi ; type de fichier vérifié par signature ; 5 Mo maximum ; limitation par IP |
| `admin-users` | page Utilisateurs | jeton d'un membre du personnel ayant `users.manage` |

`--no-verify-jwt` est nécessaire pour `scheduler` (appel par pg_cron) et
`submit-payment-proof` (participants sans compte) : ces fonctions font leurs
propres contrôles.

## 5. Secrets des Edge Functions

```bash
supabase secrets set RESEND_API_KEY=re_xxx EMAIL_FROM="Gala de Noël MBN <billetterie@votre-domaine.fr>" PUBLIC_SITE_URL=https://gala.example.org ALLOWED_ORIGINS=https://gala.example.org CRON_SECRET=<valeur-aléatoire> IP_HASH_SALT=<valeur-aléatoire>
```

Générez les valeurs aléatoires avec, par exemple :

```bash
openssl rand -base64 32
```

| Secret | Obligatoire | Rôle |
| --- | --- | --- |
| `RESEND_API_KEY` | oui (pour envoyer) | clé API Resend. Sans elle, les e-mails restent dans la file, rien n'est simulé |
| `EMAIL_FROM` | oui (pour envoyer) | expéditeur sur un domaine vérifié dans Resend |
| `PUBLIC_SITE_URL` | oui | base des liens des e-mails et des invitations |
| `ALLOWED_ORIGINS` | recommandé | origines CORS autorisées, séparées par des virgules |
| `CRON_SECRET` | oui | secret partagé avec la tâche planifiée |
| `IP_HASH_SALT` | facultatif | sel de l'empreinte des adresses IP (limitation anti-abus) ; les IP ne sont jamais stockées en clair |

`SUPABASE_URL`, `SUPABASE_ANON_KEY` et `SUPABASE_SERVICE_ROLE_KEY` sont fournis
automatiquement aux fonctions.

## 6. Stockage

Créés par la migration `20261209001400` :

- `payment-proofs` : **privé**. Les justificatifs ne sont lisibles que par les
  personnes ayant `payments.read`, via une URL signée temporaire. Ils sont
  supprimés automatiquement à l'anonymisation ou à la fin de la durée de
  conservation.
- `event-assets` : public (logo, affiche), en écriture pour `event.manage`.

## 7. Tâches planifiées

Ouvrez `supabase/sql/cron_setup.sql`, remplacez les deux valeurs entre chevrons
(URL du projet, valeur de `CRON_SECRET`), puis exécutez-le **une fois** dans
l'éditeur SQL. Les secrets sont stockés dans Supabase Vault, pas dans le code.

| Tâche | Fréquence | Contenu |
| --- | --- | --- |
| `mbn-maintenance` | 5 min | expiration des réservations non payées, liste d'attente, rappels de paiement et d'événement, remerciements, contrôle de cohérence, anonymisation en fin de conservation, purge technique |
| `mbn-scheduler` | 1 min | envoi de la file d'e-mails (Resend), suppression des fichiers en attente |

Toutes ces tâches sont **idempotentes** : les relancer ne crée ni doublon ni
e-mail répété. Vérification :

```sql
select jobname, schedule, active from cron.job;
```

```sql
select * from cron.job_run_details order by start_time desc limit 20;
```

## 8. Créer le premier super administrateur

Aucun compte n'est créé par les migrations : **aucun mot de passe n'existe dans
le code**.

1. *Authentication › Users › Add user › Create new user* : saisissez l'adresse
   de la personne et un mot de passe **choisi à ce moment-là** par elle (12
   caractères au moins), cochez *Auto Confirm User*.
2. Dans l'éditeur SQL :

   ```sql
   select public.bootstrap_super_admin('direction@votre-domaine.fr');
   ```

   Cette fonction n'est exécutable que depuis l'éditeur SQL (rôle `postgres`) et
   **une seule fois** : elle refuse de fonctionner dès qu'un super administrateur
   existe.
3. Connectez-vous sur `/admin`. Les autres membres de l'équipe s'invitent ensuite
   depuis *Utilisateurs* : ils reçoivent un lien pour choisir leur propre mot de
   passe.

## 9. Configurer puis publier l'événement

L'événement reste en **brouillon** (invisible, réservations refusées) tant que
l'organisation ne l'a pas configuré. Dans le back-office (*Paramètres*) :

1. **Événement** : date, horaires, lieu, adresse, code vestimentaire, contact,
   fuseau horaire.
2. **Paiement** : coordonnées Wero, PayPal, virement (IBAN, BIC, titulaire),
   modalités pour les espèces. Un moyen activé sans coordonnées est signalé
   « Coordonnées manquantes ».
3. **Réservations** : ouverture et clôture des ventes, durée de blocage
   (72 h par défaut), réservations actives maximales par adresse.
4. **Tarifs**, **mentions légales**, **FAQ**.
5. *Salles* : quotas administration par salle, puis plans réels dans l'éditeur ;
   cochez « Plan conforme à la salle réelle » une fois vérifié.
6. Passez le statut de l'événement à **Publié**.

## 10. Temps réel

La migration ajoute les tables `payments`, `seat_assignments` et `checkins` à la
publication `supabase_realtime`. Le back-office s'abonne à leurs changements
(filtrés par RLS) pour actualiser le tableau de bord, les paiements, le plan de
placement et le contrôle des entrées. Avec `VITE_REALTIME=false`, il se rafraîchit
périodiquement à la place.

## 11. Sauvegardes et supervision

- Activez les sauvegardes quotidiennes (ou PITR) du projet.
- Le *Journal* du back-office trace toutes les opérations sensibles : paiements,
  placements, droits, exports RGPD.
- Les e-mails en échec apparaissent sur le tableau de bord et dans
  *Communications › File d'envoi*.
