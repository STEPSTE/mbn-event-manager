# Guide de déploiement Netlify

Le frontend est une application monopage statique (Vite). Netlify la construit et
la sert ; il ne détient **aucun secret** : seules l'URL du projet Supabase et la
clé publique `anon` y figurent.

Prérequis : le projet Supabase est configuré (voir [Supabase](02-SUPABASE.md)).

## 1. Créer le site

1. *Add new site › Import an existing project*, puis choisissez le dépôt.
2. Netlify lit `netlify.toml` :
   - commande de build : `npm run build` (vérification TypeScript puis Vite) ;
   - dossier publié : `dist` ;
   - Node.js 22.

## 2. Variables d'environnement

*Site configuration › Environment variables* :

| Variable | Valeur |
| --- | --- |
| `VITE_SUPABASE_URL` | `https://<ref>.supabase.co` |
| `VITE_SUPABASE_ANON_KEY` | clé `anon` du projet |
| `VITE_PUBLIC_SITE_URL` | URL publique du site, par exemple `https://gala.example.org` |
| `VITE_EVENT_SLUG` | facultatif : identifiant de l'événement affiché (par défaut, le plus récent publié) |
| `VITE_REALTIME` | facultatif : `false` pour désactiver le temps réel |

Ces valeurs sont intégrées au code envoyé au navigateur : **n'y mettez jamais**
la clé `service_role`, la clé Resend ni aucun autre secret.

Après toute modification de variable, relancez un déploiement : les variables
`VITE_*` sont figées au moment du build.

## 3. Domaine personnalisé

1. *Domain management › Add a domain* ; HTTPS est fourni automatiquement.
   Le scanner de QR codes exige HTTPS : les navigateurs n'autorisent la caméra
   que sur une origine sécurisée.
2. Reportez ce domaine :
   - dans Supabase, *Authentication › URL Configuration* (Site URL et
     `https://<domaine>/admin/mot-de-passe` dans Redirect URLs) ;
   - dans les secrets `PUBLIC_SITE_URL` et `ALLOWED_ORIGINS` des Edge Functions ;
   - dans `VITE_PUBLIC_SITE_URL`.

## 4. En-têtes de sécurité

`netlify.toml` applique à toutes les pages :

| En-tête | Effet |
| --- | --- |
| `Content-Security-Policy` | scripts du site uniquement (ni script inline ni `eval`) ; connexions limitées au site et à `*.supabase.co` ; aucun encadrement par un autre site |
| `Strict-Transport-Security` | HTTPS imposé |
| `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy` | protections classiques |
| `Permissions-Policy` | caméra autorisée pour le site seul (scanner), micro et géolocalisation refusés |
| `Cross-Origin-Opener-Policy` | isolement de la fenêtre |

Les fichiers de `/assets/*` (noms avec empreinte) sont mis en cache un an ;
`index.html` ne l'est jamais, pour que chaque déploiement soit pris en compte
immédiatement.

Cette politique a été vérifiée sur le build de production : toute la suite de
bout en bout passe sans aucune violation CSP (voir le
[rapport de tests](07-RAPPORT-DE-TESTS.md)).

> **Domaine Supabase personnalisé** : si l'API est servie sur un autre domaine
> que `*.supabase.co` (*Custom Domains*), ajoutez-le à `connect-src`
> (`https://api.votre-domaine.fr wss://api.votre-domaine.fr`), faute de quoi le
> navigateur bloquera les appels.

## 5. Routage

La règle `/* → /index.html (200)` permet d'ouvrir directement n'importe quelle
URL de l'application : lien de suivi, billet, page du back-office.

## 6. Vérifications après déploiement

1. La page d'accueil affiche l'événement (statut **Publié**) ; aucun bandeau
   « démonstration » n'apparaît.
2. Faites une réservation de test, puis vérifiez la réception de l'e-mail de
   confirmation (*Communications › File d'envoi* : statut « Envoyé »).
3. Validez son paiement : le billet PDF est envoyé et consultable depuis le lien
   de suivi.
4. Sur un smartphone, ouvrez `/admin/controle` et scannez le QR code du billet.
5. Annulez ensuite cette réservation de test, puis anonymisez-la (*Données
   personnelles*) pour qu'elle ne figure pas dans les rapports.

## 7. Déploiements suivants

Chaque envoi sur la branche de production redéploie le site. Les migrations SQL
et les Edge Functions se déploient séparément, avec la CLI Supabase
(`supabase db push`, `supabase functions deploy …`), **avant** le frontend
lorsqu'une version les modifie.
