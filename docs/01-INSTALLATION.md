# Guide d'installation (développement local)

Ce guide permet de lancer l'application sur un poste de développement, avec des
données de démonstration fictives, puis d'exécuter tous les tests.

## 1. Prérequis

| Outil | Version | Usage |
| --- | --- | --- |
| Node.js | 22 ou plus | frontend, scripts, tests |
| PostgreSQL (binaires serveur) | 15 à 17 | pile locale et tests de base de données |
| Navigateur Chromium | celui de Playwright | tests de bout en bout |
| Supabase CLI (facultatif) | 2.x | déploiement des migrations et des Edge Functions |

Deux façons de disposer d'un backend local :

- **Pile locale du projet (recommandée, sans Docker)** : `npm run local:stack`.
  Elle crée un PostgreSQL éphémère, applique les **vraies migrations**, charge la
  démonstration et expose une passerelle compatible `supabase-js` (API RPC, Auth,
  Storage, Edge Functions). Les e-mails sont rendus avec le même code que la
  production mais déposés dans `.local-stack/outbox/` : **rien n'est envoyé sur
  Internet**.
- **Supabase CLI** (`supabase start`, nécessite Docker) : utilise
  `supabase/config.toml` et `supabase/seed.sql`.

## 2. Installation

```bash
npm ci
```

Pour un backend Supabase hébergé, partez plutôt de `.env.example`
(`cp .env.example .env.local`) et renseignez l'URL et la clé `anon` du projet.

## 3. Lancer la pile locale

```bash
npm run local:stack
```

Au premier lancement, le script :

1. initialise PostgreSQL dans `.local-stack/pgdata` ;
2. applique `supabase/migrations/*.sql`, puis `supabase/seed.sql` (démonstration) ;
3. crée **un compte par rôle** avec un **mot de passe aléatoire**, écrit dans
   `.local-stack/credentials.json` (fichier ignoré par git) ;
4. écrit les paramètres de connexion dans `.local-stack/connection.json` ;
5. démarre la passerelle sur `http://localhost:54321`.

Options : `npm run local:stack -- --reset` (repart de zéro),
`npm run local:stack -- --no-seed` (base vide, sans démonstration).

Le script écrit les variables Vite de la pile dans `.local-stack/env.local` :
copiez-les dans `.env.local` (le temps réel y est désactivé, la passerelle
locale ne le fournissant pas ; le back-office se rafraîchit alors périodiquement).

```bash
cp .local-stack/env.local .env.local
```

## 4. Lancer le frontend

```bash
npm run dev
```

- Site public : http://localhost:5173
- Back-office : http://localhost:5173/admin (identifiants dans `.local-stack/credentials.json`)

Un bandeau « Environnement de démonstration » s'affiche sur le site public tant
que l'événement est marqué `is_demo` : les données de démonstration sont
clairement distinguées des données réelles.

## 5. Scripts disponibles

| Commande | Rôle |
| --- | --- |
| `npm run dev` | serveur de développement Vite |
| `npm run build` | vérification TypeScript puis build de production (`dist/`) |
| `npm run typecheck` | vérification TypeScript seule |
| `npm test` | tests unitaires (Vitest) |
| `npm run test:db` | tests de base de données sur un PostgreSQL éphémère, concurrence comprise |
| `npm run test:e2e` | tests de bout en bout (Playwright) ; nécessitent la pile locale et `npm run dev` |
| `npm run local:stack` | pile locale de développement |

### Tests de bout en bout et navigateur

Playwright utilise son Chromium habituel. Si un autre binaire Chromium est
installé (par exemple dans un environnement d'intégration continue), indiquez son
chemin :

```bash
PW_CHROMIUM_PATH=/chemin/vers/chromium npm run test:e2e
```

Pour viser une autre URL que `http://localhost:5173` (un build de production
servi localement, par exemple), utilisez `E2E_BASE_URL`. La procédure complète
est décrite dans le [rapport de tests](07-RAPPORT-DE-TESTS.md).

### Tests de base de données

`npm run test:db` cherche les binaires PostgreSQL dans `/usr/lib/postgresql/*/bin`.
Sur un autre système, indiquez-les :

```bash
PG_BIN=/opt/homebrew/opt/postgresql@17/bin npm run test:db
```

## 6. Arborescence

```
src/
  public/            site public : accueil, réservation en 3 étapes, suivi, billet
  admin/             back-office : pages, composants, bibliothèques (exports, géométrie…)
  components/ lib/   composants UI et utilitaires partagés
supabase/
  migrations/        schéma, RLS, RBAC, moteur de placement, API (fonctions RPC)
  functions/         Edge Functions : scheduler, submit-payment-proof, admin-users
    _shared/         rendu des e-mails, PDF des billets, jetons, envoi Resend (partagé avec le front)
  sql/cron_setup.sql planification (à exécuter une fois en production)
  seed.sql           données de démonstration (jamais en production)
  tests/             tests SQL
scripts/             pile locale, lanceurs de tests
tests/unit/          tests unitaires (Vitest)
e2e/                 tests de bout en bout (Playwright)
docs/                documentation
```
