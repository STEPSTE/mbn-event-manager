# Décisions techniques, hypothèses et limitations

Ce document liste les choix ayant un impact métier, les valeurs par défaut
retenues faute d'information (toutes **modifiables par l'administration**) et
les limites connues de la version livrée.

## 1. Décisions techniques

| Décision | Raison | Conséquence |
| --- | --- | --- |
| La logique critique (placement, paiements, billets, entrées, droits) s'exécute **dans PostgreSQL**, dans des fonctions qui vérifient les permissions | atomicité : une réservation et ses sièges sont enregistrés dans la même transaction, avec un verrou par événement | la surréservation est impossible, même sous forte concurrence (200 tentatives parallèles testées pour 160 places) |
| RLS en **lecture seule**, aucune écriture directe depuis le navigateur | réduire la surface d'attaque | toute modification passe par une fonction contrôlée et journalisée |
| Participants **sans compte** : suivi par référence + jeton secret | simplicité pour les étudiants, pas de mot de passe à gérer | un lien perdu se redemande par e-mail (« Lien de suivi ») ; le jeton n'est jamais lisible, même par l'équipe |
| Places **attribuées dès la réservation** et bloquées pendant le délai de paiement | garantir la place annoncée et la règle « jamais au-delà de 160 » | le siège n'est communiqué qu'après confirmation ; les places non payées sont libérées à l'échéance |
| Le participant ne choisit **jamais** son siège | exigence du cahier des charges | aucun champ de siège dans le formulaire ni dans l'API publique (vérifié par les tests) |
| Un couple n'est **jamais séparé** automatiquement | exigence du cahier des charges | sans paire de sièges voisins, le pass couple est indisponible et la liste d'attente est proposée |
| Paiements **validés manuellement** | Wero, PayPal, virement et espèces sont reçus hors de l'application | un justificatif ne confirme jamais seul une réservation ; validation, refus et remboursement sont tracés |
| Catégorie Administration **vérifiée** par un gestionnaire | éviter le tarif ou la priorité usurpés | une réservation Administration payée n'est confirmée qu'après vérification de l'appartenance |
| QR code = **jeton aléatoire opaque** (`MBNT1.<jeton>`) | aucune donnée personnelle lisible dans le QR ; révocation possible | un changement de place émet une nouvelle version du billet et invalide l'ancienne |
| E-mails via une **file en base** avec reprise | ne perdre aucun message, ne jamais l'envoyer deux fois | un échec d'envoi n'annule jamais une opération |
| Fonctions serveur limitées à 3 Edge Functions | seules les opérations exigeant un secret (Resend), un fichier ou l'API Auth y sont | la clé Resend et la clé `service_role` ne quittent pas Supabase |
| CSP stricte (`script-src 'self'`) | limiter l'impact d'une éventuelle injection | un domaine Supabase personnalisé doit être ajouté à `connect-src` |
| Données de démonstration **séparées** (`seed.sql`, événement marqué « démonstration », bandeau visible) | ne jamais confondre démonstration et production | `seed.sql` ne doit jamais être chargé en production |
| Aucun compte administrateur pré-créé | aucun mot de passe dans le code | premier super administrateur initialisé une seule fois (voir [Supabase](02-SUPABASE.md), § 8) |

### Paiement sur place et profils par QR code (décembre 2026)

- **Rien n'est payé en ligne.** Le participant choisit un mode de paiement ; un
  encadreur passe avec la liste des inscrits non payés (*Encaissement sur
  place*, filtrable par classe / mode, export PDF/Excel/CSV), encaisse devant
  lui puis clique **Encaissé** : la réservation est confirmée, les billets et
  l'e-mail E3 partent immédiatement. **Absent** note le passage sans paiement.
- Les coordonnées (IBAN, numéro Wero, adresse PayPal) ne sont **plus exposées
  publiquement** (page, suivi, e-mails) : l'équipe les communique sur place.
- Le dépôt de justificatif côté participant est retiré de l'interface (l'API
  reste en place pour l'historique).
