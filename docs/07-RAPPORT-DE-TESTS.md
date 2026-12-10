# Rapport de tests

Exécution du 10 décembre 2026, sur la version livrée. Données **fictives**
uniquement (jeu de démonstration et données générées par les tests).

## 1. Synthèse

| Niveau | Outil | Périmètre | Résultat |
| --- | --- | --- | --- |
| Base de données : unitaires et intégration | SQL sur PostgreSQL 16 éphémère | 10 suites, 294 assertions | **294 / 294** |
| Base de données : concurrence | sessions PostgreSQL parallèles | 3 scénarios, 15 assertions | **15 / 15** |
| Frontend et modules partagés : unitaires | Vitest (jsdom) | 4 fichiers, 49 tests | **49 / 49** |
| Bout en bout | Playwright (Chromium, bureau et Pixel 7) | 13 tests | **13 / 13** |
| Bout en bout sur le build de production, avec les en-têtes de `netlify.toml` (CSP) | Playwright | 13 tests, 0 violation CSP | **13 / 13** |
| Vérification de types et build de production | `tsc -b`, Vite | application, Edge Functions partagées, tests | **sans erreur** |

Aucun test n'est ignoré ni marqué comme connu en échec.

## 2. Comment relancer

```bash
npm run test:db
```

```bash
npm test
```

Bout en bout : pile locale et serveur de développement lancés (voir
[installation](01-INSTALLATION.md)), puis :

```bash
npm run test:e2e
```

Sur le build de production, servi par n'importe quel serveur statique qui
applique les en-têtes de `netlify.toml` (domaine Supabase remplacé par celui de
la pile locale) :

```bash
E2E_BASE_URL=http://localhost:4173 npm run test:e2e
```

Chaque test de bout en bout comporte une **garde CSP** (`e2e/fixtures.ts`) :
toute violation de la politique de sécurité signalée par le navigateur fait
échouer le test.

## 3. Couverture des 30 scénarios obligatoires

Légende : **BD** = tests SQL (`supabase/tests/`), **CC** = tests de concurrence
(`scripts/concurrency-test.sh`), **U** = tests unitaires (`tests/unit/`),
**E2E** = Playwright (`e2e/`).

