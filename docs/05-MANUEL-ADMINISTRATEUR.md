# Manuel utilisateur — Administration

Ce manuel s'adresse à l'équipe qui gère la billetterie. Le back-office est
accessible sur `/admin`. Chaque personne voit uniquement les menus que son rôle
autorise, et le serveur refuse toute action non autorisée, même tentée
autrement que par l'interface.

## 1. Rôles

| Rôle | Ce qu'il peut faire |
| --- | --- |
| **Super administrateur** | tout, y compris utilisateurs, permissions, paramètres, données personnelles, journal, modèles d'e-mails, annulation d'une entrée |
| **Gestionnaire de billetterie** | réservations (création, modification, annulation), participants, billets, placement, communications, rapports non financiers, contrôle des entrées ; consulte les paiements sans pouvoir les valider |
| **Responsable financier** | validation, refus et remboursement des paiements, rapports financiers ; consulte réservations et participants |
| **Responsable placement** | plans de placement, déplacements, salles et éditeur de plans, rapports non financiers |
| **Agent d'accueil** | contrôle des entrées uniquement |
| **Observateur** | tableau de bord en lecture, sans chiffre d'affaires ni liste nominative |

La matrice détaillée (23 permissions) est modifiable par le super administrateur
dans *Utilisateurs › Permissions par rôle*. La validation des paiements est
volontairement séparée de la gestion des réservations.

## 2. Avant l'ouverture des réservations

L'événement est créé en **brouillon** : il n'est pas visible et aucune
réservation n'est acceptée tant qu'il n'est pas publié.

1. *Paramètres › Événement* : nom, date, horaires (début, ouverture des portes,
   fin), lieu, adresse, code vestimentaire, conditions d'accès, contact, fuseau.
2. *Paramètres › Paiement* : coordonnées réelles de chaque moyen (Wero, PayPal,
   virement, espèces) et instructions ; désactivez les moyens non proposés. Les
   coordonnées ne sont visibles que par l'équipe (écran *Encaissement*).
