# MBN Event Manager — Billetterie du Gala de Noël MBN

Application de billetterie de MBN Global Education : réservation en ligne en
trois étapes, paiements validés par l'équipe, placement automatique dans trois
salles (160 places), billets PDF à QR code, contrôle des entrées sur smartphone
et back-office complet.

## Fonctionnalités

- **Site public** : présentation de l'événement, réservation en 3 étapes
  (pass, participants, mode de paiement) ouverte par **deux QR codes**
  (étudiants / administration) qui fixent le profil, suivi personnel sans compte, billets
  en ligne et en PDF, FAQ et pages légales.
- **Placement automatique** : priorité et quotas pour l'administration, couples
  toujours sur deux sièges voisins, aucune surréservation possible, liste
  d'attente servie automatiquement. Le participant ne choisit jamais son siège.
- **Paiement sur place** : rien n'est payé en ligne. Le participant choisit
  seulement son mode (Wero, PayPal, virement, espèces) ; un encadreur passe avec
  la liste des inscrits (écran *Encaissement sur place*, exportable en PDF),
  encaisse et valide : les billets partent aussitôt. Paiements partiels et
  remboursements tracés.
- **Billets** : un billet par personne, QR code opaque et révocable, nouvelle
  version à chaque changement de place.
- **E-mails** : 15 modèles modifiables, file d'envoi avec reprise automatique
  (Resend).
- **Back-office** : tableau de bord temps réel, réservations, paiements,
  participants, billets, plan de placement interactif, éditeur de salles,
  contrôle des entrées, communications, rapports (CSV, Excel, PDF),
  utilisateurs et 6 rôles, journal d'audit, paramètres, RGPD.

## Technologies

React 19 · TypeScript · Vite · Tailwind CSS · React Router · React Hook Form ·
Zod · Lucide · Recharts · Supabase (PostgreSQL, Auth, Storage, Realtime, Edge
Functions) · Resend · pdf-lib · Netlify.

## Démarrage rapide (local, données fictives)

```bash
npm ci
```

```bash
npm run local:stack
```

Dans un second terminal :

```bash
cp .local-stack/env.local .env.local
```

```bash
npm run dev
```

Site : http://localhost:5173 — back-office : http://localhost:5173/admin
(identifiants aléatoires dans `.local-stack/credentials.json`).

## Documentation

| Document | Pour qui |
| --- | --- |
| [Installation](docs/01-INSTALLATION.md) | développeurs |
| [Configuration Supabase](docs/02-SUPABASE.md) | mise en production |
| [Déploiement Netlify](docs/03-NETLIFY.md) | mise en production |
| [Configuration des e-mails](docs/04-EMAILS.md) | mise en production, équipe |
| [Manuel administrateur](docs/05-MANUEL-ADMINISTRATEUR.md) | équipe billetterie |
| [Manuel du contrôle des entrées](docs/06-MANUEL-CONTROLE-ENTREES.md) | agents d'accueil |
| [Rapport de tests](docs/07-RAPPORT-DE-TESTS.md) | tous |
| [Décisions, hypothèses et limitations](docs/08-DECISIONS-ET-LIMITATIONS.md) | direction, équipe technique |

## Tests

```bash
npm run test:db
```

```bash
npm test
```

```bash
npm run test:e2e
```

Base de données : 309 assertions, concurrence comprise. Unitaires : 49 tests.
Bout en bout : 13 tests, y compris sur le build de production avec sa politique
CSP. Les 30 scénarios obligatoires sont couverts ; le détail figure dans le
[rapport de tests](docs/07-RAPPORT-DE-TESTS.md).

## Sécurité

- Aucun secret dans le code : `.env.example` ne contient que des variables
  publiques ; les clés Resend et `service_role` restent côté Supabase.
- Aucun compte administrateur pré-créé ni mot de passe codé en dur.
- RLS en lecture seule ; toutes les écritures passent par des fonctions qui
  vérifient les permissions et sont journalisées.
- Les données de démonstration (`supabase/seed.sql`) ne doivent jamais être
  chargées en production.
