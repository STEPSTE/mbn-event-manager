# Manuel du contrôle des entrées

À l'intention des agents d'accueil, le soir du gala. Le contrôle se fait avec un
smartphone (ou une tablette, un ordinateur avec webcam) connecté à Internet.

## 1. Préparation (la veille)

- Le responsable crée votre compte (*Utilisateurs*, rôle **Agent d'accueil**).
  Vous recevez un e-mail pour choisir votre mot de passe.
- Connectez-vous une première fois pour vérifier l'accès : `https://<site>/admin`.
- Testez la caméra : le navigateur demande l'autorisation au premier scan,
  acceptez-la.
- Le soir même : batterie chargée (ou batterie externe), réseau mobile ou Wi-Fi
  vérifié à l'entrée, luminosité de l'écran au maximum.

## 2. Ouvrir l'écran de contrôle

1. Connectez-vous : l'écran **Contrôle des entrées** s'ouvre directement.
2. **Salle contrôlée** : choisissez votre salle (ou « Toutes les salles ») ; le
   compteur et la recherche se limitent alors à cette salle.
3. **Nom du poste** (facultatif) : par exemple « Entrée principale — téléphone
   2 ». Il est enregistré avec chaque passage.
4. Le bouton **Son activé / Son coupé** règle le signal sonore. Le téléphone
   vibre aussi à chaque résultat, si l'appareil le permet.

En haut de l'écran : nombre de présents sur le nombre de participants attendus,
et barre de progression.

## 3. Scanner un billet

1. Onglet **Scanner**, puis **Démarrer la caméra**.
2. Présentez le QR code du billet (téléphone du participant ou PDF imprimé)
   devant la caméra, à 15–25 cm.
3. Le résultat s'affiche en plein écran ; lisez-le avant de laisser passer.

Si la caméra ne fonctionne pas :

- le plus simple est l'onglet **Rechercher** (§ 5), avec le nom ou la référence
  de réservation `GALA-XXXXXX` imprimée sur le billet ;
- le champ *Code du billet* accepte aussi le contenu du QR code ou l'adresse
  « Billet en ligne » imprimée sur le PDF (collée ou saisie), puis **Vérifier**.

## 4. Lire le résultat

| Écran | Signal | Que faire |
| --- | --- | --- |
| **VERT — Entrée validée** | bip court | Laissez entrer. Indiquez la **salle, la table et le siège** affichés. L'écran revient seul au scanner après 6 secondes, ou touchez **Contrôle suivant**. |
| **ORANGE — Billet déjà utilisé** | deux bips | Le billet a déjà servi : l'écran indique l'heure du premier passage et l'agent qui l'a enregistré. Ne laissez pas entrer sans vérifier l'identité ; en cas de doute, appelez le responsable. |
| **ROUGE — Billet invalide** | bip grave | Billet révoqué. Si le message indique « remplacé par une version plus récente », le participant a reçu un nouveau billet (changement de place) : demandez-lui le dernier e-mail reçu. |
| **ROUGE — Billet annulé** | bip grave | Réservation annulée ou remboursée : orientez vers le responsable. |
| **ROUGE — Réservation non confirmée** | bip grave | Paiement non validé : orientez vers le responsable billetterie ou financier. |
| **ROUGE — Billet inconnu** | bip grave | QR code qui n'appartient pas à l'événement (autre événement, capture modifiée…) : essayez la recherche par nom (§ 5). |

Un même billet présenté **simultanément** à deux entrées n'est validé qu'**une
seule fois** : le second poste affiche « Billet déjà utilisé ».

## 5. Participant sans billet lisible

Onglet **Rechercher** : tapez au moins 2 caractères du nom, du prénom ou la
référence de réservation (`GALA-XXXXXX`).

- Vérifiez l'identité (pièce d'identité, carte étudiante).
- **Valider l'entrée** n'est possible que pour une réservation **confirmée**
  avec un billet actif. Sinon, le motif s'affiche (« Réservation non
  confirmée », « Aucun billet actif »).
- « Déjà entré(e) à 20 h 14 » signale un passage déjà enregistré.

## 6. Annuler une entrée enregistrée par erreur

Dans **Dernières entrées**, un responsable disposant de la permission
correspondante (par défaut, le super administrateur) peut **annuler l'entrée**
en indiquant un motif. Le participant peut alors être contrôlé à nouveau. Les
agents d'accueil ne peuvent pas annuler une entrée : appelez un responsable.

## 7. Incidents

| Situation | Conduite à tenir |
| --- | --- |
| Pas de réseau | Le contrôle nécessite une connexion (la validation est faite par le serveur pour éviter toute double entrée). Basculez sur un autre réseau (4G/5G, partage de connexion) ; en dernier recours, notez nom et référence sur papier et saisissez-les dès le retour du réseau via la recherche. |
| Caméra refusée | Paramètres du navigateur › Autorisations du site › Caméra : autoriser, puis recharger la page. |
| QR code illisible (écran fissuré, luminosité) | Demandez d'augmenter la luminosité, sinon saisissez le code ou recherchez le nom. |
| Participant à la mauvaise entrée | L'écran vert indique sa salle : orientez-le. |
| Déconnexion inattendue | Reconnectez-vous : la salle choisie et le nom du poste sont conservés pendant la session du navigateur. |

## 8. Bonnes pratiques

- Ne quittez pas votre poste connecté sans surveillance ; déconnectez-vous à la
  fin de la soirée.
- Ne photographiez pas les écrans de résultat : ils contiennent des données
  personnelles.
- Les entrées s'affichent en temps réel sur le tableau de bord des
  responsables : inutile de leur remonter les chiffres.