3. *Paramètres › Réservations* : ouverture et clôture des ventes, **durée de
   blocage** des places non payées (vide par défaut = pas d'expiration
   automatique, la place attend le passage de l'encadreur), nombre maximal de
   réservations actives par adresse e-mail (2 par défaut), liste d'attente,
   conditions de participation, durée de conservation des données.
4. *Paramètres › Placement* : stratégie de remplissage, date de libération des
   places prioritaires de l'administration.
5. *Paramètres › Tarifs* : prix et disponibilité des pass. Un changement de prix
   ne modifie pas les réservations déjà enregistrées ; il est tracé au journal.
6. *Paramètres › Mentions légales* et *FAQ*.
7. *Salles* : capacité, ordre de remplissage, **quota administration** par
   salle ; puis *Éditer le plan* pour reproduire la disposition réelle (voir § 9).
8. *Utilisateurs* : invitez l'équipe et attribuez les rôles.
   *QR codes d'inscription* : imprimez le QR « Étudiants » et le QR
   « Administration » ; chacun ouvre le formulaire avec le bon profil.
9. *Paramètres › Événement* : passez le statut à **Publié**.

## 3. Tableau de bord

Indicateurs en temps réel : réservations actives, participants confirmés,
remplissage par salle, montant encaissé, présents le soir de l'événement.

Les **actions à traiter** sont mises en avant : paiements déclarés à vérifier,
appartenances à l'administration à confirmer, réservations nécessitant une
intervention, e-mails en échec. Un clic ouvre la liste filtrée correspondante.

Graphiques : réservations et encaissements par jour, pass vendus, moyens de
paiement, catégories, arrivées le soir de l'événement.

## 4. Réservations

### Liste

Recherche (référence, nom, e-mail, téléphone) et filtres (statut, paiement,
catégorie, pass, moyen, salle, vérification). Les filtres sont conservés dans
l'URL : une vue filtrée peut être partagée avec un collègue.

Actions groupées sur la sélection : *Relancer le paiement*, *Renvoyer les
billets*, *Valider la catégorie*, *Annuler*.

### Créer une réservation

*Nouvelle réservation* sert aux inscriptions sur place ou par téléphone. Le
placement reste **automatique**, comme pour le public. La catégorie « Invité(e)
extérieur(e) » n'est disponible que pour le second participant d'un pass couple.

### Fiche réservation

- participants, pass, montant, échéance, placement (après confirmation) ;
- **paiements** : enregistrer un paiement (montant, moyen, référence),
  valider ou refuser un paiement déclaré, rembourser (motif obligatoire) ;
- **appartenance à l'administration** : confirmer ou refuser ;
- *Prolonger l'échéance* d'une réservation non payée ;
- *Émettre les billets*, *Renvoyer les billets*, *Billets PDF* ;
- *Annuler* (motif obligatoire ; les places sont libérées et la liste d'attente
  servie automatiquement), *Réactiver* une réservation annulée ;
- notes internes, historique complet, e-mails envoyés et leur statut.

### Cycle de vie

| Statut | Signification |
| --- | --- |
| En attente de paiement | places bloquées jusqu'à l'échéance |
| Paiement en vérification | paiement déclaré ou justificatif reçu ; la réservation n'expire pas |
| Confirmée | paiement validé et, pour l'administration, appartenance vérifiée ; billets émis |
| Liste d'attente | salle complète (ou aucune paire de sièges voisins pour un couple) |
| Annulée / Expirée | places libérées |

## 5. Paiements

### Encaissement sur place (procédure normale)

Rien n'est payé en ligne : le participant a seulement choisi un mode.

1. *Encaissement sur place* : liste des inscrits non payés, avec le montant dû
   et le mode choisi. Filtrez par classe / service ou par mode ; exportez la
   liste en PDF pour le passage dans les classes.
2. Devant le participant, encaissez (espèces en main, ou virement / Wero /
   PayPal constaté). Les coordonnées à donner sont dans le volet *Coordonnées
   à communiquer sur place*.
3. **Encaissé** : vérifiez le montant et le moyen réellement utilisé puis
   validez. La réservation est confirmée, les billets et l'e-mail 3 partent.
4. **Absent** : la réservation reste en attente ; le passage est noté dans la
   fiche (« Absent le … » s'affiche dans la liste).

### Paiements déclarés (historique)

Aucun paiement n'est validé automatiquement : un justificatif ou une référence
déclarée place seulement le paiement « à vérifier ».

1. *Paiements*, filtre **À vérifier**.
2. Contrôlez la réception réelle (relevé bancaire, Wero, PayPal, caisse). Le
   justificatif s'ouvre par un lien temporaire sécurisé.
3. **Valider** : la réservation est confirmée, les billets sont générés et
   envoyés (e-mail 3) ; votre nom et l'heure sont enregistrés.
4. **Refuser** : indiquez un motif clair ; le participant reçoit l'e-mail 4 et
   peut corriger depuis son lien de suivi.

Un paiement partiel est accepté ; un montant supérieur au reste dû est refusé.

**Espèces** : enregistrez le paiement depuis la fiche (*Enregistrer un
paiement*, moyen « Espèces ») au moment de la remise.

## 6. Participants et billets

**Plan de salle du participant** : dès que la réservation est confirmée et les
places attribuées, le suivi personnel et chaque billet affichent le plan de la
salle avec la place du participant **en rouge** (nom, table, numéro de place)
et sa table entourée d'orange. Les autres sièges restent neutres : aucun nom ni
aucune information sur les autres participants n'est montré. Si un placement
change, le plan suit automatiquement.


- *Participants* : liste nominative, filtres par catégorie, salle, placement,
  statut ; export depuis *Rapports*.
- *Billets* : billets actifs, révoqués, annulés et confirmés sans billet.
  **Révoquer** invalide immédiatement un QR code (billet perdu ou compromis) ;
  émettez-en ensuite un nouveau depuis la fiche réservation.

Chaque billet comporte un QR code opaque : un identifiant aléatoire, sans
aucune donnée personnelle.

## 7. Placement

Les participants ne choisissent jamais leur siège : le moteur attribue les places
à la réservation (zone prioritaire à l'avant pour l'administration, répartition
entre les salles, couples sur deux sièges voisins), sans jamais dépasser la
capacité.

*Placement* affiche le plan de chaque salle. Code couleur (avec légende) :
libre, libre prioritaire administration, libre réservée étudiants, réservée
(hors attribution), provisoire (paiement en attente), confirmée, présent,
bloquée, désactivée ; le pictogramme ♿ signale une place accessible. Cliquez sur
un siège (ou utilisez le clavier) pour :

- **Placer** un participant sans place ;
- **Déplacer** un participant, ou **Déplacer le couple** sur deux sièges voisins ;
- **Échanger** avec un autre siège ;
- **Libérer la place** ;
- modifier l'**état, la zone et l'accessibilité** (bloquer, réserver à
  l'administration, marquer PMR).

Garde-fous : impossible de séparer un couple, d'attribuer un siège occupé ou de
bloquer une place occupée. Un placement manuel est **verrouillé** : la
réorganisation automatique ne le modifie plus.

Si le participant a déjà un billet, le déplacement **révoque l'ancien billet**,
en émet un nouveau (nouveau QR) et envoie l'e-mail 6.

**Réorganisation intelligente** : *Réorganiser* calcule d'abord un **aperçu**
des déplacements proposés, sans rien modifier. *Appliquer* l'exécute, et est
refusé si le plan a changé entre-temps. Les participants ayant un billet ne sont
jamais déplacés silencieusement.

**Contrôle de cohérence** : liste les anomalies (participant confirmé sans
place, couple sur des sièges non voisins, place sur un siège bloqué, siège du
billet différent du placement actuel).

*Imprimer* / *PDF (plan + liste)* : plan de salle et liste nominative.

## 8. Liste d'attente

Quand une salle est complète, ou qu'il ne reste aucune paire de sièges voisins
pour un couple, le participant peut s'inscrire en liste d'attente. Dès qu'une
place convenable se libère (annulation, expiration), la réservation est servie
automatiquement et le participant prévenu par e-mail. Ce service automatique se
désactive dans *Paramètres › Réservations*.

## 9. Salles et éditeur de plans

*Salles* : capacité, ordre de remplissage, quota administration, modèle de
départ (tables rondes ou rangées). Le modèle ne peut plus être régénéré dès
qu'une place est occupée.

*Éditer le plan* :

- ajouter des tables (ronde, rectangulaire, rangée, chaise) et des éléments
  (scène, entrée, bar, piste, obstacle, texte) ;
- déplacer à la souris ou au clavier (flèches, Maj pour un pas plus grand),
  pivoter (R), supprimer (Suppr), annuler et rétablir (Ctrl+Z, Ctrl+Y) ;
- panneau des propriétés : libellé (lettres majuscules et chiffres), nombre de
  places, état de chaque siège, accessibilité ;
- l'enregistrement est **refusé** si la capacité de la salle est dépassée, si
  deux tables portent le même libellé, ou si une table dont un siège figure sur
  un billet émis est renommée ;
- chaque enregistrement crée une **version** ; cochez « Plan conforme à la
  salle réelle » une fois vérifié sur place (les plans livrés sont
  **provisoires**) ;
- export PDF du plan.

## 10. Communications

- **Envoyer** : modèle ou message libre, destinataires filtrés, estimation du
  nombre de destinataires avant envoi.
- **Modèles** : modification des 15 modèles, avec variables, blocs et aperçu.
- **File d'envoi** : statut de chaque e-mail, relance des échecs, *Traiter la
  file maintenant*.

Détails : [guide des e-mails](04-EMAILS.md).

## 11. Rapports et exports

*Rapports* : liste générale, étudiants, administration, par établissement,
par salle, par table, plan de placement, présences, absents, paiements validés,
paiements en attente, rapport financier, rapport final. Aperçu à l'écran puis export **CSV**,
**Excel** ou **PDF**. Les rapports financiers exigent la permission
correspondante.

Les exports contiennent des données personnelles : stockez-les dans un espace
sécurisé et supprimez-les après usage.

## 12. Utilisateurs

- **Inviter** : e-mail, nom, rôles ; la personne reçoit un lien pour choisir
  son mot de passe (12 caractères au moins).
- Modifier les rôles, **désactiver** un compte (accès coupé immédiatement),
  envoyer un lien de réinitialisation du mot de passe.
- Impossible de retirer le dernier super administrateur ou de se désactiver
  soi-même.

## 13. Journal

Toutes les opérations sensibles sont tracées : auteur, date, détails. Recherche
et filtre par domaine (réservations, paiements, placement, utilisateurs…).

## 14. Données personnelles (RGPD)

- **Droit d'accès** : saisissez l'adresse e-mail pour télécharger toutes les
  données qui s'y rattachent (JSON).
- **Droit à l'effacement** : recherchez la réservation, puis *Anonymiser* avec
  le fondement de la demande. Les données personnelles sont effacées et les
  justificatifs supprimés ; les montants restent, pour la comptabilité. Une
  réservation active doit d'abord être annulée.
- **Conservation** : les réservations sont anonymisées automatiquement à
  l'issue de la durée de conservation qui suit l'événement (365 jours par
  défaut, *Paramètres › Réservations*).

## 15. Mon compte

Nom affiché et changement de mot de passe. Déconnectez-vous sur les postes
partagés.