- **Profil par QR code** : `/reserver?profil=etudiant` et
  `/reserver?profil=administration` (QR imprimables dans *QR codes
  d'inscription*). Le profil n'est plus demandé ; sans QR, un choix de profil
  de secours s'affiche. Le profil « Administration » reste vérifié par un
  gestionnaire et la catégorie est revalidée côté serveur.

## 2. Hypothèses et valeurs par défaut à valider

Aucune de ces valeurs n'a été fournie par le cahier des charges. Elles sont
**configurables** sans modifier le code.

| Sujet | Valeur par défaut | Où la modifier |
| --- | --- | --- |
| Date, horaires, lieu, adresse | **18 décembre 2026**, au **38 avenue de Lingenfeld, 77200 Torcy** (lieu enregistré) ; **heures de début, d'ouverture des portes et de fin à confirmer** | *Paramètres › Événement* |
| Coordonnées Wero, PayPal, virement, espèces | **non renseignées** ; jamais affichées au public, seulement à l'équipe sur l'écran *Encaissement* | *Paramètres › Paiement* |
| Plans des salles | **provisoires** : S204 = 10 tables rondes de 10 ; S205 et S203 = 5 tables rondes de 6 | *Salles › Éditer le plan* |
| Durée de blocage d'une réservation non payée | **aucune expiration automatique** : la place reste bloquée jusqu'au passage de l'encadreur (ou annulation) ; un délai en heures reste possible | *Paramètres › Réservations* |
| Quotas prioritaires Administration | 20 places en S204, 6 en S205, 6 en S203 (20 % de la capacité), à l'avant de chaque salle | *Salles* (quota par salle) |
| Libération des places prioritaires non utilisées | non programmée | *Paramètres › Placement* |
| Réservations actives par adresse e-mail | 2 | *Paramètres › Réservations* |
| Second participant d'un pass couple | peut être un(e) **invité(e) extérieur(e)** au réseau MBN | catégorie « Invité(e) extérieur(e) » |
| Liste d'attente | activée, servie automatiquement | *Paramètres › Réservations* |
| Rappel de paiement / rappel de l'événement / remerciement | 24 h avant l'échéance / 48 h avant / 24 h après | *Paramètres › Automatisations* |
| Conservation des données personnelles | 365 jours après l'événement, puis anonymisation automatique | *Paramètres › Réservations* |
| Anti-abus de la réservation publique | champ piège ; envoi refusé en moins de 3 s ; au plus 6 réservations par IP en 10 min, 30 par IP et par jour, 6 par e-mail et par heure | dans le code SQL (`create_booking`) |
| Fuseau horaire et devise | Europe/Paris, euro | *Paramètres › Événement* (fuseau) |
| Prix | 5 € / 8 € / 5 € / 10 €, figés à la réservation | *Paramètres › Tarifs* |

## 3. Limitations connues

1. **Pas de paiement en ligne intégré** : volontaire, les quatre moyens étant
   validés manuellement. Il n'y a pas de rapprochement bancaire automatique.
2. **Contrôle des entrées sans mode hors ligne** : chaque scan est validé par
   le serveur, ce qui garantit qu'un billet n'entre qu'une fois, même avec
   plusieurs postes. En cas de coupure réseau, il faut basculer sur une autre
   connexion (procédure dans le [manuel de contrôle](06-MANUEL-CONTROLE-ENTREES.md)).
3. **Envoi réel des e-mails et Supabase hébergé non testés dans
   l'environnement de développement** : sans compte Resend ni projet Supabase,
   les tests utilisent PostgreSQL avec un substitut des schémas `auth` et
   `storage`, et une boîte de dépôt locale. Un essai complet est prévu après
   déploiement ([Netlify](03-NETLIFY.md), § 6).
4. **Navigateurs** : tests automatisés sur Chromium (ordinateur et mobile
   émulé). Safari iOS et Firefox ne sont pas automatisés ; le scanner bascule
   sur un décodeur JavaScript quand l'API native n'existe pas. À essayer sur les
   téléphones des agents avant le gala.
5. **Accessibilité** : conçue pour WCAG 2.2 AA (contrastes, focus
   visible, libellés, navigation au clavier, plan de salle accessible), sans
   audit outillé ni test avec lecteur d'écran.
6. **Multi-événements** : le modèle de données et le back-office gèrent
   plusieurs événements (sélecteur dans l'en-tête), mais il n'existe pas encore
   d'écran pour **créer ou dupliquer** un événement. Une nouvelle édition se
   crée aujourd'hui en SQL, sur le modèle de la migration
   `20261209001300_reference_data.sql`.
7. **Plans de salle** : l'éditeur reproduit la disposition (tables, rangées,
   éléments) sur une grille. Il ne permet pas d'importer un plan d'architecte en
   image de fond.
8. **Taille du code chargé** : environ 780 Ko (233 Ko compressés) pour le
   premier chargement. Les modules lourds (PDF, Excel, scanner) ne sont chargés
   qu'à la demande.
9. **Comptes du personnel** : authentification par e-mail et mot de passe,
   sans double authentification. Supabase propose la MFA (TOTP), qui pourra être
   activée dans une version ultérieure.
10. **Tests de bout en bout et Playwright** : dans l'environnement de
    développement utilisé, la version du navigateur fournie différait de celle
    attendue par Playwright ; la variable `PW_CHROMIUM_PATH` permet d'indiquer
    le binaire. Sur un poste standard, `npx playwright install chromium` suffit.