| # | Scénario | Couverture | Résultat |
| --- | --- | --- | --- |
| 1 | Réservation étudiant solo à 5 € | BD `02` ; E2E (parcours public complet en 3 étapes) ; U (formulaire) | OK |
| 2 | Réservation étudiant couple à 8 € | BD `02` ; U (second participant obligatoire) | OK |
| 3 | Réservation administration solo à 5 € | BD `02` (vérification de l'appartenance exigée) | OK |
| 4 | Réservation administration couple à 10 € | BD `02` | OK |
| 5 | Paiement Wero | BD `02` | OK |
| 6 | Paiement PayPal | BD `02` | OK |
| 7 | Virement bancaire | BD `02` (instructions affichées) ; E2E | OK |
| 8 | Paiement en espèces | BD `02` | OK |
| 9 | Validation manuelle d'un paiement | BD `05` (auteur et horodatage conservés, séparation des rôles) ; E2E (responsable financier) | OK |
| 10 | Refus d'un justificatif | BD `05` (paiement refusé, e-mail 4, réservation maintenue) | OK |
| 11 | Génération automatique d'un billet | BD `05` ; E2E (billet, QR code, PDF valide) | OK |
| 12 | Deux billets pour un couple | BD `05` (deux billets, deux QR distincts) ; U (PDF d'une page par billet) | OK |
| 13 | Placement adjacent d'un couple | BD `03` ; CC (chaque duo sur deux sièges voisins sous charge) ; U (adjacence géométrique) | OK |
| 14 | Priorité de placement de l'administration | BD `03` (zone prioritaire, au plus près de l'avant) | OK |
| 15 | Répartition de l'administration entre les salles | BD `03` (répartition sur les trois salles, quotas 20/6/6 respectés) | OK |
| 16 | Modification manuelle d'une place | BD `06` (changement de salle, verrouillage, siège occupé refusé) | OK |
| 17 | Échange de deux sièges | BD `06` | OK |
| 18 | Réservation simultanée de la dernière place | CC : 10 sessions, **1 acceptée, 9 refusées**, une seule affectation | OK |
| 19 | Dépassement des 160 places | BD `03` (161e place refusée) ; CC : **200 tentatives parallèles**, aucun siège attribué deux fois, capacité de chaque salle respectée | OK |
| 20 | Expiration d'une réservation | BD `09` (places libérées, e-mail 8, paiement en vérification protégé) | OK |
| 21 | Scan d'un billet valide | BD `07` (salle, table, siège affichés) ; E2E | OK |
| 22 | Double scan simultané | CC : 10 terminaux, **1 entrée validée, 9 « déjà utilisé »** ; BD `07` ; E2E (second scan) | OK |
| 23 | Scan d'un billet annulé | BD `07` (annulé, révoqué, non confirmé, inconnu) | OK |
| 24 | Accès non autorisé au back-office | BD `08` (RLS, fonctions refusées sans permission, compte désactivé) ; E2E (observateur, agent d'accueil, mauvais mot de passe) | OK |
| 25 | Accès public à un justificatif privé | BD `08` (bucket privé, URL signée réservée à `payments.read`) | OK |
| 26 | Échec d'envoi d'un e-mail | BD `09` (nouvelle tentative, backoff, échec définitif, relance) ; U (classement des erreurs Resend, lot suspendu) | OK |
| 27 | Modification d'un placement après émission | BD `06` (ancien billet révoqué, nouveau QR, e-mail 6) ; BD `07` (ancienne version refusée au scan) | OK |
| 28 | Utilisation sur smartphone | E2E projet « mobile » (Pixel 7 : contrôle des entrées, sans défilement horizontal) ; vérifications visuelles sur iPhone 13 pendant le développement | OK |
| 29 | Export des rapports | BD `10` (contenu des rapports et droits d'accès) ; E2E (CSV, Excel et PDF téléchargés et contrôlés ; agent d'accueil refusé) ; U (échappement CSV contre l'injection de formules) | OK |
| 30 | Couple sans paire de sièges adjacents | BD `04` (pass indisponible, jamais de séparation, liste d'attente, service automatique dès qu'une paire se libère) | OK |

## 4. Détail par suite

### Base de données (`npm run test:db`)

Chaque fichier s'exécute dans une base clonée depuis un modèle sur lequel les
14 migrations ont été appliquées (isolement complet entre suites).

| Suite | Assertions | Contenu principal |
| --- | --- | --- |
| `01_reference_data` | 31 | 3 salles = 160 places, tarifs, rôles, plans provisoires, événement en brouillon sans date inventée |
| `02_public_booking` | 50 | scénarios 1 à 8, validations, anti-robot, limitation par IP, IP jamais en clair, clôture |
| `03_placement_engine` | 21 | priorité et quotas administration, couples, 161e place refusée, liste d'attente |
| `04_couples_and_blocking` | 14 | absence de paire adjacente, zones et tables bloquées, libération des places prioritaires |
| `05_payments_tickets` | 33 | validation, refus, paiement partiel, billets, QR sans donnée personnelle, remboursement |
| `06_admin_placement` | 36 | déplacements, échanges, couples, versions de billet, réorganisation, éditeur de plans |
| `07_checkin` | 18 | tous les résultats de scan, recherche manuelle, annulation d'un passage |
| `08_security` | 29 | RLS, permissions, élévation de privilèges, jetons illisibles, XSS des modèles |
| `09_automation_emails_gdpr` | 30 | expiration, rappels, idempotence, file d'e-mails, RGPD |
| `10_dashboard_reports` | 32 | indicateurs, rapports, masquage pour l'observateur, paramètres |
| Concurrence | 15 | scénarios 18, 22 et surréservation (200 tentatives / 160 places) |

### Unitaires (`npm test`)

| Fichier | Tests | Contenu |
| --- | --- | --- |
| `booking-schema.test.ts` | 13 | règles du formulaire en 3 étapes ; la requête ne contient **aucun champ de siège** |
| `admin-lib.test.ts` | 11 | CSV (injection de formules), montants, géométrie des plans, fuseau horaire, lecture des QR codes |
| `shared-email-pdf.test.ts` | 17 | rendu et échappement des e-mails, coordonnées manquantes jamais inventées, PDF des billets |
| `shared-worker.test.ts` | 8 | file d'e-mails, erreurs Resend, signature des justificatifs |

### Bout en bout (`npm run test:e2e`)

| Test | Vérifie |
| --- | --- |
| Parcours complet (6 tests en série) | réservation publique sans choix de siège → suivi sans billet → validation du paiement → billet et QR → PDF → entrée validée puis « déjà utilisé » |
| Sécurité (4 tests) | QR inconnu, observateur, mauvais mot de passe, agent d'accueil sans validation de paiement |
| Rapports (2 tests) | exports CSV / Excel / PDF, accès refusé à l'agent d'accueil |
| Mobile (1 test) | écran de contrôle sur smartphone |

## 5. Vérifications complémentaires

- **CSP de production** : navigation de toutes les pages publiques et
  d'administration, téléchargement des billets et des rapports, caméra du
  scanner, aperçu des e-mails : aucune violation. Correctif apporté pendant
  cette vérification : la bibliothèque de validation sondait `Function('')`, ce
  que la CSP refuse ; elle fonctionne désormais en mode sans compilation
  dynamique.
- **Fuseau horaire** : saisie d'un horaire depuis un navigateur réglé sur
  New York, enregistré à l'heure de Paris attendue.
- **Édition de plans** : enregistrement et versionnement, renommage croisé de
  tables (défaut corrigé et couvert par la suite `06`).
- **Rendu visuel** : pages publiques et back-office contrôlées en captures
  d'écran, sur ordinateur et sur iPhone 13.

## 6. Non couvert par les tests automatisés

- **Envoi réel par Resend** : le client Resend est testé avec des réponses HTTP
  simulées (en-têtes, clé d'idempotence, classement des erreurs), et la file
  complète est testée en local avec une boîte de dépôt. Un envoi réel doit être
  vérifié après configuration du domaine (voir [Netlify](03-NETLIFY.md), § 6).
- **Plateforme Supabase hébergée** : les tests s'exécutent sur PostgreSQL avec
  un substitut des schémas `auth` et `storage` ; les Edge Functions sont
  vérifiées par leurs modules partagés et via la pile locale, pas sur
  l'infrastructure Supabase.
- **Navigateurs autres que Chromium** (Safari iOS, Firefox) : non automatisés.
  Le scanner utilise l'API native de lecture de codes-barres quand elle existe,
  sinon un décodeur JavaScript : à essayer sur les téléphones des agents avant
  le soir du gala.
- **Accessibilité** : conçue pour WCAG 2.2 AA (contrastes, focus, libellés,
  navigation au clavier, plan de salle accessible), mais sans audit outillé
  automatisé ni test avec lecteur d'écran.
