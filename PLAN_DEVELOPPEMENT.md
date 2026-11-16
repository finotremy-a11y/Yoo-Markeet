# Plan détaillé de développement — YooMarkeet / Yoo-Drive

## 1. Objet et règles de pilotage

Ce document organise la réalisation de la plateforme à partir des cahiers des charges de travail :

- compte utilisateur ;
- compte vendeur Yoo-Drive ;
- administrateur de groupe ;
- administrateur de la plateforme.

**État courant : bloc 0 clôturé et approuvé ; bloc 1 et le plan complet approuvés par le client.** Maxime Marty est désigné administrateur global et responsable des validations métier, de la recette, de la sécurité et des données personnelles. La matrice des données, ses durées de conservation et ses exceptions sont validées. Les validations juridiques et comptables sont explicitement reportées à la toute fin du projet, juste avant la livraison et la mise en production. Aucun compte administrateur partagé ni remplaçant n’est prévu à ce stade. Le cadrage et les autorisations préalables sont approuvés ; le développement n’est pas commencé dans le cadre de cette mise à jour documentaire.

Le projet doit être réalisé **bloc par bloc et dans l’ordre**. Un bloc n’est terminé que lorsque ses livrables, critères d’acceptation, tests et documentation sont vérifiés. **Aucun bloc suivant ne commence avant la clôture explicite du bloc en cours.** Une dépendance ou une décision en attente bloque les seuls éléments concernés ; elle ne doit pas être remplacée silencieusement par une supposition.

### Périmètre V1

- La V1 est un pilote de validation avec **une seule boutique en activité**.
- Pour une commande individuelle, l’acheteur choisit au panier une modalité et un point de remise (retrait ou livraison) préalablement configurés par la boutique. La commande est ensuite soumise à la boutique ; après validation de celle-ci, l’heure et les modalités finales sont confirmées au client.
- Pour une commande de groupe, les commandes et paniers restent individuels, mais la boutique livre toutes les commandes du groupe à **un seul lieu commun**.
- Chaque personne paie son propre panier **hors site**. La V1 n’effectue ni paiement en ligne ni encaissement pour le compte d’une association.
- La boutique suit manuellement le règlement de chaque commande et peut le marquer « en attente » ou « payé » ; cette indication ne signifie pas que YooMarkeet traite le paiement.
- La V1 comprend les fonctionnalités décrites dans les quatre cahiers Markdown : compte utilisateur, vendeur, administration de groupe et administration plateforme, y compris B2B/facturation, messagerie, actualités et administration. Les propositions marquées « à étudier » sont incluses si elles sont nécessaires à ces parcours ; les options additionnelles non nécessaires suivent les arbitrages validés du registre métier ci-dessous. Seuls les paiements en ligne, les abonnements et l’espace fournisseur sont exclus à ce stade, conformément au cadrage client.
- Les paiements en ligne, abonnements et espace fournisseur sont des évolutions potentielles après que le client aura testé et validé la V1 ; ils ne font pas partie de cette première livraison.
- L’architecture doit toutefois éviter de bloquer ces évolutions. Le fait de n’exploiter qu’une boutique en V1 ne supprime pas les règles d’isolation multi-tenant imposées par les consignes du dépôt.
- Un seul administrateur global exerce les droits plateforme en V1 ; son compte exige une MFA. La stratégie prévue utilise une passkey, des codes de récupération à usage unique et une récupération d’accès manuelle fortement contrôlée, sans réinitialisation par e-mail seule.
- Les accès vendeurs sont nominatifs : un responsable principal peut inviter des collaborateurs avec des profils de droits limités, détaillés dans la matrice d’autorisations du bloc 1.

### Règles à respecter pendant chaque bloc

1. Reconfirmer le périmètre et les décisions client propres au bloc.
2. Examiner le schéma, les modèles, les routes et les conventions déjà en place avant de proposer des changements.
3. Pour toute évolution d’architecture ou de données, présenter la proposition et attendre sa validation avant d’écrire le code concerné.
4. Implémenter uniquement le bloc autorisé, par étapes cohérentes : données et modèles, logique métier, contrôleurs/policies, interface, tests et documentation.
5. Pour chaque bloc, évaluer les menaces et les données sensibles concernées, vérifier les autorisations et l’isolation, puis tester les scénarios d’abus et les régressions pertinents avant de le déclarer terminé.
6. Faire valider la clôture du bloc avant de passer au suivant.

## 2. Contexte technique connu

Le dépôt est actuellement un socle Rails centré sur l’authentification : utilisateurs, sessions, connexion, réinitialisation de mot de passe et tests associés. Le schéma métier ne contient à ce jour que `users` et `sessions`. Les fonctionnalités e-commerce et les rôles décrits dans les cahiers ne sont pas encore implémentés.

État de sécurité observé dans le socle actuel : le contrôleur global inclut l’authentification, les endpoints de connexion et de réinitialisation sont limités en débit, mais les vérifications Pundit globales et l’isolation `acts_as_tenant` des données métier ne sont pas encore mises en place. La politique CSP visible dans l’initializer est commentée. Ce sont des éléments à traiter dans les blocs concernés, pas des contrôles déjà garantis par le projet.

Stack déclarée dans le projet :

- Ruby 4.0.9, Rails 8.1.4.1, PostgreSQL ;
- authentification Rails native et `bcrypt` ;
- `acts_as_tenant` pour l’isolation multi-tenant, Pundit pour les autorisations ;
- Pagy, AASM, money-rails, Active Storage avec `image_processing` ;
- Propshaft, Importmap, Turbo, Stimulus, Tailwind CSS et ViewComponent ;
- Solid Queue, Solid Cache et Solid Cable ;
- pas de Redis, Sidekiq, Devise, React, Vue, Webpack ou paiement Stripe dans le périmètre actuel.

Les versions effectives des dépendances sont celles du `Gemfile.lock`. Avant toute intervention touchant les données, consulter `db/schema.rb` et les annotations des modèles disponibles.

## 3. Séquence des blocs

| Ordre | Bloc | Résultat principal | Dépend de |
|---:|---|---|---|
| 0 | Architecture — cadrage des exigences et décisions | Exigences V1 et décisions métier arrêtées pour toute la V1 | — |
| 1 | Architecture fonctionnelle et technique | Architecture validée avant tout développement | Bloc 0 |
| 2 | Socle applicatif et conventions transverses | Configuration, qualité et fondations prêtes | Bloc 1 |
| 3 | Identité, comptes et habilitations | Comptes et rôles sûrs, sans chevauchement de privilèges | Bloc 2 |
| 4 | Demandes d’ouverture et cycle de vie vendeur | Décisions de la plateforme et activation vendeur | Bloc 3 |
| 5 | Boutiques, catalogue et découverte | Boutiques et produits consultables et administrables | Bloc 4 |
| 6 | Prix, disponibilités et stocks | Prix fiables et stock protégé contre les ventes excédentaires | Bloc 5 |
| 7 | Commandes particulières et parcours acheteur | Commandes individuelles créées, suivies et historisées | Blocs 3, 5 et 6 |
| 8 | Retrait, livraison et planification | Options de remise définies et coordonnées | Blocs 5 à 7 |
| 9 | Professionnels, commandes B2B et documents | Clients professionnels et facturation à partir des livraisons | Blocs 5 à 8 |
| 10 | Groupes, membres et administration de groupe | Adhésions, droits, informations et traçabilité du groupe | Blocs 3, 4 et 8 |
| 11 | Offres hebdomadaires et commandes de groupe | Annonces et commandes individuelles liées au groupe | Blocs 6, 7 et 10 |
| 12 | Messagerie, actualités et notifications | Communications contextualisées et préférences respectées | Blocs 3, 4, 7 et 10 |
| 13 | Espaces et opérations d’administration | Pilotage des comptes, boutiques et activités autorisées | Blocs 4 à 12 |
| 14 | Indicateurs, exports et finitions métier | Suivi opérationnel et fonctions complémentaires retenues | Blocs métier concernés |
| 15 | Durcissement, recette et préparation de livraison | Vérifications globales, exploitation et documentation | Tous les blocs retenus |

Les blocs 0 et 1 forment ensemble la **phase de préparation**, avant tout développement applicatif. Le bloc 0 arrête les décisions métier pour l’ensemble de la V1 ; le bloc 1 transforme ce cadre en architecture fonctionnelle et technique détaillée. Le client a clôturé et approuvé le bloc 0, approuvé le bloc 1 et validé le plan complet : les conditions préalables au développement sont satisfaites. Ensuite, les comptes et autorisations précèdent les espaces par rôle ; les commandes s’appuient sur un catalogue et un stock définis ; les groupes et leurs offres réutilisent les règles de commande existantes. Toute modification d’ordre doit être expliquée et validée avant de la suivre.

---

## Bloc 0 — Architecture : cadrage des exigences et décisions

**Statut : clôturé et approuvé explicitement par le client.**

### Objectif

Préparer la conception en transformant les quatre cahiers en exigences structurées. Le cadrage et les arbitrages métier sont validés ; les points juridiques et comptables restent des contrôles finaux avant la livraison et la mise en production.

### Travaux

- Confirmer les profils : utilisateur/acheteur, vendeur, administrateur de groupe et administrateur YooMarkeet.
- Confirmer que le vendeur reste également acheteur et que ses commandes personnelles sont séparées des commandes reçues par sa boutique.
- Cadrer la V1 autour d’une seule boutique active et des parcours d’achat/livraison individuels et groupés décrits plus haut.
- Confirmer que l’acheteur choisit au panier un point de remise dans la liste configurée par la boutique.
- Confirmer qu’après validation de la commande par la boutique, l’heure et les modalités finales sont communiquées au client et enregistrées avec la commande ; le détail du workflow sera conçu aux blocs 1, 7 et 8.
- Confirmer que les commandes de groupe sont des commandes individuelles regroupées pour une livraison à une destination commune, sans panier ni paiement collectif.
- Inclure le formulaire de demande d’ouverture de boutique, soumis à la décision de l’administrateur général ; prévoir le motif de refus, la demande de compléments et la possibilité pour le demandeur de corriger son dossier et de le soumettre à nouveau.
- Inclure l’adhésion à un groupe par lien d’invitation nominatif, à usage unique et valable 24 heures, envoyé par l’administrateur du groupe.
- Réserver le stock à la création/soumission de la commande ; conserver la réservation jusqu’à la réponse favorable ou défavorable de la boutique. Une réponse favorable conserve l’allocation pour la commande ; un refus libère la réservation.
- Suivre le règlement hors site par commande ; la boutique marque manuellement chaque règlement « en attente » ou « payé » et cette action est historisée.
- Pour un changement après confirmation du lieu ou du créneau d’une livraison groupée, notifier les membres ayant une commande concernée : notification dans l’application et e-mail ; SMS seulement si le membre a fourni un numéro vérifié et accepté ce canal.
- Rendre la MFA obligatoire pour chaque compte administrateur plateforme dès la V1 ; utiliser des passkeys, des codes de récupération à usage unique et une procédure de récupération manuelle contrôlée avec révocation des sessions/facteurs.
- Inclure dans la V1 les fonctionnalités décrites dans les quatre cahiers, notamment demande d’ouverture, ventes professionnelles/facturation, messagerie, actualités, communications groupées et administration plateforme ; appliquer les arbitrages validés du registre du plan.
- Exclure de la V1 les paiements en ligne, abonnements et espace fournisseur ; les considérer comme des extensions ultérieures à réévaluer après la phase de test client.
- Appliquer la matrice des données ainsi que les durées et exceptions de conservation validées par le client ; les reprendre à l’identique dans l’architecture et les contrôles d’implémentation.
- Reporter les vérifications juridiques et comptables à la toute fin du projet, juste avant la livraison et la mise en production ; ne pas émettre de facture définitive avant la validation comptable.
- Maxime Marty est désigné comme administrateur global et responsable des validations métier, de la recette, de la sécurité et des données personnelles. Le bloc 0 est clôturé et approuvé ; les validations finales juridique et comptable restent des gates de livraison.

### Décisions de cadrage confirmées

Les éléments ci-dessous consignent les décisions confirmées par le client, y compris les propositions de cadrage qu’il a explicitement validées. Le bloc 0, le bloc 1 et le plan complet sont approuvés. Les contrôles juridiques et comptables seront effectués à la toute fin, juste avant livraison et mise en production.

| Sujet | État | Décision/cadrage retenu | Détail d’exécution |
|---|---|---|---|
| Boutique en V1 | Confirmé | Une seule boutique active ; maintenir l’isolation multi-tenant, avec la boutique comme tenant des données métier qui lui appartiennent. Les comptes, sessions et paramètres plateforme restent globaux. | Établir le schéma tenant, le contexte défini côté serveur, les scopes et policies Pundit au bloc 1 ; couvrir les accès croisés et IDOR par des tests. |
| Vérification des comptes ordinaires | Confirmé | La consultation publique des boutiques et produits est possible sans compte. À l’inscription, un lien personnel de vérification de l’e-mail, à usage unique et valable 24 heures, est envoyé. L’utilisateur peut se connecter avant vérification, mais ne peut pas commander, candidater comme vendeur, devenir administrateur de groupe ni accepter une invitation ; une explication et la possibilité de renvoyer le lien lui sont proposées. Le renvoi est limité à un envoi par minute et cinq envois par compte sur toute période de 24 heures ; ces limites ne révèlent pas si le compte existe. Pendant 30 jours à compter de la création du compte, il peut retrouver son profil minimal et son panier en cours. Le renvoi du lien ne repousse pas cette échéance. Si l’adresse n’est pas vérifiée au terme des 30 jours, le compte et ses données de parcours rattachées (profil non vérifié, panier, invitations/tentatives en attente et jetons de vérification) sont supprimés et les jetons invalidés. Aucun parcours métier n’est créé et aucune promotion n’est envoyée avant vérification et consentement valide. | La vérification confirme l’accès à l’adresse, pas l’identité réelle ; l’administrateur global conserve sa procédure renforcée. Les journaux de sécurité suivent leur durée propre, à valider, et respectent l’exclusion de l’adresse IP. |
| Récupération des comptes ordinaires | Confirmé | Réinitialiser le mot de passe par un lien personnel envoyé à l’adresse e-mail vérifiée, à usage unique et valable 24 heures. La réponse affichée ne révèle pas si un compte existe ; les demandes sont limitées à un envoi par minute et cinq envois par compte sur toute période de 24 heures, sans révéler l’existence du compte. Les sessions existantes sont révoquées après changement du mot de passe. Sans accès à l’adresse, l’utilisateur contacte le support. S’il dispose encore d’une session ouverte, il suit le parcours normal de changement d’adresse. Sinon, le support privilégie un facteur déjà rattaché et vérifié au compte, s’il en existe un. Sans facteur préétabli disponible, la demande est escaladée à une personne ou fonction habilitée, désignée par le client, qui applique une procédure documentée avant production. Les preuves exactes sont définies par le client dans cette procédure et ne sont pas fixées par le présent cadrage. Une nouvelle adresse ou un numéro fourni au moment de la demande, des informations publiques ou une pièce d’identité seule ne suffisent pas par défaut. Le support ne demande jamais le mot de passe. Après vérification, un lien à usage unique valable 24 heures est envoyé à la nouvelle adresse ; après confirmation de celle-ci, la réinitialisation du mot de passe se fait par le parcours habituel. Les autres sessions sont révoquées, l’intervention est journalisée au minimum et une alerte est envoyée à l’ancienne adresse si possible. | Avant production, le client désigne les personnes/fonctions habilitées et le responsable chargé d’approuver les cas sensibles, puis valide la procédure écrite d’escalade, de vérification, de décision et de traçabilité, y compris les preuves acceptables. Limiter la collecte et la conservation des justificatifs ; privilégier la trace de décision plutôt que leur copie sauf politique validée. La procédure renforcée de l’administrateur global reste distincte. |
| Changement d’adresse e-mail des comptes ordinaires | Confirmé | L’utilisateur connecté saisit sa nouvelle adresse et confirme son mot de passe. Un lien personnel à usage unique, valable 24 heures, est envoyé à la nouvelle adresse ; l’ancienne reste celle du compte jusqu’à confirmation. Une alerte est envoyée à l’ancienne adresse à la demande puis à la confirmation ; après confirmation, les autres sessions sont révoquées. Si l’utilisateur n’a plus accès au compte ou à l’ancienne adresse, il contacte le support et suit la procédure de récupération assistée ci-dessus, distincte du parcours de l’administrateur global. | La procédure écrite, les personnes/fonctions habilitées, le responsable d’approbation des cas sensibles et les preuves acceptables sont validés par le client avant production ; aucune preuve précise n’est imposée par le présent cadrage. |
| Fermeture des comptes ordinaires | Confirmé | L’utilisateur demande la fermeture depuis son compte et confirme son mot de passe. Les commandes en cours sont signalées avant confirmation et la fermeture effective est mise en attente jusqu’à leur résolution ; les demandes particulières peuvent être adressées au support. À la fermeture, l’accès est désactivé, toutes les sessions sont révoquées et une confirmation est envoyée par e-mail. Les données sans raison de conservation sont supprimées ou anonymisées ; commandes, factures et justificatifs nécessaires sont conservés selon les durées applicables. La personne perd immédiatement l’accès à ses conversations ; les messages restent visibles aux autres participants avec une mention neutre si son identité est anonymisée. Les fichiers joints suivent la durée de conservation des messages et sont ensuite supprimés, sauf obligation légale ou nécessité documentée de préserver une preuve. Pour un compte avec rôle actif, terminer le transfert ou la clôture des responsabilités avant la fermeture effective : le responsable vendeur transfère la boutique à un remplaçant autorisé ou clôt son activité après résolution des commandes en cours ; l’administrateur principal de groupe transfère son rôle à un suppléant ou à une personne désignée qui accepte ; si aucun remplaçant de groupe n’est disponible, le vendeur organise la continuité avec l’accord de l’entreprise/du collectif. Le responsable de boutique peut révoquer directement les droits d’un collaborateur sans supprimer son compte personnel. La procédure de l’administrateur global reste distincte. | Appliquer les durées et exceptions de la matrice de conservation validée par le client. |
| Visibilité des données et conversations | Confirmé | Chaque utilisateur consulte ses propres données, commandes et conversations auxquelles il est autorisé à participer. La boutique consulte les informations nécessaires aux commandes qu’elle traite, ses collaborateurs selon leurs permissions. L’administrateur de groupe n’accède ni aux détails, ni aux montants, ni aux règlements des commandes individuelles. L’administrateur global accède aux données ou messages nécessaires au support, à la modération ou à une obligation applicable ; chaque accès est motivé et journalisé avec auteur, date et objet, sans recopier le contenu consulté. | Appliquer la matrice des droits de l’architecture approuvée ; respecter la perte d’accès aux conversations du groupe après départ ou exclusion et la matrice de conservation validée. |
| Adresse IP et journaux | Confirmé | Ne pas enregistrer l’adresse IP dans les historiques métier ni dans les journaux techniques contrôlés par l’application ; conserver seulement les champs nécessaires à la traçabilité, tels que l’auteur, la date, l’action et l’objet. | Vérifier la configuration des journaux d’hébergement et services tiers dans les contrôles juridiques/données personnelles finaux, juste avant livraison et mise en production. |
| Administration globale | Confirmé | Maxime Marty est désigné comme administrateur global de la V1 et porte les responsabilités de validation métier, recette, sécurité et données personnelles. Un seul administrateur global exerce les droits plateforme à la fois. Les identifiants de son compte ne sont pas partagés, y compris avec sa conjointe ; toute personne nécessitant un accès doit disposer de son propre compte et de droits explicitement attribués. | Aucun remplaçant ni parcours de remplacement d’urgence n’est désigné/configuré pour le moment ; cette décision est reportée et devra être réexaminée avant qu’un tiers ait besoin d’assurer la continuité d’administration. La revue juridique et de protection des données est un contrôle final avant livraison et mise en production. |
| Collaborateurs vendeurs | Confirmé | Le responsable de la boutique peut inviter des collaborateurs disposant chacun de leur propre compte. Les permissions sont attribuées séparément par action, refusées par défaut et limitées à la boutique : catalogue et stock, commandes et livraisons, messagerie, suivi des règlements, exports et gestion d’autres collaborateurs. Aucun accès aux fonctions d’administration plateforme ou d’administration de groupe ne leur est accordé par ce rôle. Les opérations sensibles ne sont jamais accordées implicitement ; l’export exige une autorisation explicite. Les changements de droits sont historisés et révocables immédiatement. | Détailler les permissions et leurs dépendances dans la matrice des droits du bloc 1 ; tester les autorisations, refus par défaut, absence d’élévation vers les rôles groupe/plateforme, isolation et révocation immédiate. |
| Demande vendeur / boutique | Confirmé | Le demandeur fournit ses informations d’identité et de contact, les informations de l’entreprise, son SIRET, son numéro de TVA s’il en possède un, la présentation de l’activité, l’adresse, les produits proposés et les pièces nécessaires à l’examen. Les pièces demandées sont configurables par l’administration selon la forme juridique et l’activité ; ne demander que les éléments nécessaires et permettre de solliciter des compléments avec motif. L’administrateur général accepte ou refuse en donnant un motif ; le demandeur peut corriger son dossier et déposer une nouvelle demande. L’accès aux dossiers et pièces est réservé au demandeur et aux personnes habilitées. | Appliquer les durées et actions de suppression/anonymisation de la matrice de conservation validée par le client. |
| Commande individuelle | Confirmé | L’acheteur choisit un point configuré par la boutique ; la commande attend la validation du vendeur, qui confirme ensuite l’heure et les modalités finales. La boutique reçoit un rappel après 24 heures et doit répondre sous 48 heures. Sans réponse, la commande reste en attente, l’acheteur est informé et peut contacter le support ; aucune annulation ni libération automatique du stock. En cas de refus, les motifs sont : stock insuffisant/rupture (quantité disponible insuffisante) ; indisponible (produit ou service impossible à fournir) ; erreur de prix/catalogue (information erronée ou obsolète) ; préparation/remise (impossibilité de préparer, retirer ou livrer) ; autre (message explicatif facultatif). Aucun sous-motif n’est bloquant en V1. Le motif et le message éventuel sont communiqués à l’acheteur et historisés ; pour une commande de groupe, seul l’acheteur concerné les voit. La réservation n’est libérée qu’au refus effectif. | Modéliser au bloc 1 les transitions, autorisations, effets stock et notifications selon ces définitions. |
| Annulation avant réponse de la boutique | Confirmé | L’acheteur peut demander l’annulation ; la boutique répond sous 48 heures et reçoit un rappel après 24 heures. En l’absence de réponse, la demande reste en attente, l’acheteur est invité à contacter le support et la commande ainsi que le stock restent réservés ; aucune annulation ni libération automatique. Si la boutique accepte, la commande passe à « annulée » et le stock est libéré ; si elle refuse, elle indique un motif et la commande poursuit son état opérationnel. La décision est historisée et notifiée à l’acheteur. | Une simple demande ne libère pas la réservation ; aucun mouvement financier n’est déclenché. |
| Modification proposée par la boutique | Confirmé | La boutique propose toute modification de la commande et l’acheteur doit l’accepter pour qu’elle s’applique. | Les transitions et la gestion du stock en cas de modification seront conçues au bloc 1. |
| Annulation après acceptation de la commande | Confirmé | Jusqu’à la remise effective, l’acheteur peut demander l’annulation dans l’application. La boutique répond sous 48 heures et reçoit un rappel après 24 heures. Une acceptation avant remise annule la commande et libère le stock réservé/alloué ; un refus doit être motivé, est historisé et notifié, et la commande poursuit son état opérationnel. En l’absence de réponse, la demande reste en attente, la commande et le stock restent réservés et l’acheteur est invité à contacter le support ; aucune annulation ni libération automatique. | Après la remise, les retours ou remboursements relèvent de la politique du vendeur et des règles applicables, hors plateforme ; YooMarkeet ne déclenche aucun mouvement financier. |
| Commande de groupe | Confirmé | Chaque membre garde son panier et sa commande ; les commandes retenues pour une tournée partagent un lieu commun accepté par la boutique ; le paiement est individuel et hors site. Le vendeur confirme le jour/créneau ; l’administrateur du groupe choisit le lieu parmi les lieux acceptés par le vendeur. | Tout changement confirmé est historisé et notifié aux membres concernés ; aucune visibilité des détails de commande entre membres. |
| Pièces jointes dans la messagerie | Confirmé | Inclure les pièces jointes dans la messagerie V1, avec un maximum de 10 Mo par fichier et de 3 fichiers par message. Formats acceptés : PDF, JPEG et PNG. Les fichiers sont stockés de façon privée et restent inaccessibles aux participants tant que l’analyse anti-malware n’a pas confirmé un résultat sain. En cas de détection ou d’échec de l’analyse, ne jamais rendre le fichier accessible, le supprimer et informer l’expéditeur du refus ; le message textuel peut être envoyé sans pièce jointe uniquement après confirmation de l’expéditeur. Archives, exécutables et formats actifs tels que SVG sont refusés. | Contrôler le type réel du fichier, l’accès et le résultat d’analyse avant toute mise à disposition. |
| Préférences de communication | Confirmé | Proposer des préférences distinctes par catégorie et par canal pour les annonces de groupe, les actualités de boutique et les promotions. Les notifications strictement nécessaires au compte, aux commandes et aux livraisons restent envoyées dans l’application et par e-mail. Les promotions nécessitent le consentement de l’utilisateur. Les messages directs restent visibles dans la messagerie sans envoi d’e-mail si ce canal est désactivé. Les SMS restent réservés aux alertes urgentes de livraison, avec numéro vérifié et consentement. Les préférences et retraits de consentement sont historisés. Les notifications indispensables incluent les vérifications, la sécurité et la récupération du compte, les changements d’état ou actions requises d’une commande, les changements de livraison, la facturation et les messages administratifs de sécurité/modération concernant directement l’utilisateur ; elles sont envoyées dans l’application et par e-mail sans désactivation globale, en respectant les choix de canal lorsque possible. Les annonces générales de groupe, actualités de boutique et promotions restent facultatives selon les préférences par catégorie et canal ; les promotions exigent le consentement et un retrait simple. Un contenu promotionnel ne devient pas indispensable parce qu’il cible un groupe ou se rapporte à une commande. | Le contrôle des exigences juridiques applicables est reporté à la revue finale pré-livraison. |
| Recherche par localisation | Confirmé | Le GPS est facultatif, utilisé uniquement pour trouver des boutiques proches et non conservé après la recherche. L’utilisateur peut aussi saisir une commune ou une adresse et choisir un rayon sans autoriser l’accès au GPS. | Tester la recherche sans GPS et l’absence de conservation de la position GPS. |
| Publication et modération des produits | Confirmé | Le vendeur publie directement ses produits sans validation préalable par YooMarkeet. En cas de problème, l’administrateur global peut masquer ou suspendre une fiche avec motif, notification au vendeur et historique de l’action. Le vendeur peut demander une révision via le support, en indiquant la fiche et le motif de contestation ou les corrections réalisées, et joindre des éléments utiles ; le support fournit une référence et un statut consultable. La fiche reste masquée pendant l’examen. Si le dossier est incomplet, le support demande les éléments manquants et suspend le délai d’examen jusqu’à leur réception. Les cas présentant un risque immédiat ou une obligation légale sont prioritaires, sans remise en ligne pendant l’examen. Le support accuse réception sous 2 jours ouvrés et décide sous 10 jours ouvrés après réception d’un dossier complet ; si le délai ne peut pas être tenu, il en informe le vendeur avant son expiration, explique la raison et indique une nouvelle échéance. La décision motivée peut maintenir la mesure et préciser les corrections attendues, la modifier ou la lever et rétablir la publication ; elle est historisée et notifiée. Les commandes déjà acceptées ne sont pas annulées automatiquement. | Les délais sont des objectifs de service, non une promesse de remise en ligne. |
| Modification d’une livraison après confirmation | Confirmé | La boutique propose tout changement de lieu ou de créneau avec un motif et les nouvelles modalités ; elles ne remplacent les modalités confirmées qu’après accord de chaque acheteur concerné. Pour une livraison groupée, l’administrateur choisit le nouveau lieu parmi ceux acceptés par la boutique, puis chaque acheteur concerné accepte le changement de ses modalités. En attendant les réponses, les modalités initiales restent la référence. Tout changement accepté est historisé et notifié. En cas de refus, d’absence de réponse ou d’impossibilité matérielle, les modalités initiales restent en vigueur ; la boutique contacte les personnes concernées si elle ne peut matériellement les assurer. Aucun changement ni aucune annulation n’est appliqué automatiquement. | Pour un lieu commun de groupe, l’accord de tous les acheteurs concernés est requis, sans application partielle. |
| Capacité et heure limite des tournées | Confirmé | Le vendeur configure pour chaque point ou tournée une heure de clôture et une capacité maximale en nombre de commandes individuelles. Quand l’heure limite est passée ou la capacité atteinte, aucune nouvelle commande ne peut être rattachée à cette tournée ; les autres options disponibles sont proposées. Une commande déjà soumise n’est pas réaffectée automatiquement sans accord de l’acheteur. | Une commande volumineuse compte comme une commande, quelle que soit sa charge réelle. |
| Disponibilité de la tournée à la soumission | Confirmé | La capacité et l’heure limite sont revérifiées lors de la soumission. Si la tournée est alors complète ou clôturée, la commande n’est pas passée ; l’acheteur reçoit une explication, choisit une option encore disponible et confirme à nouveau. Aucun stock n’est réservé et aucun règlement n’est marqué dans ce cas. | La réservation de stock et la vérification de capacité doivent être cohérentes et atomiques à la soumission. |
| Création et rattachement d’un groupe | Confirmé | Après accord de l’entreprise ou du collectif, le vendeur crée le groupe et invite la personne désignée comme administrateur ; alternativement, le représentant demande le rattachement à une boutique et le vendeur accepte ou refuse. Aucun accord supplémentaire de l’administrateur global n’est nécessaire. La personne désignée accepte l’invitation avec son propre compte et son adresse e-mail vérifiée avant d’obtenir ses droits de gestion. | Les modalités de l’invitation des administrateurs et celles des membres sont confirmées séparément. |
| Administrateurs de groupe | Confirmé | Chaque groupe dispose d’un administrateur principal et peut désigner un suppléant, chacun avec son propre compte. En cas d’absence du principal, le suppléant peut gérer les invitations, les membres et les informations du groupe sans accéder aux commandes individuelles. Pour remplacer le principal, le vendeur recueille et consigne l’accord de l’entreprise ou du collectif puis invite la personne désignée. L’ancien principal conserve ses droits jusqu’à l’acceptation par le nouveau ; le transfert est alors historisé et les personnes concernées sont informées. Si une suspension est nécessaire pour un motif de sécurité, elle peut intervenir sans attendre ; le suppléant, s’il existe, assure la continuité selon ses droits. Toute invitation initiée par le vendeur exige une confirmation écrite conservable d’un représentant ; le vendeur consigne le groupe, l’identité et le rôle du représentant, la personne et le rôle désignés, la date et le canal. Aucun justificatif supplémentaire n’est imposé par défaut. Pour un remplacement accepté, informer l’ancien principal, la nouvelle personne, le suppléant éventuel, le vendeur et les membres du groupe, sans communiquer les preuves de consentement. | Cette décision ne modifie pas la règle d’un seul administrateur global. |
| Invitation des administrateurs de groupe | Confirmé | L’invitation du principal ou du suppléant est nominative, envoyée par e-mail, liée au groupe et au rôle proposé, à usage unique et valable 24 heures. La personne accepte avec son propre compte et son adresse e-mail vérifiée ; aucun droit de gestion n’est accordé avant acceptation. Une invitation expirée peut être renvoyée et une invitation en attente révoquée. Le principal peut inviter directement le suppléant ; s’il est indisponible, le vendeur peut l’inviter après accord de l’entreprise ou du collectif, avec une trace de l’accord et de l’action. Lorsqu’un suppléant est ajouté, informer le principal, la personne invitée et le vendeur, sans notifier les membres ordinaires. | Avant toute invitation au suppléant ou au remplaçant initiée par le vendeur, recueillir une confirmation écrite conservable (par exemple par e-mail) d’un représentant ; consigner le groupe, le représentant et son rôle, la personne et le rôle désignés, la date et le canal de confirmation. Pour un remplacement accepté, informer l’ancien et le nouveau principal, le suppléant éventuel, le vendeur et les membres, sans exposer la preuve de consentement. |
| Adhésion au groupe | Confirmé | L’administrateur du groupe envoie une invitation nominative à usage unique, valable 24 heures ; le destinataire rejoint le groupe avec son propre compte et accepte l’invitation, sans approbation supplémentaire du vendeur. Une nouvelle invitation peut être émise après expiration, au plus une fois par destinataire et par groupe sur 24 heures, avec un maximum de cinq invitations par administrateur sur toute période de 24 heures. Une invitation en attente ne peut pas être renvoyée avant son expiration et peut être révoquée à tout moment. | Un lien expiré, consommé ou révoqué ne donne pas accès au groupe ; le bloc 10 définira la mise en œuvre et les tests des limites. |
| Adhésion à plusieurs groupes | Confirmé | Une personne peut appartenir simultanément à plusieurs groupes. Pour chaque commande groupée, elle choisit explicitement un seul groupe ; sa commande reste personnelle et liée à ce groupe et à son lieu de livraison. Chaque conversation reste limitée aux membres du groupe correspondant ; quitter un groupe ne retire pas les accès aux autres. | Les règles de départ et de confidentialité déjà confirmées s’appliquent séparément à chaque groupe. |
| Confidentialité des commandes de groupe | Confirmé | L’administrateur de groupe voit les informations du groupe et de la livraison commune, mais pas les détails des commandes individuelles, leurs montants ou leur règlement. | Les commandes restent accessibles à leur acheteur et au vendeur autorisé. |
| Départ ou exclusion d’un membre | Confirmé | Le membre peut quitter le groupe ; son administrateur peut le retirer avec motif et notification. Après son départ, il perd l’accès à toute la conversation du groupe, y compris les anciens messages, mais conserve ses commandes personnelles. | Tester le retrait d’accès pour les départs volontaires et les exclusions. |
| Réservation du stock | Confirmé | Réserver les quantités à la soumission de la commande ; garder la réservation jusqu’à ce que la boutique accepte ou refuse. L’ordre de réservation réussi détermine la priorité. Une acceptation conserve l’allocation ; un refus la libère. | Une commande sans réponse retient le stock : le bloc 6 devra prévoir une visibilité et des rappels opérationnels, sans libération automatique avant réponse. |
| Stock après acceptation | Confirmé | Le stock réservé est indisponible à la vente dès la soumission ; après acceptation, il reste alloué à la commande et sa sortie physique est enregistrée lors de la remise. | Distinguer quantité physique, réservations, allocations et disponibilité pour éviter une double déduction. |
| Tarifs | Confirmé | La boutique peut définir des tarifs par type de client ou quantité. Sans cumul automatique, le tarif applicable est choisi selon cet ordre : règle combinant type de client et quantité si elle existe, sinon tarif du type de client, sinon tarif par quantité, sinon tarif de base. Le prix retenu est affiché avant commande et figé dans celle-ci. | Tester chaque niveau de priorité, l’absence de cumul implicite et la conservation du prix appliqué. |
| Frais | Confirmé | La boutique peut fixer des frais de livraison affichés avant commande ; aucun frais de service YooMarkeet en V1. | La validation comptable des taxes et mentions est reportée à la fin du projet, avant toute émission définitive ou mise en production. |
| Facturation B2B | Confirmé | YooMarkeet prépare, génère et suit les factures détaillées à partir des livraisons. | La validation comptable de la numérotation, des taxes, des mentions et des règles d’émission est reportée à la fin du projet ; aucune facture définitive ne sera émise avant cette validation. Les documents générés jusque-là restent des brouillons clairement identifiés. |
| Règlement hors site | Confirmé | La boutique marque chaque règlement de commande « en attente » ou « payé ». YooMarkeet n’encaisse pas les fonds et ne collecte aucune donnée de carte en V1. Toute correction d’un statut « payé » vers « en attente » exige un motif, conserve ancienne et nouvelle valeurs, auteur, date et motif dans l’historique, et informe l’acheteur concerné. | L’accès des collaborateurs à cette action dépend d’une permission attribuée explicitement ; aucun paiement ou remboursement n’est déclenché par YooMarkeet. |
| Notification d’une livraison groupée modifiée | Confirmé | Les membres ayant une commande concernée doivent être informés par notification dans l’application et par e-mail ; SMS seulement avec un numéro vérifié et le consentement du membre. Le message doit éviter de divulguer des détails de commande aux autres membres. | Les préférences, la livraison et les échecs de notification seront traités au bloc 12. |
| Notifications de compte, de commande et promotions | Confirmé | Les informations de compte et de commande sont envoyées dans l’application et par e-mail. Les promotions ne sont envoyées qu’aux utilisateurs qui les ont acceptées. | Distinguer messages de service et promotions ; vérifier les exigences de consentement applicables. |
| Exports | Confirmé | Permettre l’export des commandes, clients, documents et indicateurs dans un format compatible avec un tableur de type Excel, par exemple CSV, ainsi qu’en PDF. Pour les documents, le PDF conserve leur présentation et le CSV présente une ligne par article ou prestation, avec des colonnes permettant de retrouver le document associé. Le responsable de boutique et les collaborateurs explicitement autorisés peuvent exporter uniquement les données auxquelles ils ont accès. Les autres rôles, dont les administrateurs de groupe, n’ont aucun droit d’export par défaut. L’administrateur global ne dispose pas d’un export général ; un export exceptionnel indispensable au support ou à la conformité doit être motivé, limité aux données nécessaires et journalisé avec auteur, date et objet/type, sans conserver son contenu dans le journal. Les fichiers d’export sont accessibles uniquement dans une session autorisée et supprimés automatiquement 24 heures après leur génération ; ils peuvent ensuite être régénérés par une nouvelle demande autorisée. | Les colonnes de document et règles comptables à valider par le comptable sont mises en attente jusqu’à la fin du projet. |
| Imports | Confirmé | Permettre à la boutique d’importer son catalogue de produits depuis un fichier CSV compatible avec Excel, avec vérification et aperçu avant confirmation. Chaque produit est identifié par un code unique à la boutique : l’import crée les codes inconnus et met à jour les codes existants, sans rapprochement par nom seul. Le CSV contient le code produit, le nom, la description, la catégorie, le prix de base, l’unité de vente, la quantité minimale et le pas de commande. La catégorie doit déjà exister dans la boutique et être référencée par son nom exact ; aucune catégorie n’est créée automatiquement. Une catégorie inconnue rend l’import entier invalide. Le CSV ne contient pas le stock, les tarifs par client/quantité, les images ni le statut de publication ; ces données sont gérées séparément. Si une ligne est invalide ou un code dupliqué, l’import entier est bloqué et aucune modification n’est appliquée ; l’utilisateur corrige le fichier puis le soumet à nouveau. L’import est réservé aux personnes ayant explicitement le droit de gérer le catalogue. Les imports de commandes et de paiements sont exclus de la V1. | **Règles validées :** CSV UTF-8 avec en-têtes et séparateur point-virgule ; colonnes approuvées toutes présentes, ordre libre, en-têtes manquants ou répétés rejetés. Code, nom, catégorie, prix, unité, quantité minimale et pas obligatoires ; description facultative. Supprimer les espaces périphériques des valeurs. Prix supérieur ou égal à zéro, au plus deux décimales, virgule ou point décimal accepté sans séparateur de milliers. Quantité minimale et pas strictement positifs ; quantités entières par défaut. Pour une unité configurée pour le poids/volume, la quantité minimale et le pas peuvent avoir jusqu’à trois décimales ; toute valeur qui dépasse cette précision ou ne respecte pas le pas est refusée sans arrondi automatique. Une description vide lors d’une mise à jour efface l’ancienne. Les doublons de code après suppression des espaces périphériques bloquent l’ensemble. |
| Modération des messages | Confirmé | Les utilisateurs peuvent signaler un message problématique ; l’administrateur global examine le signalement et peut masquer le contenu ou suspendre un compte avec un motif et une trace de son action. La personne concernée peut contacter le support pour demander une révision. | Les règles de pièces jointes et de suspension de groupe sont cadrées séparément dans leurs décisions confirmées. |
| Suspension d’un groupe | Confirmé | L’administrateur global peut suspendre temporairement un groupe pour un motif documenté et en informe ses administrateurs ainsi que le vendeur. Pendant la suspension, les nouvelles commandes groupées et invitations sont bloquées ; les commandes existantes restent accessibles à leurs acheteurs et suivies par la boutique, sans annulation automatique. La réactivation est motivée et historisée ; le groupe peut demander une révision au support. La conversation reste accessible en lecture seule : l’historique est consultable, mais l’envoi de nouveaux messages et annonces est bloqué ; le contact du support reste possible. | La consultation du fil pendant la suspension ne doit pas permettre de contourner le blocage des messages ou annonces. |
| Paiements en ligne, abonnements, espace fournisseur | Confirmé hors V1 | Les réévaluer après le test client de la V1 ; ne pas construire ces fonctions maintenant. | Sans incidence sur la conception des parcours V1, hormis ne pas bloquer des extensions futures. |
| Fonctions des cahiers | Confirmé | Inclure en V1 les fonctionnalités métier des quatre cahiers, dont B2B/facturation, messagerie, actualités et administration plateforme complète. Les propositions « à étudier » suivent les arbitrages validés à la section 4. | Les critères détaillés de recette sont répartis dans les blocs fonctionnels concernés. |
| MFA administration plateforme | Confirmé | MFA obligatoire pour l’administrateur global dès la V1, avec passkey et codes de récupération à usage unique. Une adresse e-mail secondaire facultative sert aux alertes et au contact, mais ne suffit jamais à rétablir l’accès. | Aucun remplaçant/personne de confiance n’est désigné pour le moment et le compte ne sera pas partagé. Le parcours de récupération du compte nominatif de Maxime en cas de perte de ses facteurs devra être défini et sécurisé avant la mise en production ; aucun transfert ou remplacement n’est à implémenter à ce stade. |

### Livrables

- Liste des exigences classées : décisions confirmées par le client, arbitrages validés, dépendances externes et éléments hors périmètre.
- Périmètre V1 et décisions métier validés ; bloc 0 approuvé par le client.
- Règles approuvées pour réservation de stock, règlement hors site, lien d’invitation et notifications de livraison groupée.
- Liste des contrôles juridiques et comptables finaux à réaliser juste avant la livraison et la mise en production.
- Périmètre de lancement convenu.

### Critères de clôture

- Aucun comportement métier critique n’est retenu sur la base d’une hypothèse non signalée.
- Les règles confirmées de choix de livraison et de commandes groupées sont reprises sans les confondre.
- Une boutique unique en V1 n’est pas interprétée comme une autorisation à supprimer l’isolation tenant demandée pour les données métier.
- Les décisions client sont distinguées des recommandations ; les règles métier pour l’ensemble de la V1 sont confirmées, explicitement exclues ou assorties d’une dépendance externe précise.
- Les questions qui influencent la structure des données ou les droits sont identifiées avant le bloc d’architecture.
- Le périmètre V1 et toutes les décisions métier nécessaires à la conception de ses parcours sont arrêtés ; aucune décision métier structurante n’est reportée implicitement à un bloc d’implémentation.
- Les données du dossier vendeur sont limitées aux besoins d’examen et leur accès est réservé aux rôles autorisés.
- Le client a confirmé explicitement la clôture du bloc 0 ; ce bloc est clôturé et approuvé.

---

## Bloc 1 — Architecture fonctionnelle et technique

**Statut : architecture approuvée explicitement par le client ; les règles de conservation et leurs durées/exceptions sont validées.**

### Objectif

Définir l’architecture fonctionnelle et technique complète du projet ; l’approbation du client est acquise. Les contrôles juridiques et comptables finaux demeurent planifiés avant livraison et mise en production.

### Travaux

#### 1.1 Cartographie fonctionnelle

- Décrire les principaux parcours par profil : inscription, achat, candidature vendeur, gestion de boutique, activité de groupe et administration.
- Modéliser explicitement les parcours individuels de retrait/livraison : choix d’une modalité et d’un point préconfigurés, puis confirmation de l’heure et des modalités après validation de la commande par la boutique ; modéliser séparément la remise groupée des commandes individuelles à une destination commune.
- Définir les frontières entre YooMarkeet (plateforme) et Yoo-Drive (espace et activité du vendeur).
- Appliquer les arbitrages validés de la section 4 : commandes et annulations, accès groupe, rôles collaborateurs, publication, livraison, communications, facturation et exports.
- Identifier les responsabilités du vendeur, de l’administrateur de groupe et de l’administrateur de plateforme.
- Cartographier les flux : demande vendeur, publication produit, stock, commande, livraison, facture, demande/adhésion au groupe et communication.

#### 1.2 Architecture des domaines et des données

Proposer les entités, relations, clés étrangères, contraintes, index et règles de suppression/conservation, au minimum pour :

- comptes, sessions, rôles/habilitations et éventuelle suspension ;
- boutique et rattachement vendeur ;
- demande d’ouverture, pièces fournies, décisions et historique ;
- catégories, produits, images, unités et prix ;
- stock, mouvements et historique des corrections ;
- panier, ligne de panier, commande, lignes figées au moment de l’achat et événements de statut ;
- points et modalités de retrait/livraison proposés par la boutique, sélection individuelle lors du panier, heure et modalités finales confirmées après acceptation de la commande, et destination commune choisie pour une livraison de groupe ;
- clients professionnels et contacts multiples ;
- bons de livraison, factures et états de suivi ;
- groupes, membres, invitations/demandes, lieu de remise et historique ;
- offres hebdomadaires et commandes individuelles associées ;
- conversations, participants, messages, annonces, notifications et préférences ;
- journal d’audit des actions importantes.
- Pour les quantités, utiliser une représentation décimale exacte à trois décimales au maximum ; définir une liste contrôlée d’unités de vente et ne prévoir aucune conversion automatique entre unités en V1. Garder les montants financiers en centimes, distincts des quantités.

Appliquer la matrice de conservation par catégorie, ainsi que les durées et exceptions validées par le client. Pour chaque catégorie, préserver le propriétaire et le tenant, les rôles autorisés, la finalité, les événements déclencheurs, l’action applicable, les accès nécessaires après le départ d’un membre ou la fermeture d’un compte, et les exceptions approuvées. Couvrir comptes, commandes/documents, demandes vendeurs, conversations/pièces jointes, sécurité, support/modération et fichiers d’export ; ne pas substituer d’autres durées.

#### 1.3 Isolation, rôles et autorisations

- Retenir la boutique comme tenant des données métier qui lui appartiennent ; maintenir les comptes, sessions et paramètres plateforme comme données globales.
- Définir quelles tables métier appartiennent à une boutique et doivent porter une clé étrangère tenant non nullable, et justifier les exceptions.
- Établir le tenant courant côté serveur et imposer le scoping des lectures et écritures.
- Décrire une matrice rôle × ressource × action, incluant la séparation acheteur/vendeur, les limites de l’administrateur de groupe et les privilèges plateforme. Pour les collaborateurs, détailler au minimum catalogue, stock, commandes, livraisons, messagerie, suivi/correction des règlements, exports et gestion des collaborateurs ; les droits sont refusés par défaut, accordés par action et limités à leur boutique. Le responsable principal conserve la gestion des accès ; aucun privilège de groupe ou de plateforme n’est attribué.
- Prévoir l’application systématique de Pundit, les scopes, et les vérifications d’autorisation requises dans les contrôleurs.
- Définir les invariants empêchant IDOR, élévation de rôle et mass assignment des clés tenant, de l’utilisateur ou du rôle.

#### 1.4 Analyse de sécurité et protection des données

- Réaliser une analyse de menaces orientée sur les actifs, les frontières de confiance, les profils d’attaquants et les conséquences métier ; tenir un registre des risques, mitigations et risques résiduels.
- Examiner au minimum : fuite entre boutiques/tenants, accès abusif aux commandes d’autres membres, élévation vendeur/administrateur, compromission de compte ou de session, abus des demandes de réinitialisation, commandes/invitations/messages automatisés, concurrence et rejeu d’actions, divulgation dans les notifications, exports ou journaux, et pièces jointes malveillantes.
- Définir les exigences d’authentification, de cycle de vie/révocation des sessions, de récupération de compte, de rate limiting, de CSRF, de prévention XSS/injection et de validation serveur.
- Rendre la MFA obligatoire pour chaque administrateur plateforme dès la V1 ; privilégier des passkeys enregistrées (WebAuthn), avec codes de récupération à usage unique, stockage sûr de leur vérificateur, procédure manuelle de récupération avec contrôle d’identité indépendant, révocation des sessions/facteurs et ré-enrôlement. Un simple lien de réinitialisation envoyé par e-mail ne suffit pas à rétablir l’accès administrateur.
- Définir la politique de moindre privilège pour les rôles, policies, jobs, canaux temps réel, stockage de fichiers, exports et outils d’administration.
- Classer les données personnelles et commerciales, limiter leur collecte et leur visibilité au besoin métier, puis préciser leur conservation, suppression/anonymisation et présence éventuelle dans les logs.
- Décrire la récupération manuelle des comptes ordinaires. Aucun remplacement d’urgence de l’administrateur global n’est prévu pour le moment ; ne pas partager son compte. Si un remplaçant devient nécessaire, définir préalablement une procédure séparée avec une personne de confiance, un contrôle indépendant, la révocation de l’ancien accès et la MFA du remplaçant ; ne pas inventer les preuves précises.
- À la toute fin du projet, juste avant livraison et mise en production, effectuer les contrôles juridiques et de protection des données : mentions d’information, bases/règles de consentement promotionnel, droits des personnes et journaux des hébergeurs/services tiers. Appliquer la matrice, les durées et les exceptions de conservation déjà validées.
- Définir la traçabilité des actions sensibles sans enregistrer mots de passe, jetons, secrets ou données personnelles inutiles ; exclure l’adresse IP des historiques métier et des journaux techniques contrôlés par l’application. Vérifier la configuration des journaux d’hébergement et services tiers avant mise en production.
- Vérifier les contrôles d’upload (type réel, taille, accès, traitement et diffusion), la politique CSP, la configuration HTTPS/cookies et la gestion des secrets en fonction du déploiement.
- Pour chaque risque retenu, associer des tests négatifs reproductibles et une règle de revue/validation ; l’audit automatisé seul ne vaut pas preuve de sécurité.

#### 1.5 États, transactions et données financières

- Dessiner des diagrammes distincts pour les transitions des commandes, demandes vendeur, livraisons, factures/brouillons et groupes. Pour chacune, préciser les rôles autorisés, préconditions, historique, notifications et effets sur le stock ; identifier où AASM est pertinent.
- Définir les points de transaction et de verrouillage des stocks afin d’éviter la survente.
- Définir les montants en centimes et les règles d’arrondi ; exclure les flottants financiers.
- Pour la V1, conserver le membre comme auteur et payeur de sa commande ; le règlement est effectué hors site et la plateforme ne traite pas de paiement ni d’encaissement. Le vendeur peut suivre le règlement manuellement.
- Ne pas créer de paiement collectif pour les commandes de groupe : chaque membre passe et règle sa propre commande, même lorsque plusieurs commandes partagent la destination de livraison. L’administrateur de groupe ne voit pas le statut individuel de règlement.
- Définir quelles données de commande sont figées pour préserver l’historique des prix et produits.

#### 1.6 Périmètre V1 et évolutivité

- Fixer explicitement le nombre d’enseignes exploitées en V1 à une boutique, sans confondre cette limite de lancement avec la frontière de sécurité des données.
- Concevoir les rattachements tenant et les autorisations de façon à respecter les consignes actuelles et à permettre l’étude d’une ouverture à plusieurs boutiques plus tard.
- Garder les paiements en ligne, abonnements payants et espace fournisseur hors du modèle fonctionnel livré en V1 ; le suivi gratuit des boutiques par les acheteurs reste dans le périmètre des cahiers.
- Inclure dans la V1 les fonctionnalités retenues dans les quatre cahiers et les arbitrages de la section 4 ; ne reporter que les paiements en ligne, les abonnements payants et l’espace fournisseur, explicitement exclus par le client.

#### 1.7 Architecture applicative et exploitation

- Proposer la répartition des responsabilités entre modèles, services, contrôleurs, policies, composants, jobs et canaux de notification.
- Définir les frontières Turbo/Stimulus et les vues mobiles nécessaires.
- Décrire les usages prévus de Solid Queue, Solid Cache, Solid Cable et Active Storage.
- Vérifier la configuration PostgreSQL, les bases Solid et la stratégie de déploiement existante.
- Définir l’approche d’internationalisation française via I18n.

#### 1.8 Stratégie de tests et de migration

- Définir les tests de modèles, services, contrôleurs/intégration, policies et systèmes.
- Définir les tests obligatoires d’isolation entre tenants et de transitions d’état.
- Ajouter des tests de sécurité négatifs couvrant, selon le domaine, IDOR, escalade de rôle, accès à une commande d’autrui, cross-tenant, actions non autorisées, abus de flux sensibles et divulgation de données.
- Définir la stratégie de migrations progressives, données de test et seeds idempotents.
- Identifier les commandes de validation du projet : RuboCop, Brakeman, Bundler Audit, audit Importmap, tests Rails et tests système retenus.

### Livrables

- Schéma d’architecture fonctionnelle et flux principaux.
- Proposition de modèle de données (tables, colonnes importantes, relations, index et contraintes).
- Matrice rôles/autorisations et stratégie multi-tenant.
- Analyse de menaces et registre des risques de sécurité et de confidentialité, avec mitigations et risques résiduels.
- Diagrammes ou tableaux des cycles de vie et invariants de stock/commande.
- Stratégie de tests, migrations, fichiers et responsabilités applicatives.
- Référence aux arbitrages métier validés, à la matrice de conservation et à ses durées/exceptions approuvées ; contrôles juridiques et comptables de fin de projet identifiés.

### Critères de clôture — point de validation obligatoire

- Toutes les fonctionnalités des cahiers ont une place explicite dans l’architecture ; seules les exclusions explicitement décidées par le client sont hors périmètre.
- Chaque table métier a un propriétaire et une règle d’accès/isolation définis.
- Aucun flux critique de commande, stock, rôle ou groupe ne dépend d’une règle implicite.
- Le périmètre V1 et les responsabilités de choix du mode/point de remise, puis de confirmation de l’heure et des modalités après acceptation par la boutique, sont documentés et acceptés.
- Les commandes de groupe préservent l’individualité des paniers et paiements tout en représentant leur destination de livraison commune.
- Les extensions post-V1 sont distinguées du périmètre livré.
- Les principes financiers, de visibilité des données et de conservation sont documentés ; la matrice de conservation, ses durées et exceptions sont validées. Seules les validations comptables et juridiques restent en attente jusqu’aux contrôles finaux.
- Les risques de sécurité majeurs ont des mesures de mitigation attribuées et des scénarios de test ; aucun risque résiduel majeur n’est masqué par une décision implicite.
- Les arbitrages métier validés de la section 4 sont reflétés sans hypothèse implicite ; les contrôles juridiques et comptables sont planifiés à la toute fin, juste avant livraison et mise en production.
- Maxime Marty porte les responsabilités de validation métier, recette, sécurité et données personnelles ; la revue finale du bloc 0 et l’approbation du bloc 1 et du plan complet sont acquises.
- L’architecture détaillée du bloc 1 est approuvée ; la condition préalable de cadrage à tout développement est satisfaite.

---

## Bloc 2 — Socle applicatif et conventions transverses

### Objectif

Mettre en place les fondations nécessaires sans commencer prématurément les fonctionnalités métier.

### Travaux

- Vérifier la compatibilité effective des versions Ruby, Rails, gems et outils avec l’environnement de développement et la CI.
- Corriger uniquement les écarts nécessaires à la base validée : configuration, locale française, layout de navigation, page racine et conventions d’erreur.
- Configurer les éléments transverses Pundit et tenant conformément à l’architecture approuvée.
- Préparer les conventions de pagination, composants partagés, tâches asynchrones, journalisation et audit.
- Vérifier les configurations de sécurité et d’exploitation nécessaires au lancement.

### Critères de clôture

- L’application démarre et les commandes de validation du socle passent.
- Les conventions sont documentées et appliquées à un exemple minimal sans introduire de domaine métier non validé.
- Les tests existants passent ou les problèmes préexistants sont isolés et documentés.

---

## Bloc 3 — Identité, comptes et habilitations

### Objectif

Fournir une identité utilisateur fiable et poser les droits de base.

### Travaux

- Finaliser inscription, connexion, déconnexion, réinitialisation et gestion autorisée du profil.
- Vérifier l’adresse e-mail des comptes ordinaires selon le parcours confirmé au bloc 0 : lien personnel à usage unique valable 24 heures, renvoi limité et explication des actions bloquées avant vérification. La connexion et la consultation publique restent possibles avant vérification.
- Conserver pendant 30 jours à compter de la création du compte le profil minimal et le panier d’un utilisateur non vérifié, sans réinitialiser ce délai lors d’un renvoi du lien. À l’échéance, supprimer le compte non vérifié, les données de parcours associées et les jetons de vérification/invitation, puis invalider les liens. Ne créer aucun parcours métier et n’envoyer aucune promotion avant vérification et consentement valide ; traiter les journaux de sécurité selon leur propre durée approuvée.
- Mettre en œuvre la récupération des comptes ordinaires confirmée au bloc 0 : lien personnel à usage unique valable 24 heures envoyé à l’adresse vérifiée, réponse ne révélant pas l’existence du compte, limitation des demandes et révocation des sessions après changement du mot de passe. En cas de perte d’accès à l’adresse, si une session est ouverte, suivre le parcours normal de changement d’adresse ; sinon, privilégier un facteur déjà rattaché et vérifié au compte. En l’absence de facteur préétabli, escalader vers une personne/fonction habilitée désignée par le client, selon une procédure écrite et des preuves acceptables validées par le client avant production ; ne pas coder de preuve particulière avant cette validation. Une nouvelle coordonnée, des informations publiques ou une pièce d’identité seule ne suffisent pas par défaut ; ne jamais demander le mot de passe. Après vérification, faire confirmer la nouvelle adresse par lien à usage unique de 24 heures avant de permettre la réinitialisation habituelle du mot de passe. Révoquer les autres sessions, journaliser au minimum et alerter l’ancienne adresse si possible ; limiter la collecte et la conservation des justificatifs. Séparer ce parcours de celui de l’administrateur global.
- Mettre en œuvre le changement d’adresse des comptes ordinaires confirmé au bloc 0 : confirmation du mot de passe, lien à usage unique valable 24 heures sur la nouvelle adresse, maintien de l’ancienne jusqu’à confirmation, alertes à l’ancienne adresse et révocation des autres sessions après confirmation. Si la personne n’a plus accès au compte ou à l’ancienne adresse, suivre la récupération assistée par le support ; ne pas confondre ce parcours avec celui de l’administrateur global.
- Appliquer les préférences distinctes pour le service et la promotion, ainsi que la procédure de fermeture/anonymisation définie au bloc 0.
- Mettre en place rôles et habilitations sans faire confiance aux valeurs soumises par le navigateur.
- Appliquer le principe de visibilité confirmé au bloc 0 et journaliser les accès de l’administrateur global aux données ou messages nécessaires, avec motif, auteur, date et objet, sans contenu consulté.
- Gérer les sessions, la révocation après changement sensible et les limitations de débit.
- Permettre la demande de fermeture d’un compte ordinaire avec confirmation du mot de passe ; signaler les commandes en cours et attendre leur résolution avant fermeture effective. Orienter les demandes particulières vers le support. À la fermeture, désactiver l’accès, révoquer les sessions, envoyer une confirmation et appliquer la suppression, l’anonymisation ou la conservation selon les règles validées.
- Pour fermer un compte détenant un rôle actif, terminer au préalable le transfert ou la clôture des responsabilités. Le responsable vendeur transfère la boutique à un remplaçant autorisé ou clôt son activité après résolution des commandes en cours ; l’administrateur principal transfère son rôle à un suppléant ou à une personne désignée qui accepte. Si aucun remplaçant de groupe n’est disponible, le vendeur organise la continuité avec l’accord de l’entreprise/du collectif. Le responsable vendeur peut révoquer directement les droits d’un collaborateur sans supprimer son compte personnel. La procédure de remplacement de l’administrateur global reste distincte.
- À la fermeture, révoquer immédiatement l’accès aux conversations pour la personne concernée ; laisser les messages visibles aux autres participants et afficher une mention neutre si l’identité est anonymisée. Appliquer aux pièces jointes la même durée de conservation que leurs messages, puis les supprimer, sauf obligation légale ou nécessité documentée de préserver une preuve. Distinguer ce parcours des départs de groupe, qui retirent l’accès de la personne sortante à toute la conversation du groupe.
- Limiter l’administration plateforme à un seul administrateur global nominatif en V1 ; protéger son compte et prévoir une récupération sécurisée de son accès. Ne pas partager les identifiants, même avec un proche.
- Aucun remplaçant de l’administrateur global n’est désigné pour le moment. Si un transfert planifié ou un remplacement d’urgence devient nécessaire, définir préalablement un parcours distinct avec acceptation du remplaçant, MFA, contrôle indépendant pour l’urgence, révocation de l’ancien accès avant activation et audit ; les preuves sont à définir par le client et ne sont pas présumées.
- Rendre la MFA obligatoire pour chaque administrateur plateforme dès la V1 ; privilégier des passkeys enregistrées (WebAuthn), avec codes de récupération à usage unique, stockage sûr de leur vérificateur, récupération manuelle contrôlée avec contrôle d’identité indépendant, révocation des sessions/facteurs et ré-enrôlement. Un simple lien de réinitialisation envoyé par e-mail ne suffit pas à rétablir l’accès administrateur.
- Permettre l’utilisation d’une adresse e-mail secondaire facultative pour les alertes et le contact, sans qu’elle suffise à récupérer l’accès. Si la passkey et les codes sont perdus, faire vérifier l’identité par la personne de confiance désignée, puis révoquer les sessions et anciens facteurs avant le ré-enrôlement MFA.
- Ajouter les tests d’accès anonyme, authentifié, rôle non autorisé et données personnelles.

### Critères de clôture

- Un utilisateur ne peut ni s’octroyer un rôle ni consulter les données privées d’un autre.
- Les tests vérifient les accès autorisés et refusés aux données et conversations, les permissions vendeur et groupe, ainsi que l’accès administratif motivé et sa trace sans contenu consulté.
- Les tests et revues de configuration vérifient que l’adresse IP n’est pas écrite dans les historiques métier ou journaux applicatifs ; vérifier séparément les paramètres de journalisation de l’hébergement et des services tiers.
- Un second utilisateur ne peut pas recevoir simultanément les droits d’administrateur global en V1.
- Vérifier qu’un seul compte nominatif détient les droits d’administrateur global en V1. Le transfert/remplacement n’est pas livré ; avant mise en production, définir et valider le parcours de récupération du compte de Maxime en cas de perte des facteurs MFA, sans partage de compte.
- Les parcours de compte et les règles de récupération d’accès sont testés.
- Les tests couvrent la consultation publique, la connexion avant vérification, le blocage de chacune des quatre actions et leur déblocage après vérification, l’expiration et l’usage unique du lien, la limite d’un renvoi par minute et de cinq par compte sur 24 heures, ainsi que l’absence de prolongation de la purge à 30 jours.
- Les tests couvrent la conservation du profil minimal et du panier jusqu’à 30 jours, la purge à l’échéance, l’absence de prolongation par renvoi du lien, l’invalidation des jetons et invitations associés, la possibilité de créer un nouveau compte après purge, l’absence de parcours métier et de promotion avant vérification/consentement, et le traitement distinct des journaux de sécurité.
- Les tests de récupération des comptes ordinaires couvrent notamment l’envoi à l’adresse vérifiée, les réponses ne révélant pas l’existence du compte, la validité du lien avant 24 heures et son expiration à 24 heures, son rejeu, les limites d’un envoi par minute et de cinq envois par compte sur 24 heures, et la révocation des sessions après changement du mot de passe.
- Les tests de récupération assistée vérifient le parcours normal en présence d’une session ouverte, la priorité aux facteurs déjà rattachés et vérifiés, l’escalade vers les personnes/fonctions habilitées selon la procédure client validée avant production, le refus si la vérification est insuffisante, le rejet d’une nouvelle coordonnée non vérifiée, d’informations publiques ou d’une pièce d’identité seule comme preuve suffisante, l’absence de révélation de l’existence du compte, l’interdiction de demander le mot de passe, la vérification de la nouvelle adresse avant réinitialisation, l’usage unique et l’expiration à 24 heures du lien, la révocation des autres sessions, la journalisation minimale, l’alerte à l’ancienne adresse si possible, la minimisation des justificatifs et la séparation avec la procédure de l’administrateur global.
- Les tests de changement d’adresse couvrent notamment le mot de passe incorrect, la validité du lien avant 24 heures, son expiration à 24 heures et son rejeu, le maintien de l’ancienne adresse avant confirmation, les alertes et la révocation des autres sessions après confirmation.
- Les tests de fermeture couvrent la confirmation par mot de passe, les comptes avec et sans commande en cours, la mise en attente jusqu’à résolution, la désactivation de l’accès, la révocation des sessions, l’e-mail de confirmation et l’application des règles de conservation validées.
- Les tests vérifient que le responsable vendeur ou l’administrateur principal ne peut achever la fermeture de son compte avant transfert ou clôture des responsabilités, que le rôle n’est transféré qu’après acceptation du remplaçant, que les commandes et historiques à conserver restent accessibles aux rôles autorisés, et que la révocation d’un collaborateur retire immédiatement ses accès sans supprimer son compte personnel. Aucun transfert de l’administrateur global n’est prévu en V1.
- Les tests de fermeture vérifient la révocation immédiate de l’accès de la personne à ses conversations, le maintien de la visibilité des messages pour les autres participants, l’anonymisation de l’auteur, la conservation/suppression des pièces jointes selon la politique approuvée et le traitement distinct d’un départ de groupe.
- Aucun administrateur plateforme ne peut accéder aux opérations privilégiées sans avoir satisfait la MFA ; les scénarios d’enrôlement, de perte/récupération et de révocation des sessions sont testés.
- Les tests vérifient l’usage unique des codes, le refus d’une récupération par e-mail secondaire seul et la révocation des sessions et anciens facteurs lors de la récupération manuelle.
- Les libellés visibles sont en français via I18n.

### Clôture du bloc 3

- **Bloc 3 clôturé le 12/11/2026 par le client**, sur la base du tableau critère par critère du développeur : 102 tests, tests système (avec `CHROME_BIN=/usr/bin/chromium-browser`), RuboCop, Brakeman et audits au vert.
- À reprendre dans les blocs suivants : brancher la porte `User#may_perform?` pour commander, administrer un groupe et accepter une invitation (blocs 7 et 10) ; appliquer au bloc 4 la purge de `security_events` et `account_assistance_requests` (12 mois chacune, selon la matrice).
- Les critères portant sur des domaines non encore créés sont reportés aux blocs qui les créent et y deviennent des critères de clôture : conversations, groupes, commandes, panier, invitations, transfert de rôle et collaborateurs (blocs 5, 7, 10 et 12). Voir POINTS_RESTANTS_CADRAGE.md, section B ter.
- Les décisions et vérifications d’environnement (récupération assistée sans preuve codée, récupération du compte de Maxime, hôte de production, SMTP, ClamAV réel, journaux IP des hébergeurs) sont des prérequis de mise en production listés en section B bis du même registre.

---

## Bloc 4 — Demandes d’ouverture et cycle de vie vendeur

### Objectif

Permettre à un utilisateur de candidater à l’ouverture d’une boutique et réserver la décision à l’administration plateforme.

### Travaux

- Implémenter dépôt et consultation par le demandeur de son dossier et de ses pièces.
- Recueillir les informations d’identité/contact du demandeur, les informations de l’entreprise, son SIRET, son numéro de TVA s’il en possède un, la présentation de l’activité, l’adresse et les produits proposés. Rendre les pièces justificatives configurables par l’administration selon la forme juridique et l’activité ; ne demander que les éléments nécessaires et permettre de solliciter des compléments avec un motif.
- Gérer les états : à examiner, informations complémentaires demandées, acceptée, refusée.
- Réserver l’acceptation/refus des demandes vendeur à l’administrateur global ; exiger la MFA, fournir un motif en cas de refus et tracer la décision.
- Après un refus, permettre au demandeur de corriger les éléments signalés et de soumettre une nouvelle demande ; conserver l’historique des versions et décisions.
- Restreindre les dossiers et pièces au demandeur et aux personnes explicitement habilitées ; appliquer les durées et actions de conservation, suppression ou anonymisation fixées par la matrice validée par le responsable compétent. Limiter l’exposition des pièces dans les journaux.
- Notifier le demandeur et tracer auteur, date, décision et changements.

### Critères de clôture

- Un demandeur ne voit pas les dossiers des autres.
- Les pièces demandées sont configurables selon la forme juridique et l’activité ; seuls les éléments nécessaires sont demandés et les compléments sont motivés.
- Les dossiers et pièces ne sont accessibles qu’au demandeur et aux personnes habilitées ; leur conservation suit la matrice approuvée sans durée par défaut inventée.
- Un vendeur ne peut pas approuver sa propre demande.
- En cas de refus, le demandeur reçoit le motif et peut corriger son dossier puis le soumettre à nouveau.
- Les décisions, transitions et notifications sont testées et historisées.

---

## Bloc 5 — Boutiques, catalogue et découverte

### Objectif

Permettre la gestion sécurisée des boutiques et la consultation des produits.

### Travaux

- Gérer identité de la boutique, présentation, coordonnées, adresse, logo et photos.
- Gérer catégories, produits, descriptions, origine, unité, images et disponibilité.
- Permettre au vendeur de publier directement ses produits sans validation préalable ; autoriser l’administrateur global à masquer ou suspendre une fiche avec motif, notification au vendeur et historique, et permettre au vendeur de demander une révision via le support.
- Retenir comme motifs de modération une fiche incomplète ou trompeuse, un produit/prestation interdit, réglementé sans informations requises ou présentant un risque sérieux, une atteinte présumée aux droits d’un tiers, ou le non-respect d’une règle légale ou du cahier. Ne pas sanctionner automatiquement sur le seul dépôt d’un signalement. Demander une correction si le problème est réparable sans risque immédiat ; masquer temporairement en cas de risque sérieux ou d’infraction présumée. Laisser au vendeur l’accès à la fiche pour correction, sans lui permettre de la republier tant que la suspension est active ; ne pas supprimer automatiquement la fiche. Notifier les motifs et corrections attendues sans révéler l’identité du signalant ni les informations confidentielles d’un tiers. La demande de révision via le support identifie la fiche et le motif ou les corrections réalisées ; le vendeur peut joindre des éléments utiles. Le support fournit une référence et un statut consultable ; la fiche reste masquée. Si le dossier est incomplet, demander les éléments manquants et suspendre le délai d’examen jusqu’à leur réception. Traiter en priorité les risques immédiats et obligations légales, sans remise en ligne pendant l’examen. Accuser réception sous 2 jours ouvrés et décider sous 10 jours ouvrés après réception d’un dossier complet ; si l’échéance ne peut être tenue, prévenir le vendeur avant son expiration, en expliquer la raison et indiquer une nouvelle échéance. La décision motivée, historisée et notifiée peut maintenir la mesure avec les corrections attendues, la modifier ou la lever et rétablir la publication. Ne pas annuler automatiquement les commandes déjà acceptées.
- Construire les pages publiques de découverte, recherche et filtres de boutiques, produits et catégories.
- Proposer une recherche locale par GPS facultatif, utilisé uniquement pour la recherche et non conservé, ou par saisie manuelle d’une commune/adresse avec un rayon choisi par l’utilisateur.
- Inclure les favoris privés, le suivi facultatif des boutiques et leur fil de publications ; pas de notes ni d’avis publics en V1.

### Critères de clôture

- Les tests appliquent la conservation des dossiers vendeurs acceptés : suppression des pièces à la fin de vie de la boutique plus 5 ans, conservation de la décision (date et motif) et suppression immédiate des pièces expirées ou remplacées.
- Un vendeur ne gère que sa boutique ; le catalogue public ne révèle pas de données non publiées.
- Les tests vérifient la publication directe par le vendeur, les contrôles d’accès, le masquage ou la suspension motivés par l’administrateur global, la notification au vendeur, la traçabilité et la demande de révision via le support.
- Les tests vérifient que les motifs et mesures sont appliqués selon les règles confirmées, qu’un signalement seul ne suspend pas automatiquement une fiche, que le masquage retire la fiche du catalogue public sans la supprimer, que le vendeur peut corriger sans republier pendant la suspension, que la demande de révision ne réactive pas automatiquement la fiche, que le signalant et les données de tiers restent confidentiels et que les commandes déjà acceptées ne sont pas annulées automatiquement.
- Les tests de révision couvrent la référence et le statut consultable, l’accusé de réception sous 2 jours ouvrés, la décision sous 10 jours ouvrés à compter du dossier complet, la suspension du délai en attente de pièces manquantes, l’information sur une nouvelle échéance, la priorité des cas urgents sans remise en ligne, les trois issues de décision, leur motivation/historisation/notification et l’absence de réactivation automatique au dépôt de la demande.
- Les tests vérifient la recherche sans autorisation GPS et l’absence de conservation de la position GPS après la recherche.
- Les tests vérifient qu’aucune note ou aucun avis public ne peut être publié ni affiché en V1, sans bloquer les favoris, le suivi des boutiques, leur fil de publications ou la messagerie.
- Les recherches sont paginées et évitent les N+1.
- Les parcours sont utilisables sur mobile et testés par rôle.

### Clôture du bloc 5

- Bloc 5 clôturé par le client le 12/11/2026 sur la base du retour du développeur : 227 tests Rails et 5 tests système réussis, RuboCop, Brakeman, audits de dépendances et Zeitwerk réussis.
- Le client valide le report des vérifications relatives aux commandes acceptées et à la messagerie comme critères de clôture des blocs 7 et 12 respectivement.
- Avant activation de la recherche locale en production, importer le référentiel officiel des communes et vérifier la confidentialité des journaux de l'hébergement, des proxys et des services d'observabilité.

---

## Bloc 6 — Prix, disponibilités et stocks

### Objectif

Gérer les prix et les quantités sans incohérence ni survente.

### Travaux

- Gérer les tarifs particuliers et les tarifs professionnels/de groupe ou par quantité configurés par le vendeur, sans cumul implicite : priorité à une règle combinée type de client + quantité, puis type de client, puis quantité, puis tarif de base. Afficher le prix applicable et figer prix et conditions de vente au moment de la commande.
- Définir pour chaque produit une unité de vente explicite, un minimum et un pas de commande. Les unités non fractionnaires n’acceptent que des quantités entières. Pour les unités configurées pour le poids ou le volume, représenter les quantités en décimal exact à trois décimales au maximum ; valider le minimum et le pas, et refuser toute quantité de précision supérieure ou qui ne respecte pas le pas, sans arrondi automatique ni conversion entre unités en V1. Appliquer la même règle au catalogue, à l’import CSV et aux commandes ; afficher le minimum et le pas avant l’ajout au panier et la confirmation, puis figer les règles applicables dans la commande.
- Stocker les montants en centimes et éviter les flottants pour les calculs financiers.
- Enregistrer chaque entrée, sortie ou correction avec produit, auteur, date et motif.
- Mettre en œuvre la priorité au premier acheteur ayant effectivement réservé les quantités ; arrêter le stock disponible d’être proposé dès qu’il est réservé.
- Réserver atomiquement au moment où la commande est soumise ; ne pas réserver lors du simple ajout au panier.
- Maintenir la réservation jusqu’à la réponse du vendeur : l’acceptation de la commande conserve l’allocation ; un refus ou une annulation acceptée avant remise libère la quantité.
- Ne pas libérer automatiquement une réservation en attente sans réponse du vendeur ; fournir une visibilité et des rappels opérationnels. La quantité réservée ou allouée est indisponible à la vente dès la soumission ; enregistrer sa sortie physique lors de la remise après acceptation.
- Distinguer quantité disponible, réservée, confirmée par commande et sortie effective ; enregistrer les mouvements de façon auditable.
- Protéger les opérations concurrentes par transaction et verrouillage.
- Ajouter des seuils configurables par le vendeur pour les alertes de stock faible/épuisé ; notifier les rôles vendeurs autorisés.

### Critères de clôture

- Des commandes concurrentes ne peuvent pas rendre le stock négatif ni vendre une quantité indisponible.
- Les prix sont exacts, historisables et exempts de calculs monétaires en flottants.
- Une quantité réservée ou allouée ne peut pas être vendue à une autre commande ; sa sortie physique intervient à la remise sans seconde réduction de la disponibilité.
- Les tests vérifient chaque niveau de priorité tarifaire, l’absence de cumul implicite, l’affichage du prix retenu avant commande et sa conservation dans la commande.
- Les tests couvrent les unités et quantités entières ou fractionnaires, la représentation décimale exacte à trois décimales au maximum pour les unités de poids/volume, le refus des précisions supérieures sans arrondi ni conversion automatique, les minima et pas de commande, les valeurs ne respectant pas le pas, l’application identique au catalogue, à l’import CSV et aux commandes, ainsi que la conservation des règles appliquées dans la commande.
- Les mouvements et règles de stock sont testés.

### Clôture du bloc 6

- Bloc 6 clôturé par le client le 13/11/2026 sur la base du retour du développeur : 243 tests Rails et 7 tests système réussis, RuboCop, Brakeman, audits de dépendances et Zeitwerk réussis. Les tests n'ont pas été relancés dans cette discussion.
- Reports validés par le client : vérifications liées aux commandes au bloc 7 ; notification des seuls collaborateurs autorisés des stocks faibles/épuisés au bloc 13, où elle est un critère obligatoire de clôture. Ce report n’est pas une fonctionnalité du bloc 6 ni un critère déjà satisfait.
- Avant tout backfill des unités en production, effectuer un inventaire en lecture seule des valeurs brutes, y compris nulles et vides, faire approuver les correspondances et vérifier une sauvegarde.
- Le clic MFA a été vérifié avec Chromium et ChromeDriver 149 en mode headless ; la cause des échecs intermittents observés avec Chrome 157 reste inconnue.

---

## Bloc 7 — Commandes particulières et parcours acheteur

### Objectif

Permettre à un acheteur de composer son panier, confirmer une commande et la suivre.

### Travaux

- Implémenter ajout, modification et retrait d’articles au panier.
- En V1, le panier porte sur l’unique boutique active.
- Avant l’envoi de la commande, faire choisir à l’acheteur une modalité et un point de remise actif parmi ceux configurés par la boutique.
- Enregistrer la commande comme soumise/en attente de validation de la boutique, avec le mode/point de remise choisi et les lignes historiques nécessaires.
- Réserver atomiquement les quantités lors de la soumission de la commande ; la première réservation réussie obtient la priorité et les commandes suivantes ne peuvent pas dépasser le stock restant.
- Revalider atomiquement à la soumission l’heure limite et la capacité du point/tournée choisi. Si la tournée est complète ou clôturée, ne pas passer la commande ni réserver son stock ; expliquer la situation et permettre le choix d’une autre option suivi d’une nouvelle confirmation.
- Conserver la réservation jusqu’à la réponse de la boutique ; l’acceptation de la commande conserve l’allocation, tandis qu’un refus ou une annulation acceptée avant remise la libère.
- Exiger un motif de refus parmi les catégories confirmées : stock insuffisant ou rupture ; produit ou prestation indisponible ; erreur de prix ou de catalogue ; problème de préparation ou de remise ; autre. Avec le motif « autre », permettre à la boutique d’ajouter un message libre facultatif ; communiquer et historiser le motif et le message éventuel, et ne libérer la réservation qu’au refus effectif. Pour une commande groupée, ne montrer ces informations qu’à l’acheteur concerné.
- Après validation par la boutique, enregistrer et communiquer au client l’heure et les modalités finales de remise.
- Initialiser le suivi manuel du règlement à « en attente » ; seul un vendeur autorisé peut le marquer « payé », avec auteur, date et historique des corrections.
- Permettre à un vendeur autorisé de corriger un statut « payé » en « en attente » avec un motif obligatoire ; historiser l’ancienne et la nouvelle valeur, l’auteur, la date et le motif, puis informer l’acheteur concerné. Cette correction ne déclenche aucun paiement ou remboursement.
- Revalider prix, disponibilité, quantités et mode/point de remise à la soumission ; toute modification proposée après soumission nécessite l’accord explicite de l’acheteur.
- Gérer les statuts retenus, l’historique, les notifications et l’accès à l’historique d’achat.
- Envoyer à la boutique un rappel 24 heures après la soumission d’une commande sans réponse ; attendre sa décision jusqu’à 48 heures. Si elle n’a pas répondu à l’échéance, maintenir la commande et la réservation en attente, informer l’acheteur et lui proposer de contacter le support ; ne pas annuler automatiquement ni libérer le stock.
- Permettre à l’acheteur de demander l’annulation dans l’application avant la remise effective, y compris après acceptation de la commande. La boutique répond sous 48 heures ; lui envoyer un rappel après 24 heures. En l’absence de réponse, maintenir la demande en attente, conserver la commande et le stock réservé/alloué et inviter l’acheteur à contacter le support, sans annulation ni libération automatique. Si l’annulation est acceptée avant remise, passer la commande à « annulée » et libérer le stock ; si elle est refusée, exiger un motif, conserver l’état opérationnel de la commande, historiser la décision et la notifier à l’acheteur. Après remise, orienter les demandes de retour/remboursement selon la politique du vendeur et les règles applicables, hors plateforme ; aucun mouvement financier n’est déclenché par YooMarkeet.

### Critères de clôture

- Le client ne peut confirmer un prix ou une quantité devenue invalide sans en être informé.
- Report du bloc 5 : tester que la modération d'une fiche produit n'annule pas automatiquement les commandes déjà acceptées.
- Report du bloc 6 : intégrer et tester la réservation atomique à la soumission des commandes, la concurrence et la priorité, l'allocation et la sortie physique, ainsi que la libération au refus ou à l'annulation acceptée ; vérifier l'absence de double déduction et de libération automatique en attente.
- Report du bloc 6 : tester l'affichage et la conservation du prix et des règles de quantité dans la commande, la visibilité opérationnelle et les rappels pour les commandes sans réponse.
- Le client ne peut choisir qu’une modalité et un point de remise actifs configurés par la boutique.
- Les éventuels frais de livraison et le total sont affichés avant la commande ; aucun frais de service YooMarkeet n’est ajouté en V1.
- L’heure et les modalités finales apparaissent comme confirmées uniquement après validation de la commande par la boutique.
- L’acheteur, le vendeur concerné et les autres rôles ont des vues strictement limitées.
- Les tests vérifient le rappel à 24 heures pour une commande sans réponse, l’information de l’acheteur à 48 heures, le maintien de la commande et de sa réservation, l’absence d’annulation/libération automatique et l’accès proposé au support.
- Une demande d’annulation peut être déposée jusqu’à la remise effective. La boutique reçoit un rappel après 24 heures et répond sous 48 heures ; une absence de réponse ne provoque ni annulation ni libération automatique, maintient la commande et le stock en attente et invite l’acheteur à contacter le support.
- Une annulation acceptée avant remise passe la commande à « annulée » et libère le stock réservé/alloué ; un refus est motivé, historisé et notifié, et la commande poursuit son état opérationnel.
- Après remise, aucune annulation n’est traitée dans le workflow de commande ; les retours/remboursements éventuels suivent la politique du vendeur et les règles applicables, hors plateforme et sans mouvement financier YooMarkeet.
- Un refus de commande exige un motif ; avec le motif « autre », la boutique peut ajouter un message libre facultatif. Le motif et le message éventuel sont communiqués à l’acheteur concerné et historisés, sans être divulgués aux autres membres d’un groupe. La réservation est libérée uniquement au refus effectif.
- Les tests couvrent les cinq catégories de refus confirmées, l’obligation de choisir un motif et le message libre facultatif pour « autre » ; les informations de refus sont historisées et, pour une commande groupée, visibles uniquement par l’acheteur concerné.
- Une modification proposée par la boutique ne s’applique pas sans l’accord de l’acheteur.
- Les tests vérifient qu’une demande d’annulation est possible jusqu’à la remise effective, que la boutique reçoit un rappel après 24 heures et doit répondre sous 48 heures, que l’absence de réponse conserve la demande, l’état de commande et le stock sans annulation automatique, et que l’acheteur est orienté vers le support.
- Les tests vérifient qu’une annulation acceptée avant remise annule la commande et libère une seule fois la quantité réservée/allouée ; qu’un refus exige un motif, est historisé/notifié et maintient l’état opérationnel ; et qu’après remise le workflow ne permet plus l’annulation.
- Les tests vérifient que les retours/remboursements après remise restent hors plateforme et qu’aucun mouvement financier n’est déclenché par YooMarkeet.
- Les tests vérifient que les commandes en cours empêchent la fermeture effective du compte acheteur et de la boutique concernée jusqu’à leur résolution, sans supprimer ni annuler automatiquement les commandes ; les historiques conservés restent accessibles aux rôles autorisés.
- Le parcours de commande et ses transitions sont testés de bout en bout.

### Clôture du bloc 7

- Bloc 7 clôturé explicitement par le client le 16/11/2026, avec les reports déjà approuvés. Cette clôture autorise l'analyse et la proposition d'architecture du bloc 8, pas son implémentation sans validation.
- Dernière suite complète rapportée : 351 tests Rails / 2 620 assertions et 11 tests système / 125 assertions réussis ; RuboCop, Brakeman, audits des dépendances et Zeitwerk réussis. Après l'ajout de la conservation des refus définitifs : 38 tests ciblés / 255 assertions réussis, RuboCop ciblé, Brakeman et Zeitwerk réussis ; la suite complète n'a pas été relancée après cet ajout.
- Conservation des commandes refusées validée le 16/11/2026 et implémentée : anonymisation des données personnelles 5 ans après le refus définitif, suspendue en cas de litige, selon la matrice.
- Les intégrations professionnelles et groupées restent aux blocs 9 à 11 ; les modifications avancées des modalités de remise relèvent du bloc 8. Le report des alertes aux seuls collaborateurs autorisés vers le bloc 13 est validé depuis la clôture du bloc 6 et demeure un critère obligatoire de ce bloc.
- Le checkout reste bloqué en production. La clôture du bloc 7 ne vaut pas validation des gates de lancement : adresse support vérifiée, import officiel des communes, contrôle de confidentialité des journaux, inventaire des unités approuvé et sauvegarde vérifiée. Leur validation explicite et une modification revue du garde-fou de production restent nécessaires avant activation.
- La revue juridique et comptable reste un contrôle final avant livraison et mise en production.

---

## Bloc 8 — Retrait, livraison et planification

### Décisions validées le 16/11/2026

- Architecture individuelle approuvée ; implémentation du seul bloc 8 autorisée. Le bloc 9 attend la clôture explicite du bloc 8.
- Les frais contractuels restent inchangés lors d'un changement de remise ; toute modification financière exige un consentement distinct.
- Correction explicitement validée : retrait vers livraison depuis « prête », uniquement après accord acheteur, avec retour atomique « en préparation », historique et notifications aux personnes concernées. L'action « en livraison » est obligatoire avant remise ; stock, frais et règlement inchangés.
- Comportement existant précisé : livraison vers retrait avant expédition conserve l'état acceptée/en préparation, puis exige le passage « prête ». Le client valide explicitement le blocage du changement retrait/livraison après expédition, y compris pour une proposition antérieure. Contact individuel possible pour convenir d'une solution, sans modification ni annulation automatique.
- Verrouillage cohérent avec le bloc 7 ; test PostgreSQL de concurrence sur la dernière place. Heure finale dans le créneau cible et contrôle d'obsolescence avant application.
- Les modalités initiales restent en vigueur pendant l'attente ou après refus. Une impossibilité donne lieu au contact individuel des acheteurs concernés, sans réaffectation ni annulation automatique.
- Report SMS validé vers le bloc 12, comme critère obligatoire : numéro vérifié, consentement et intégration du prestataire.
- Les parcours groupés restent reportés aux blocs 10–11 selon les décisions déjà approuvées ; le checkout reste bloqué en production jusqu'à validation explicite des gates de lancement.

### État technique vérifié à la clôture du 16/11/2026

- Parcours individuel implémenté : consignes figées, protection des configurations engagées, propositions motivées, accord/refus/retrait explicites, historique, notifications privées et e-mails. Les frais, montants, règlements et stocks ne changent pas lors d'une révision de remise.
- Acceptation atomique avec contrôle de révision et de snapshot, heure finale dans `[début, fin[`, contrôle de disponibilité du créneau cible et transfert unique de place. Deux accords concurrents, un accord contre une soumission et le rejeu concurrent sont testés sur PostgreSQL.
- Une attente ne réserve aucune place cible et ne libère pas la place initiale. Un changement d'heure dans le même créneau déjà occupé ne consomme aucune place supplémentaire, même si ce créneau est fermé aux nouvelles commandes. Depuis « prête », un changement retrait vers livraison accepté remet atomiquement la commande « en préparation » ; l'expédition reste obligatoire avant remise. Après expédition, les interfaces expliquent le blocage du changement de modalité et le contact individuel ; aucune proposition antérieure de changement de modalité ne peut contourner le contrôle serveur. Un changement de lieu ou d'heure dans la même modalité reste possible avec consentement.
- Contact individuel d'incident accessible depuis chaque commande ; les commandes concernées sont consultables par créneau. Aucun changement ni annulation automatique. Les informations personnelles des propositions et contacts sont anonymisées avec la commande, sous les suspensions pour litige existantes.
- Dernières vérifications après clarification du blocage après expédition : 374 tests Rails / 2 897 assertions ; 11 tests système / 150 assertions, tous réussis. RuboCop : 324 fichiers sans infraction (puis contrôle du sélecteur système corrigé) ; Brakeman : aucun avertissement ; audits Bundler/Importmap : aucune vulnérabilité ; Zeitwerk réussi (avertissement habituel sur les aperçus mailers hors eager loading).
- Contrôles après expédition : explication visible côté vendeur et acheteur, options incompatibles et bouton d'acceptation masqués ; deux tentatives HTTP d'accepter une proposition antérieure sont refusées sans mutation de la commande, du stock, de l'occupation ou de l'historique. Une nouvelle proposition incompatible est également refusée avec un message explicite. Contact individuel et e-mail toujours possibles ; une proposition antérieure dans la même modalité reste acceptée sous les contrôles existants. Le scénario mobile vérifie l'affichage et le contact par clics réels.
- Tests de correction : absence d'effet avant accord/refus, retour atomique et rollback après échec de résolution, expédition obligatoire, préservation du stock/frais/règlement, concurrence sur la dernière place depuis « prête », rejeu concurrent et notifications privées/e-mails aux deux parties. Le changement inverse avant expédition et le rejet après expédition sont couverts comme comportements existants.
- Parcours mobile par clics réels vérifié ; versions effectivement ouvertes : Chromium et ChromeDriver 149.0.7827.196. Les tests système ont été exécutés séparément de la suite Rails.
- Migration additive appliquée uniquement à la base de test. Aucune intervention en production. Le bloc 8 est clôturé explicitement par le client ; seule l'analyse du bloc 9 est autorisée avant validation de son architecture.

### Objectif

Coordonner les modalités de remise choisies par le vendeur et par le groupe.

### Travaux

- En V1, permettre à la boutique de configurer ses modalités de retrait/livraison, les points associés, créneaux, frais et consignes ; l’acheteur sélectionne une option disponible lors de la commande individuelle.
- Après validation d’une commande par la boutique, enregistrer et communiquer au client l’heure et les modalités finales de remise.
- Permettre au vendeur de définir et modifier les points de retrait/livraison et de confirmer les modalités de remise.
- Pour chaque livraison groupée, le vendeur définit le jour et propose/confirme une plage horaire ; l’administrateur du groupe choisit un seul lieu commun parmi les points préalablement acceptés par le vendeur.
- Rattacher à cette livraison commune les commandes individuelles du groupe concernées, sans les fusionner et sans exposer leur contenu aux autres membres.
- Permettre au vendeur de configurer, pour chaque point ou tournée, une heure de clôture et une capacité maximale en nombre de commandes individuelles. Une fois l’heure passée ou la capacité atteinte, bloquer l’ajout de commandes à cette tournée et proposer les autres options disponibles ; ne jamais réaffecter automatiquement une commande déjà soumise sans l’accord de l’acheteur.
- Définir comment le vendeur ouvre/clôture les commandes pour une tournée, confirme les modalités finales et gère un incident ou une modification après confirmation.
- Pour modifier un lieu ou un créneau après confirmation, exiger une proposition de la boutique avec motif et nouvelles modalités ; conserver les modalités initiales tant que chaque acheteur concerné n’a pas accepté. Pour un groupe, faire choisir le nouveau lieu à l’administrateur parmi les lieux acceptés par la boutique, puis recueillir l’accord de chaque acheteur concerné. Historiser et notifier tout changement accepté.
- Pour une commande individuelle, un refus ou l’absence de réponse laisse les modalités initiales inchangées. Pour une livraison groupée, appliquer le nouveau lieu commun uniquement après l’accord de tous les acheteurs concernés ; un refus ou une absence de réponse laisse le lieu initial en vigueur pour tout le groupe, sans application partielle. Si la boutique ne peut plus assurer les modalités initiales, elle contacte individuellement les personnes concernées pour convenir d’une solution ; aucune modification ni annulation automatique.
- Afficher les modalités avant confirmation et conserver dans chaque commande individuelle les informations de livraison applicables, y compris le rattachement à la livraison commune du groupe.

### Critères de clôture

- Les options proposées correspondent à la boutique, au client et à la commande.
- Le parcours individuel permet le choix d’un point configuré par la boutique ; l’heure et les modalités finales ne sont confirmées qu’après validation de la commande par celle-ci.
- Les commandes d’un même groupe pour une tournée partagent un lieu commun choisi par l’administrateur du groupe et validé par la boutique, ainsi qu’un jour/créneau défini par le vendeur, sans fusionner les commandes ou les payeurs.
- Le client est informé des modalités de la livraison commune et de tout changement confirmé ; les changements sont historisés et communiqués dans l’application et par e-mail.
- Pour tout changement confirmé de lieu ou de plage horaire, notifier les membres ayant une commande concernée dans l’application et par e-mail ; offrir le SMS uniquement sur numéro vérifié avec consentement.
- Les tests vérifient que le changement proposé ne s’applique pas avant l’accord des acheteurs concernés, que les modalités initiales restent actives jusque-là, que le refus ne modifie pas la commande et que chaque acceptation est historisée et notifiée. Pour une livraison groupée, vérifier le choix du nouveau lieu par l’administrateur parmi les options acceptées par la boutique et l’accord individuel des acheteurs concernés.
- Les tests vérifient qu’un refus ou une absence de réponse maintient les modalités initiales et qu’un changement de lieu groupé n’est appliqué qu’avec l’accord de tous, sans effet partiel ; en cas d’impossibilité matérielle, aucune modification ou annulation n’est automatique et les personnes concernées sont contactées.
- Les tests vérifient la clôture à l’heure configurée, le blocage quand la capacité est atteinte, la préservation des commandes déjà soumises et l’absence de réaffectation automatique sans accord de l’acheteur.
- Les tests vérifient la revalidation au moment de la soumission : si la capacité est atteinte ou l’heure limite dépassée entre la sélection et la confirmation, aucune commande ni réservation de stock n’est créée, aucun règlement n’est marqué et l’acheteur peut choisir une option disponible puis confirmer à nouveau.

---

## Bloc 9 — Professionnels, commandes B2B et documents

### Autorisation et dépendances au 16/11/2026

- Bloc 8 clôturé explicitement par le client avec les reports déjà approuvés : intégrations groupées aux blocs 10–11, SMS obligatoire au bloc 12 (numéro vérifié, consentement et prestataire), alertes aux collaborateurs autorisés au bloc 13.
- Clôture fondée sur les derniers résultats rapportés : 374 tests Rails / 2 897 assertions, 11 tests système / 150 assertions, RuboCop, Brakeman, audits des dépendances et Zeitwerk réussis.
- Architecture du bloc 9 validée et implémentation incrémentale autorisée explicitement par le client.
- **Bloc 9 clôturé explicitement par le client le 16/11/2026**, avec report validé des permissions collaborateurs au bloc 13. Le bloc 10 est autorisé à l'analyse et à l'architecture uniquement ; son implémentation nécessite une validation explicite distincte.
- Le client confirme le périmètre documentaire complet et valide le report au bloc 13 de la vérification des permissions des collaborateurs pour les fiches professionnelles, contacts et brouillons. Ce contrôle n'est ni livré ni testé au bloc 9 ; il est obligatoire pour la clôture du bloc 13.
- Les propositions de conservation à 36 mois pour les prospects sans commande et à 12 mois après abandon restent sans validation : aucune activation ni entrée dans la configuration avant arbitrage explicite.
- Le checkout reste bloqué en production. Les gates restent distincts : adresse support vérifiée, import officiel des communes, contrôle des journaux, inventaire des unités approuvé et sauvegarde vérifiée. La clôture du bloc 8 ne les valide pas.
- Les contrôles juridiques et comptables restent à la fin du projet, avant livraison et mise en production ; aucune facture définitive avant validation comptable.

### Premier incrément du bloc 9 — implémenté et vérifié

- Fiches professionnelles, contacts à plusieurs fonctions, adresses et conditions commerciales/règlement, archivage et historique auteur/date/noms des champs modifiés. Les adresses de fiche ne remplacent jamais silencieusement le point de remise choisi et consenti.
- Trois permissions nominatives indépendantes : commander, consulter ses propres bons de livraison, accéder aux brouillons de facturation. L'attribution est explicite par le vendeur à un compte personnel actif à l'adresse principale vérifiée ; aucune attribution automatique par fonction ou correspondance avec l'e-mail d'un contact. La dernière permission est préparée mais n'ouvre encore aucune route de facturation.
- Le contexte professionnel du panier est explicite et revalidé avant récapitulatif et soumission. Les tarifs professionnels réutilisent les règles existantes, sans cumul supplémentaire. Un changement de conditions ou de destinataire invalide un ancien accord ; révocation/archivage bloque une nouvelle commande. La révocation n'efface pas l'historique personnel des commandes existantes.
- Chaque commande reste personnelle, avec son règlement et sans visibilité sur les commandes des autres contacts. Migration additive, aucune requalification ni génération rétroactive pour les commandes historiques.
- Les contacts commande/réception/facturation choisis sont copiés dans le récapitulatif signé et conservés dans la commande puis le bon ; changer ou archiver une fiche ne réécrit pas ces destinataires. Aucun envoi automatique ni droit d'accès supplémentaire au contact sélectionné.
- Bon créé une seule fois dans la transaction de remise effective, avec lignes, quantités, montants historiques, modalités effectives et destinataires ; un échec annule aussi la remise et son mouvement de stock. Vue HTML paginée imprimable portant **BROUILLON — NON ÉMIS**, numéro interne sans numérotation fiscale, totaux explicitement globaux et indication des pages.
- Les instantanés opérationnels du bon suivent la conservation déjà validée de la commande (5 ans après remise, suspension pour litige) ; aucune durée nouvelle n'est activée pour les fiches professionnelles ni pour les futurs brouillons abandonnés.
- À l'issue de ce premier incrément restaient à implémenter : sélection mensuelle, préparations détaillées, versions/états, concurrence documentaire et PDF. Leur réalisation est décrite ci-dessous ; aucun report de ces travaux n'a été appliqué. Le workflow actuel remet la totalité des lignes de chaque commande : aucun mécanisme de livraison partielle n'est inventé dans ce bloc.
- Toute production documentaire reste **BROUILLON — NON ÉMIS** jusqu'à validation comptable finale (mentions, taxes, numérotation, émission, conservation et exports). Aucun montant fiscal nouveau n'est inventé.
- Vérifications finales de cet incrément : **386 tests Rails / 3 028 assertions**, **12 tests système / 164 assertions**, aucun échec, erreur ou test ignoré. Le nouveau parcours mobile à 375 px utilise des clics réels : fiche vendeur, habilitation explicite, choix du contexte et des destinataires, commande au tarif professionnel puis consultation du bon après modification du contact source. Concurrence réelle sur la dernière place entre acheteurs professionnels, refus des accès inter-boutiques/inter-comptes, révocation, rollback documentaire et anonymisation à échéance/suspension testés.
- RuboCop : **349 fichiers**, aucune infraction ; Brakeman : aucun avertissement ; Bundler Audit et Importmap Audit : aucune vulnérabilité connue signalée ; Zeitwerk réussi (réserve habituelle sur les aperçus de mailers non eager-loadés). Le lanceur Selenium émet toujours un avertissement de détection d'un autre Chrome installé ; les tests utilisant explicitement `/usr/bin/chromium-browser` passent. La migration additive n'a été appliquée qu'en test ; aucune migration, purge ou activation du checkout en production.

### Conservation proposée — NON VALIDÉE, aucune purge activée

- Fiche professionnelle **n'ayant jamais eu de commande** : proposer 36 mois après la date réelle de la dernière demande individualisée, réponse qualifiée ou échange bilatéral documenté sur une fourniture/conditions/remise ; création de fiche si aucun tel échange n'a eu lieu. Connexion, consultation, prospection sans réponse, ouverture d'e-mail, génération/téléchargement, archivage ou modification technique ne comptent pas. Une future trace devrait porter catégorie, date réelle, auteur et référence de preuve restreinte ; aucun mécanisme de suivi de ces interactions n'est activé.
- À l'échéance proposée : fiche de prospection et ses contacts/fonctions, adresses de livraison/facturation, consignes, habilitations et copies propres ; jamais le compte personnel ni ses autres accès. Archivage sans redémarrage du délai. Les fiches avec un historique de commande ne deviennent pas des prospects « sans commande » lorsque les sources sont anonymisées. Règle des traces d'audit associées à arbitrer.
- Préparation abandonnée : proposer 12 mois après son événement **explicite** d'abandon (pas dernière génération/consultation), puis suppression de la préparation et de **toutes ses versions générées**, instantanés personnels, PDF/copies de travail applicatives et liens de sélection. Aucun fichier PDF serveur durable n'est actuellement stocké ; les téléchargements externes ne peuvent pas être effacés à distance. Une inactivité n'est pas un abandon automatique et le rejeu de l'abandon ne déplace pas son horodatage.
- Ne supprimer par cette règle aucune commande, aucun bon source, justificatif de règlement, document définitif futur ou autre préparation indépendante. Suspension proposée en cas de litige/obligation documentée sans remise à zéro du délai ; détails et traces résiduelles à approuver. Les 10 ans des factures émises ne s'appliquent pas automatiquement aux brouillons.
- Ces deux propositions nécessitent l'accord explicite du client et la revue juridique/comptable finale. Aucune durée ni tâche de purge correspondante n'est ajoutée à la configuration active.

### Second incrément documentaire — implémenté et vérifié

- Préparation par client/boutique et mois de **remise effective en heure de Paris**, avec bornes inclusives/exclusives testées, y compris changement d'heure. Sélection manuelle paginée ou action explicite sur tous les bons disponibles du mois, sans ignorer les doublons d'une sélection manuelle.
- `InvoiceDraft`, sélections `InvoiceDraftDelivery`, versions immuables `InvoiceDraftVersion` et événements auteur/date. Les lignes détaillées sont conservées dans l'instantané JSONB de chaque version, selon le pattern du bon, sans table de lignes redondante.
- Séparation des états de travail `preparing`, `generated`, `abandoned` (AASM) et des futurs états fiscaux : aucun état émis/envoyé/payé/en retard ne simule une émission comptable non validée.
- Index unique partiel : un bon ne peut appartenir qu'à **une préparation active**. Préparation et génération rejouables par clé ; versions successives séquentielles, aucune réécriture financière. Abandon explicite idempotent : libération de la sélection, conservation des archives ; changer de sélection exige une nouvelle préparation explicite après abandon.
- Transactions/verrous : acteur → session → boutique → préparation → bons par identifiant stable. Le verrou boutique synchronise aussi l'anonymisation déjà existante des commandes avec les générations : les copies personnelles de chaque source sont retirées dans toutes les versions à sa propre échéance, sous son litige, sans suppression nouvelle des préparations.
- Totaux issus exclusivement des bons historiques : somme des montants de lignes déjà arrondis, puis frais **une fois par bon** ; ni catalogue actuel, ni nouvel arrondi global, ni taxes inventées. Destinataires originaux conservés même après modification/archivage de contact.
- Vendeur propriétaire seulement pour préparer/générer/abandonner. Consultation HTML/PDF acheteur avec permission de facturation indépendante **et propriété personnelle de toutes les commandes sources** ; préparation multi-comptes réservée au vendeur. Commander ou consulter un bon ne confère pas l'accès aux brouillons et réciproquement. Aucun envoi automatique aux contacts.
- PDF complets pour **bons et chaque version de préparation**, pas seulement page HTML courante ; pagination et **BROUILLON — NON ÉMIS sur chaque page**. Routes privées, mêmes contrôles que HTML, `no-store`, aucun stockage public ni fichier serveur permanent. Police DejaVu livrée avec licence ; erreur explicite si caractère non représentable, jamais substitution silencieuse.
- Prawn **2.5.0**, PDF::Reader **2.16.0** pour les tests ; TTFunk **1.8.0** impose BigDecimal `~> 3.1`, résolu en **3.3.1** au lieu de 4.1.3. Cette modification transitive nécessaire est verrouillée et doit être couverte par toutes les régressions monétaires/arrondis avant bilan final. Aucune autre dépendance préexistante changée.
- Le client a validé le report au bloc 13 des vérifications des permissions des collaborateurs sur les fiches professionnelles, contacts et brouillons ; rôles inexistants, contrôle non réalisé au bloc 9. Les exports PDF sont fournis, mais mentions/taxes/numérotation/émission/conservation et colonnes des futurs exports comptables restent explicitement à la revue finale prévue. Aucun report nouveau vers le bloc 10.

### Tableau des critères du bloc 9 — bilan technique au 16/11/2026

| Critère | Preuve / tests | Résultat et éléments non vérifiables |
| --- | --- | --- |
| Vendeur limité à ses fiches professionnelles et contacts nécessaires | [Contrôleurs professionnels](test/controllers/professional_customers_controller_test.rb) : vendeur, autre boutique, contact sans compte habilité, compte non vérifié, attribution explicite et révocation ; clés étrangères composites tenant | Vérifié pour les rôles existants. La fonction du contact n'accorde aucun accès. Contrôle des permissions collaborateurs sur fiches, contacts et brouillons **reporté au bloc 13 avec accord client**, non livré ni vérifié ici. |
| Documents liés aux éléments effectivement livrés, avec traçabilité | [Commandes professionnelles](test/services/professional_order_test.rb), [workflow documentaire](test/services/invoice_draft_workflow_test.rb) : bon lié à l'événement de remise, instantanés originaux des destinataires, versions/événements auteur/date, échec tardif et rollback | Vérifié dans le workflow de remise totale existant. Aucune commande historique requalifiée et aucun bon rétroactif. Pas de nouvelle règle de livraison partielle. |
| Préparation mensuelle, génération et suivi détaillé depuis les livraisons : quantités, prix, totaux | [Workflow documentaire](test/services/invoice_draft_workflow_test.rb) : bornes du mois Paris/changement d'heure, sélection client/mois, somme de plusieurs bons, frais une fois par bon, modifications du catalogue/contact sans effet, états et versions successives | Vérifié : preparing/generated/abandoned seulement. Pas d'état fiscal « émise/envoyée/payée/en retard » présenté comme acquis. |
| Absence de double inclusion d'un bon ; concurrence et rejeux | [Concurrence documentaire](test/services/invoice_draft_concurrency_test.rb), workflow et contrainte PostgreSQL : deux préparations sur le même bon, retries, générations simultanées, génération/abandon et génération/anonymisation | Vérifié avec connexions/threads distincts et index unique partiel. Une seule inclusion active ; abandon libère une fois sans effacer sources/versions. Les versions d'une préparation ne sont pas plusieurs facturations. |
| Autorisations et isolation des factures entre boutiques/comptes | [HTTP documentaire](test/controllers/invoice_drafts_controller_test.rb) : HTML/PDF, autre boutique, autre compte, préparation multi-comptes, révocation, accès commande/livraison distincts | Vérifié. Permission de facturation indépendante et propriété personnelle de toutes les commandes sources ; sinon vendeur seulement. |
| Génération PDF complète et mention « BROUILLON — NON ÉMIS » sur chaque version | [PDF relus par parseur](test/services/draft_document_pdf_test.rb) : documents multipages, dernière ligne, accents/œ, prix/totaux et référence de version sur chaque page ; [navigateur mobile](test/system/professional_orders_test.rb) : clic réel de téléchargement, fichier effectivement reçu et relu | Vérifié pour bons et préparations. HTML paginé mais PDF complet. Aucun fichier serveur permanent/public. Caractères absents de la police : erreur explicite testée, HTML conservé, génération annulée, pas de remplacement silencieux. |
| Validation comptable/fiscale et des exports expressément réservée à la fin ; aucune facture définitive | Marquage HTML/PDF et états de travail testés ; tâche de revue finale conservée dans ce plan | Revue **non effectuée** : taxes, mentions, numérotation fiscale, émission, règles comptables/conservation et colonnes d'export à faire valider avant livraison/production. Le PDF de travail n'est pas une facture définitive. |
| Conservation des sources et de leurs copies, sans activer les propositions nouvelles | [Workflow documentaire](test/services/invoice_draft_workflow_test.rb) et concurrence : échéance de commande, suspension pour litige, anonymisation de toutes les versions, montants conservés, aucune suppression de fiche/source | Règle opérationnelle existante vérifiée. **36 mois prospect / 12 mois abandon : proposés, non validés, non activés.** Définitions et sort des contacts/adresses/versions détaillés dans [la matrice](MATRICE_CONSERVATION.md). |
| Non-régression et production bloquée | Suites Rails/navigateur et contrôles ci-dessous ; garde production inchangée | Bloc 10 non commencé. Aucune migration/purge/activation en production. Les cinq gates de lancement restent distincts et non validés par ce bilan. |

**Vérifications finales après les dernières modifications de code :**

- `PARALLEL_WORKERS=1 bin/rails test` : **408 tests, 3 332 assertions**, aucun échec/erreur/test ignoré.
- `CHROME_BIN=/usr/bin/chromium-browser CHROME_NO_SANDBOX=1 PARALLEL_WORKERS=1 bin/rails test:system` : **13 tests, 183 assertions**, aucun échec/erreur/test ignoré. Exécution séquentielle après Rails, pas de concurrence entre suites sur la base de test.
- RuboCop : **369 fichiers**, aucune infraction ; Brakeman : **0 avertissement** ; Bundler Audit / Importmap Audit : aucune vulnérabilité connue signalée ; Zeitwerk et `git diff --check` réussis.
- Filtrage des instantanés de documents dans les paramètres et logs SQL ajouté et testé avec génération effective ; les vérifications Rails/proxy/hébergement/observabilité de production restent un gate séparé.
- Limites d'environnement : avertissement Selenium sur la détection d'un autre Chrome installé, sans échec avec le binaire explicitement choisi ; avertissement Rack::Test sur un futur gel de chaînes et réserve Zeitwerk habituelle sur les aperçus de mailers non eager-loadés. Le test de téléchargement place son répertoire temporaire dans le projet pour être visible du navigateur Snap ; il le nettoie après relecture du fichier.
- Les deux migrations additives documentaires n'ont été appliquées qu'en **test**. Aucune opération de production. La clôture du bloc 9 a été accordée explicitement par le client ; elle n'autorise pas à elle seule l'implémentation du bloc 10.

### Objectif

Gérer les clients professionnels, leurs contacts et le suivi commercial sans présumer des règles comptables non validées.

### Travaux

- Gérer les fiches professionnelles et plusieurs contacts (commande, réception, comptabilité, facturation).
- Associer les conditions commerciales, adresses et instructions autorisées.
- Relier commandes, livraisons, bons de livraison et documents au client concerné.
- Préparer les bons de livraison et les factures détaillées à partir des livraisons ; permettre leur génération et le suivi de leurs états dans YooMarkeet.
- Reporter à la fin du projet la validation comptable et fiscale des factures (numérotation, taxes, mentions, règles d’émission et conservation) et des exports de documents (colonnes exactes et règles comptables). Présenter alors les parcours et exemples au comptable ; aucun document ne doit être présenté comme facture définitive avant validation. Les préparations et générations intermédiaires restent des brouillons clairement identifiés.
- Restreindre les données professionnelles à la boutique concernée et à ses collaborateurs explicitement autorisés.

### Critères de clôture

- Un vendeur n’accède qu’à ses clients professionnels et aux contacts nécessaires.
- Les documents correspondent aux éléments livrés et sont traçables.
- La préparation, la génération et le suivi des factures détaillées sont testés à partir des livraisons, notamment pour les quantités, prix et totaux.
- Les tests vérifient les autorisations et l’isolation des factures entre boutiques.
- La validation comptable des règles fiscales, mentions, numérotation, émission, conservation et colonnes des exports de documents est inscrite comme tâche en attente pour la fin du projet. Aucune facture définitive n’est émise avant validation ; les brouillons sont clairement identifiés.

---

## Bloc 10 — Groupes, membres et administration de groupe

**Statut : bloc 10 clôturé explicitement par le client le 16/11/2026, avec les reports déjà validés. Le bloc 11 reste non commencé et nécessite une autorisation distincte.**

### Décisions et reports validés

- Un groupe peut rester en constitution avant l'acceptation du principal ; un groupe actif possède toujours exactement un principal ayant accepté. La suspension de sécurité retire immédiatement ses droits sans anticiper le transfert de sa désignation ; le suppléant éventuel assure la continuité selon ses droits. Le remplacement reste atomique à l'acceptation du nouveau principal.
- Les invitations utilisent des jetons opaques à usage unique ; seul leur vérificateur est stocké. Le secret brut ne figure ni dans les journaux ni dans les jobs.
- La confirmation écrite conservable et les champs déjà prévus ci-dessous suffisent : aucun justificatif supplémentaire n'est exigé. La conservation de cette preuve reste à arbitrer ; aucune durée ni purge propre à ces preuves n'est configurée avant validation.
- Report validé au bloc 12 : la messagerie n'est pas implémentée au bloc 10 et les tests sur de vrais anciens et nouveaux messages après départ ou exclusion restent obligatoires au bloc 12. Le bloc 10 doit néanmoins révoquer et tester immédiatement l'appartenance et les droits du groupe.
- Reports déjà validés au bloc 11 : rattachement des commandes individuelles à la livraison commune et consentements pour les changements de remise groupée, avec leurs tests d'intégration. Ils ne sont pas considérés comme livrés ni testés au bloc 10.
- Le checkout reste bloqué en production ; les revues comptable et juridique restent prévues en fin de projet.

### Objectif

Créer et administrer des groupes d’acheteurs liés à une boutique, avec des droits distincts.

### Travaux

- Permettre les deux parcours confirmés : création par le vendeur après accord de l’entreprise ou du collectif, ou demande du représentant acceptée ou refusée par le vendeur, sans approbation supplémentaire de l’administrateur global.
- Inviter le principal ou le suppléant par e-mail avec une invitation nominative liée au groupe et au rôle, à usage unique et valable 24 heures ; activer les droits de gestion seulement après acceptation avec un compte personnel et une adresse e-mail vérifiée. Permettre le renvoi après expiration et la révocation d’une invitation en attente.
- Autoriser le principal à inviter le suppléant ; en cas d’indisponibilité du principal, autoriser le vendeur à l’inviter après accord de l’entreprise ou du collectif, en traçant l’accord et l’action.
- Prévoir exactement un administrateur principal accepté pour tout groupe actif et un suppléant facultatif, chacun avec son compte ; permettre au suppléant de gérer les invitations, membres et informations du groupe en cas d’absence du principal.
- Pour remplacer le principal, faire recueillir et consigner par le vendeur l’accord de l’entreprise ou du collectif, puis inviter la personne désignée. Maintenir les droits de l’ancien principal jusqu’à l’acceptation par le nouveau, sauf suspension nécessaire pour sécurité ; effectuer et historiser le transfert à l’acceptation et informer les personnes concernées. En cas de suspension, le suppléant éventuel assure la continuité selon ses droits.
- Exiger une confirmation écrite conservable d’un représentant avant une invitation initiée par le vendeur ; consigner le groupe, le représentant et son rôle, la personne et le rôle désignés, la date et le canal. Pour l’ajout d’un suppléant, informer le principal, l’invité et le vendeur, sans notifier les membres ordinaires. Pour le remplacement du principal après acceptation, informer l’ancien et le nouveau principal, le suppléant éventuel, le vendeur et les membres, sans exposer la preuve de consentement.
- Gérer les liens d’invitation envoyés par l’administrateur du groupe et l’adhésion après acceptation par le membre ; chaque lien est nominatif, à usage unique, valable 24 heures, révocable, limité au compte destinataire et stocké sous forme non réversible/non journalisée. Ne permettre un nouvel envoi qu’après expiration, au plus une fois par destinataire et par groupe sur 24 heures, et limiter chaque administrateur à cinq invitations sur toute période de 24 heures ; une invitation en attente ne peut être renvoyée avant expiration mais peut être révoquée à tout moment.
- Permettre l’adhésion par invitation valide sans approbation supplémentaire du vendeur.
- Permettre les adhésions simultanées à plusieurs groupes ; le départ d’un groupe ne modifie pas les accès aux autres. L'isolation des conversations sera implémentée et testée au bloc 12.
- Permettre au membre de quitter le groupe ; autoriser l’administrateur du groupe à retirer un membre avec motif et notification. Révoquer immédiatement son appartenance et ses droits ; le retrait d'accès à toute la conversation, anciens et nouveaux messages compris, relève du bloc 12.
- Limiter l’administrateur de groupe à son groupe ; ne pas lui conférer les droits vendeur.
- Permettre à l’administrateur du groupe de choisir et mettre à jour le lieu commun parmi ceux acceptés par le vendeur, avec communication aux membres et au vendeur.
- En V1, rattacher la livraison commune aux commandes individuelles des membres sans fusionner leurs paniers, leurs commandes ou leurs paiements.
- Conserver l’historique de commande privé du membre sortant dans son compte. Les autres membres actifs conservent les échanges du groupe auxquels ils ont accès.
- Tracer les changements avec ancienne/nouvelle valeur, auteur et date ; ne pas inscrire l’adresse IP dans l’audit métier par défaut.

### Critères de clôture

- Un groupe est toujours associé à la boutique autorisée et un vendeur ne voit que ses groupes.
- Les tests vérifient qu'un groupe en constitution peut exister avant acceptation, qu'un groupe actif possède exactement un principal accepté et que la suspension de sécurité ne maintient aucun droit suspendu.
- Les tests couvrent les deux parcours, le refus par le vendeur, l’absence d’activation des droits avant acceptation et vérification de l’adresse, ainsi que leur limitation au groupe concerné.
- Les tests d’invitation des administrateurs couvrent le destinataire, le groupe et le rôle visés, l’expiration à 24 heures, la réutilisation et la révocation, le renvoi après expiration et l’absence de droits avant acceptation.
- Les tests vérifient l’invitation du suppléant par le principal et, en cas d’indisponibilité de celui-ci, par le vendeur après accord, le refus aux autres personnes ainsi que la trace de l’accord et de l’action du vendeur.
- Les tests vérifient qu’une invitation initiée par le vendeur est impossible sans consentement écrit enregistré, que la trace contient le groupe, le représentant et son rôle, la personne et le rôle désignés, la date et le canal, et que les notifications d’ajout du suppléant ou de remplacement du principal sont envoyées aux destinataires convenus sans divulguer les éléments de consentement.
- Une invitation valide permet au destinataire de rejoindre le groupe sans validation supplémentaire du vendeur ; une invitation expirée, déjà utilisée, révoquée ou destinée à une autre personne est refusée.
- Les tests des invitations de membres vérifient l’impossibilité de renvoyer une invitation encore valide, la révocation à tout moment, le renvoi après expiration, la limite d’une nouvelle invitation par destinataire et par groupe sur 24 heures et le maximum de cinq invitations par administrateur sur 24 heures.
- L’administrateur de groupe ne peut consulter ni les détails, ni les montants, ni les règlements des commandes individuelles des membres.
- Les tests vérifient les droits du principal et du suppléant, leur limitation au groupe, l’absence d’accès aux commandes individuelles, ainsi que le remplacement du principal après accord et la traçabilité des changements.
- Les tests de remplacement couvrent l’accord requis, le maintien des droits avant acceptation, le transfert et son historique, les notifications, ainsi que la suspension sans attendre pour motif de sécurité et les droits du suppléant.
- Les membres conservent leurs commandes personnelles après leur départ.
- Le départ volontaire et le retrait par l’administrateur avec motif et notification sont testés, sans altérer les commandes personnelles existantes.
- Les tests vérifient la révocation immédiate de l'appartenance et des droits après départ ou exclusion, ainsi que l'accès conservé aux commandes personnelles existantes. Les tests sur les anciens et nouveaux messages réels sont reportés au bloc 12.
- Les permissions, admissions et sorties sont couvertes par des tests d’isolation et d’autorisation.
- Les tests couvrent les adhésions simultanées et le départ d’un seul groupe sans perte des droits dans les autres ; l’isolation des conversations réelles est reportée au bloc 12.

### État d’implémentation et vérifications au 16/11/2026

**Bilan technique ayant servi à la clôture explicite du bloc 10 par le client le 16/11/2026. Le bloc 11 n’est pas commencé.**

| Critère | Preuve / résultat actuel |
| --- | --- |
| Isolation boutique, parcours de demande et suivi de son état | Les demandes acheteur sont limitées à leur auteur ; le vendeur ne voit que celles de sa boutique. Acceptation/refus et consultation de l’état sont couverts par [les tests groupes](test/controllers/groups_controller_test.rb) et [le workflow](test/services/group_workflow_test.rb). |
| Principal, suppléant et invitation membre | Groupes en constitution puis activation à l’acceptation nominative et vérifiée ; expiration à l’échéance exacte, usage unique, révocation et renvoi après expiration testés. Le transfert à un membre ou suppléant déjà présent réutilise son adhésion, conserve les droits antérieurs jusqu’à l’acceptation, puis donne exactement un principal. Le suppléant est invité par le principal ou, après suspension de celui-ci, par le vendeur avec accord enregistré. Les invitations vendeur sans cet accord sont refusées. |
| Suspension et retrait des droits | Le principal suspendu perd immédiatement l’accès tandis qu’un suppléant actif conserve le sien. La révocation retire aussi les droits de gestion des invitations et invalide celles encore en attente émises par cet administrateur pour le groupe. Départs, exclusions motivées, adhésions à plusieurs groupes et refus de fermeture du compte avec responsabilité active sont couverts. Les sessions révoquées sont refusées même si l’objet session est encore en mémoire. |
| Modifications et historique | Le vendeur et l’administrateur autorisés peuvent modifier les données prévues ; le point de remise doit appartenir à la boutique et être actif. Les anciennes/nouvelles valeurs sont historisées et la modification invalide est refusée. |
| Notifications | Le remplacement du principal est envoyé par e-mail aux personnes concernées ; le rejeu du job ne produit pas de doublon. Les notifications de suspension et d’ajout du suppléant sont persistées et envoyées à leurs destinataires prévus. |
| Invitations, concurrence et confidentialité | [Tests avec connexions et threads distincts](test/services/group_workflow_concurrency_test.rb) : acceptations simultanées, acceptation contre révocation, deux invitations visant la cinquième place. Une seule transition terminale, un seul principal et quota respecté ; le quota de cinq est également vérifié entre boutiques. Un lien révoqué ne permet pas de contourner le délai destinataire de 24 heures. Les journaux HTTP, mailer et SQL réels sont testés : pas de jeton brut ni de nom du représentant, aucun secret dans les arguments des jobs. Le jeton est un paramètre filtré, pas un segment du chemin ; la page d’invitation interdit cache et transmission du referrer. Les logs du proxy/hébergeur et de l’observabilité restent un gate de production distinct. |
| Invitations et conservation | L’expiration configurée est de 24 heures ; la purge des seules invitations de groupe intervient 30 jours après leur expiration. Les seuils avant/après échéance sont testés. Aucun délai ni purge des preuves `GroupConsent` n’est configuré. Un échec de remise du courriel révoque l’invitation et remonte explicitement l’erreur, y compris hors tenant. |
| Accès aux commandes et remise commune | [Tests HTTP sur de vraies commandes](test/controllers/orders_controller_test.rb) : après départ ou exclusion, groupe inaccessible, commande personnelle inchangée et encore consultable par son propriétaire, toujours inaccessible à l’administrateur du groupe. Le rattachement aux commandes et les consentements de remise groupée restent **reportés au bloc 11**, non livrés ni testés ici. |
| Messages après départ ou exclusion | Aucun système de messagerie minimal n’est ajouté. Les vérifications sur les anciens et nouveaux messages réels restent **reportées au bloc 12**. |
| Checkout et production | La garde de [la configuration production](config/environments/production.rb) maintient `ORDER_CHECKOUT_ENABLED` à `false` tant que les cinq gates de lancement ne sont pas explicitement validés. Aucune activation ni opération en production n’a été effectuée. |
| Parcours navigateur mobile | [Parcours groupes](test/system/groups_test.rb) à 375 px : création vendeur, acceptation du principal, invitation et acceptation membre, absence de commandes administratives pour le membre, départ et retrait immédiat de l’accès. Identifiants de formulaires distincts et absence de débordement horizontal vérifiés. |
| Suite Rails complète | `PARALLEL_WORKERS=1 bin/rails test` : **443 tests, 3 555 assertions, aucun échec/erreur/test ignoré**. Les erreurs précédentes venaient des associations utilisateur ajoutées au bloc 10 : leurs callbacks de suppression consultaient des modèles tenantés sans tenant et faisaient échouer purges et nettoyages. Ces associations inutilisées ont été retirées ; les clés étrangères protégeant les historiques sont conservées. Il ne s’agissait pas d’une anomalie extérieure à laisser en report. |
| Suite navigateur complète | `CHROME_BIN=/usr/bin/chromium-browser SE_CHROMEDRIVER=/usr/bin/chromedriver CHROME_NO_SANDBOX=1 PARALLEL_WORKERS=1 bin/rails test:system` : **14 tests, 197 assertions, aucun échec/erreur/test ignoré**, exécutés après Rails, sans suite concurrente sur la même base. |
| Contrôles finaux | RuboCop : **397 fichiers, aucune infraction** ; Brakeman : **0 avertissement** ; Bundler Audit / Importmap Audit : aucune vulnérabilité connue signalée ; `bin/rails zeitwerk:check` et `git diff --check` réussis. Restent les avertissements habituels Rack::Test sur un futur gel des chaînes et Zeitwerk sur les aperçus de mailers non eager-loadés. |

Aucun nouveau report métier n’est introduit. Les seuls critères non livrés ici sont les reports déjà validés aux blocs 11 et 12, la conservation non arbitrée des preuves et les validations/prérequis de production déjà inscrits au plan. La clôture du bloc 10 ne vaut ni arbitrage de conservation, ni validation des gates de production, ni autorisation de commencer le bloc 11.

---

## Bloc 11 — Offres hebdomadaires et commandes de groupe

### Statut et analyse — implémenté et vérifié, clôture explicite attendue

- Bloc 10 clôturé explicitement par le client le 16/11/2026. Architecture du bloc 11 validée explicitement le même jour ; implémentation incrémentale autorisée, sans commencer le bloc 12 et sans lever le blocage du checkout en production. La clôture du bloc 11 nécessite encore les résultats des vérifications et l'accord explicite du client.
- Implémentation et vérifications du bloc 11 terminées le 16/11/2026 ; résultats et tableau de critères ci-dessous. **Le bloc 11 n'est pas clôturé : l'accord explicite du client reste nécessaire. Le bloc 12 n'est pas commencé.**
- Précisions validées : inclure les commandes soumises dans les accords collectifs sans acceptation vendeur implicite ; rendre une proposition obsolète si son périmètre change ; contexte groupe explicite avec tarif groupe sans cumul professionnel et habilitations B2B préservées ; annonces consultables sans promotion poussée, conversations/préférences au bloc 12. Aucune nouvelle durée de conservation n'est autorisée.
- Fondations inspectées : commandes individuelles et B2B, panier unique par acheteur/boutique, tarifs par type de client, stock transactionnel, propositions de remise, groupes/adhésions/invitations, notifications et anonymisation. Stack inchangée : Ruby 4.0.9, Rails 8.1.4.1, PostgreSQL, `acts_as_tenant` 2.2.2, Pundit 2.5.2, AASM 6.0.0, Pagy 43.8.2 et Hotwire ; aucune dépendance nouvelle proposée.
- Écarts constatés avant implémentation : aucune offre hebdomadaire structurée, aucun rattachement commande/groupe/offre, aucune livraison commune planifiée et aucun protocole de consentement collectif. Le point enregistré sur le groupe est un choix de configuration, pas une livraison confirmée.
- Réutiliser [OrderSubmission](app/services/order_submission.rb), [OrderWorkflow](app/services/order_workflow.rb), [ProductPricing](app/services/product_pricing.rb) et les notifications existantes, sans dupliquer les moteurs de commande, de stock ou de règlement. Les commandes historiques sans contexte groupe gardent leur fonctionnement et ne sont pas rattachées rétroactivement.
- Capacité déjà arbitrée au bloc 8 : **une place par commande individuelle**, pas une place par groupe ni une place supplémentaire pour la livraison commune. La publication d'une offre et les accords en attente ne réservent ni stock ni places cibles.
- Les maquettes orientent la présentation : offres de la semaine à la carte, sans abonnement, cartes mobiles, heure de clôture et contexte de livraison visibles. Elles ne constituent pas une autorisation de panier collectif ou de nouvelles règles financières.

### Modèle de données proposé

Toutes les nouvelles tables métier portent `shop_id bigint NOT NULL`, une clé étrangère boutique, les horodatages Rails et `acts_as_tenant`. Les relations tenantées utilisent des clés étrangères composites, avec index sur les clés et filtres ; les champs requis sont non nuls. Les états sont contraints en base et gérés par AASM lorsque leur cycle le nécessite. Argent en centimes et quantités décimales exactes uniquement.

| Table proposée | Champs et relations principaux | Contraintes et index structurants |
|---|---|---|
| `weekly_offers` | `created_by_id bigint`, `title string`, `body text`, `week_starts_on date`, `orders_close_at datetime`, `status string` (`draft/published/closed`), `revision integer`, `published_at datetime` | Index boutique/état/semaine ; révision non négative ; dates/état cohérents. Pas d'unicité sur la semaine : ne pas inventer une limite d'une offre par semaine. |
| `weekly_offer_items` | `weekly_offer_id bigint`, `product_id bigint` | Unicité offre/produit ; appartenance du produit et de l'offre à la même boutique. Pas de stock parallèle, de quantité imposée ou de tarif autonome dans cette table. |
| `weekly_offer_targets` | `weekly_offer_id bigint`, `group_id bigint` | Unicité offre/groupe ; index groupe/offre ; ciblage conservé après publication. Il ne contient pas une copie de la liste des membres. |
| `weekly_offer_events` | `weekly_offer_id bigint`, `actor_id bigint`, `session_id bigint`, `action string`, `occurred_at datetime`, `idempotency_key string`, `event_data jsonb` | Historique append-only de préparation/publication/clôture ; index offre/date/id et clé d'idempotence unique par offre. Trace du contenu et des groupes confirmés, sans recopier de commandes privées. |
| `group_deliveries` | `group_id bigint`, `weekly_offer_id bigint`, `status string` (`draft/confirmed/closed`), `current_version_id bigint` nullable en brouillon, `cohort_revision integer` | Le couple offre/groupe doit exister dans le ciblage. Index groupe/état et offre/groupe ; pas de limite arbitraire sur le nombre de tournées. Une version courante est obligatoire pour un planning confirmé. |
| `group_delivery_versions` | `group_delivery_id bigint`, `number integer`, `fulfillment_slot_id bigint`, `final_fulfillment_at datetime`, `fulfillment jsonb`, `confirmed_by_id bigint`, `group_delivery_proposal_id bigint` optionnel | Versions immuables ; unicité livraison/numéro et proposition appliquée ; la version courante doit appartenir à sa livraison. Le snapshot fige lieu, mode, consignes et plage ; l'heure finale appartient à `[début, fin[`. |
| `group_delivery_proposals` | `group_delivery_id bigint`, `source_version_id bigint`, `source_cohort_revision integer`, `proposed_fulfillment jsonb`, `target_slot_id bigint`, `final_fulfillment_at datetime`, `reason text`, `proposed_by_id bigint`, `place_choice_event_id bigint`, `status string`, `resolved_at datetime`, `idempotency_key string` | Une seule proposition `pending` par livraison ; états `pending/applied/denied/withdrawn/voided`. Référence du choix de lieu effectué par l'administration autorisée du groupe ; cohérence tenant/groupe de cette référence. Pas de nouveau justificatif demandé. |
| `group_delivery_responses` | `group_delivery_proposal_id bigint`, `order_id bigint`, `buyer_id bigint`, `source_fulfillment_revision integer`, `decision string` (`pending/accepted/denied`), `responded_at datetime` | Unicité proposition/commande ; rattachement à la livraison et à l'acheteur concerné, vérifié sous verrou. Identités et révision source figées ; une réponse explicite ne peut pas être remplacée silencieusement. |

- **Panier :** ajouter seulement un `group_delivery_id` optionnel, qui détermine côté serveur le groupe et l'offre choisis. Le choix reste explicite, y compris si un seul groupe est disponible. Ne pas créer un second panier ni effacer les lignes incompatibles : expliquer le conflit et laisser l'acheteur le résoudre.
- **Commande :** ajouter des liens optionnels `group_id`, `weekly_offer_id`, `group_delivery_id`, `group_delivery_version_id`, tous présents ensemble pour une commande groupée non anonymisée, tous absents pour l'historique individuel. Les clés composites garantissent boutique, groupe, offre et livraison cohérents ; une version appartient obligatoirement à la livraison référencée. L'acheteur reste `user_id`, jamais une identité fournie par le client HTTP.
- **Snapshots :** le résumé initial conserve le contexte accepté à la soumission. La version de livraison liée à chaque commande fournit ensuite les modalités collectives applicables, sans reconstruire l'historique depuis la fiche modifiable du groupe. Les événements privés de commande tracent les révisions ; l'historique partagé ne contient ni commandes, ni montants, ni réponses nominatives.
- **Commande soumise mais pas encore acceptée par le vendeur :** une révision collective consentie peut changer la version de remise applicable, mais ne vaut pas acceptation de la commande. Son état reste `submitted` et ses champs de confirmation vendeur restent vides. Adapter explicitement la lecture des modalités effectives et la vérification d'acceptation à la version convenue ; ne pas réécrire le résumé initial ni contourner les invariants actuels de `Order`.

### Parcours proposés et droits

1. **Préparer et publier :** le vendeur choisit les produits de sa boutique, la semaine, la clôture et les groupes ciblés. Proposition de périmètre : sélection à composer librement avec les quantités autorisées du catalogue, pas de lot imposé, d'abonnement ou de nouveau moteur promotionnel. Aperçu du contenu et du ciblage, puis confirmation explicite ; revalidation des groupes actifs et des révisions sous verrou. Publication atomique et idempotente, sans ciblage partiel silencieux. Le contenu, les produits et les cibles publiés restent figés ; une nouvelle proposition commerciale passe par une nouvelle offre. Clôturer arrête seulement les nouvelles commandes.
2. **Planifier :** le principal ou le suppléant autorisé choisit le lieu parmi les points actifs acceptés par la boutique ; le vendeur confirme le jour, la plage et l'heure finale. Une offre peut être consultable sans planning prêt, mais aucune commande ne peut être rattachée à une livraison non confirmée. Modifier le point général du groupe ne modifie aucune livraison engagée.
3. **Commander personnellement :** l'acheteur choisit son groupe puis une livraison de cette offre, compose son panier et accepte son propre récapitulatif. Revalider compte, session persistée, adhésion active, groupe actif, ciblage, publication, clôtures, produits, prix, stock et capacité à la soumission. Le jeton de résumé lie acheteur/boutique/panier/groupe/offre/livraison/version ; un changement impose un nouveau récapitulatif, sans nouvelle commande ni réservation partielle.
4. **Tarification validée et implémentée :** le contexte groupé sélectionne le type `group` déjà disponible et applique sa priorité combiné type/quantité → type → quantité → base, sans cumul. Les prix et frais réellement acceptés sont figés dans chaque commande ; un changement du catalogue avant soumission impose une nouvelle confirmation. Un éventuel contexte professionnel reste soumis à ses habilitations propres et ne désigne ni un autre acheteur ni un payeur collectif ; le mode groupé ne cumule pas automatiquement les tarifs professionnel et groupe.
5. **Traiter et régler :** le vendeur accepte/refuse/prépare chaque commande avec les transitions, rappels et réservations existants. L'acceptation confirme la version de livraison commune applicable, pas un lieu ou une heure individuels divergents. Le suivi `pending/paid` reste individuel, hors plateforme ; correction motivée, auteur/date/ancienne/nouvelle valeur et notification privée selon le bloc 7.
6. **Confidentialité :** le membre ne consulte et ne confirme que sa propre commande. Le principal et le suppléant gèrent le lieu et voient le planning commun, sans détail, montant, règlement ou liste de votes des autres acheteurs. Le vendeur agit uniquement dans sa boutique. Aucun accès collaborateur, plateforme ou professionnel n'est acquis par le seul rôle groupe.
7. **Départ, exclusion ou suspension :** bloquer immédiatement les nouvelles commandes nécessitant l'adhésion perdue ou un groupe non actif ; conserver les commandes et leur contexte historique. L'ancien membre continue de consulter sa commande et de répondre aux propositions qui la concernent depuis son espace personnel, sans retrouver l'accès aux offres ou informations privées du groupe. Ne pas conditionner ces droits personnels à une adhésion encore active.

### Modification unanime d'une livraison commune

- Le nouveau lieu est choisi par l'administration autorisée du groupe parmi les lieux acceptés ; le vendeur propose les modalités finales et un motif. Le choix courant doit correspondre au lieu proposé. En cas de changement ultérieur de ce choix avant application, la proposition doit être revue, sans déplacer automatiquement la livraison initiale.
- Fixer explicitement le périmètre : **toutes les commandes non terminales rattachées à cette livraison**, y compris les commandes encore soumises. Chaque accord couvre les modalités exactes et les commandes personnelles affichées ; plusieurs commandes d'un même acheteur ne deviennent pas une seule commande.
- Créer les lignes de réponse avec les identités de commande et révisions sources. Aucun accord d'administrateur ne remplace ceux des acheteurs. Un refus clôt la proposition sans déplacement ; une absence de réponse ne vaut jamais accord et ne déclenche ni changement, ni annulation, ni libération de stock.
- **Pas de gel supplémentaire des commandes proposé :** une nouvelle commande peut encore arriver si les règles ordinaires d'ouverture/capacité le permettent. L'arrivée, le refus, l'annulation ou la remise effective d'une commande modifie la cohorte et rend l'ancienne proposition obsolète ; le vendeur doit alors présenter une proposition recalculée et recueillir de nouveaux accords. Un départ du groupe seul ne retire pas la commande de cette cohorte.
- Lors du dernier accord, revérifier version commune, cohorte exacte, révisions de chaque commande, choix du lieu, états, demandes d'annulation et configuration cible. Les garde-fous du bloc 8 restent applicables : pas de changement retrait/livraison après expédition, même avec des accords antérieurs ; depuis « prête », retrait vers livraison remet atomiquement les seules commandes concernées « en préparation », avec expédition obligatoire avant remise.
- Appliquer **dans une transaction unique** la nouvelle version, toutes les références et modalités des commandes concernées, les changements d'état nécessaires, les événements et les notifications durables. Aucune boucle de transactions par commande. En cas d'échec, aucun changement partiel ; si l'échec intervient au dernier accord, cette dernière réponse est elle aussi annulée par rollback, avec explication explicite. Les accords antérieurs restent tracés sans application.
- Pour un transfert vers un autre créneau, il faut autant de places libres que de commandes déplacées, en comptant les commandes individuelles/groupées et l'occupation anonymisée existantes. Dans le même créneau déjà occupé, ne pas compter une seconde fois les commandes déplacées. Ne libérer les places sources qu'à l'application réussie.
- Réutiliser l'ordre de verrouillage acteur → session persistée → boutique, puis, pour les chemins groupés, groupe → offre/livraison → panier éventuel → commandes triées → propositions/réponses → créneaux triés → points → produits/inventaires/réservations selon l'opération. Harmoniser les chemins groupés de soumission, workflow et révision ; ne pas verrouiller les comptes des autres acheteurs après avoir acquis la boutique. La boutique reste le verrou commun déjà utilisé par les blocs précédents.
- Le chemin individuel de modification de remise doit refuser toute mutation isolée d'une commande appartenant à une livraison commune ; il renvoie vers le protocole collectif. Une ancienne proposition individuelle ou une requête forgée ne peut pas contourner l'unanimité.
- Prix contractuels, frais, stock et règlement ne changent pas du fait d'une révision de remise. Si les modalités initiales deviennent impossibles, conserver le contact individuel d'incident et avertir les acheteurs concernés ; ne pas inventer une réaffectation ou annulation automatique.

### Communications, conservation et observabilité

- **Diffusion validée et implémentée au bloc 11 :** publication de l'annonce dans l'espace authentifié des groupes ciblés, consultée à l'initiative du membre, avec aperçu et historique vendeur. Pas de messagerie minimale ni d'envoi automatique d'e-mails, SMS ou notifications promotionnelles. L'annonce commerciale n'est jamais classée comme indispensable. L'intégration aux vraies conversations et les préférences facultatives restent dans le périmètre messagerie du bloc 12 ; cette articulation validée n'est pas présentée comme déjà livrée.
- Les demandes d'accord, décisions et modifications de livraison sont au contraire des notifications de service : application et e-mail privés dès le bloc 11, avec les mécanismes durables/idempotents et le suivi des échecs existants. Ne pas diffuser les réponses privées dans une notification de groupe. Les acheteurs sortis du groupe mais toujours concernés restent destinataires au titre de leur commande.
- Les SMS avec numéro vérifié, consentement et prestataire restent un critère obligatoire déjà reporté au bloc 12. Aucun nouveau report n'est réputé accepté ici ; ne pas commencer ce bloc.
- Tracer publication/ciblage, versions, propositions, décisions, obsolescence, clés d'idempotence et échecs de notification avec identifiants techniques, auteur/date/action ; ne pas copier de jeton, d'adresse IP, d'adresse de remise ou de contenu privé dans les logs/jobs. Les jobs transportent des identifiants, pas des listes d'adresses ou des snapshots personnels.
- Étendre les tests et le traitement de rétention des commandes aux nouvelles copies et références personnelles : contexte groupe initial, versions applicables, décisions et événements privés. Les données rattachées à une commande suivent ses 5 ans après terminaison, avec suspension pour litige ; anonymiser ses liens réidentifiants sans supprimer une version partagée encore nécessaire à d'autres commandes.
- Ne pas déduire une durée autonome pour les offres, plannings partagés ou nouvelles preuves à partir de cette seule architecture. Leur sort autonome reste à arbitrer avant activation d'une purge ; les copies partagées doivent être inventoriées pour la revue finale, sans conservation indéfinie présentée comme validée. Les preuves de désignation du bloc 10 ne reçoivent toujours aucune durée/purge.
- Les propositions de conservation B2B de 36/12 mois restent non validées et hors configuration. Les documents restent « BROUILLON — NON ÉMIS », les revues comptable/juridique restent finales et le checkout demeure bloqué en production.

### Incréments et vérifications prévus après validation

| Ordre et dépendances | Livraison prévue | Vérifications prévues par l'architecture, résultats réels dans le bilan ci-dessous |
|---|---|---|
| 1 — Socle offres, cibles et permissions | Modèles/contraintes, publication, aperçu/historique, vues françaises paginées | Brouillon inaccessible aux membres, ciblage confirmé, groupe/boutique étrangers refusés, publication atomique, rejeu idempotent, contenu publié immuable, aucune promotion poussée automatiquement. |
| 2 — Dépend de 1 et des groupes/créneaux existants | Planning commun et versions immuables | Lieu choisi par un administrateur autorisé, confirmation vendeur, heure dans `[début, fin[`, point général sans effet rétroactif, nouvelle commande impossible sans version confirmée. |
| 3 — Dépend de 1–2 et du moteur de commande | Contexte explicite du panier et soumission personnelle | Choix unique parmi plusieurs groupes, absence de choix implicite, tarif groupe sans cumul, habilitations B2B préservées, jeton altéré/périmé refusé, prix historiques conservés, commandes individuelles historiques inchangées. |
| 4 — Dépend de 3 | Stock/capacité, traitement et règlement | Vrais threads/connexions PostgreSQL : dernière unité de stock et dernière place disputées entre commandes individuelles/groupées ; clôture exacte ; zéro réservation/commande après refus de soumission ; idempotence ; correction payé → attente motivée et notifiée, sans effet financier. |
| 5 — Dépend de 2–4 et du workflow de remise | Propositions collectives, accords privés et application atomique | Accord partiel/refus/silence sans changement ; inclusion des commandes soumises sans acceptation vendeur implicite ; nouveau membre de cohorte rendant les accords obsolètes ; impossibilité de contournement individuel ; droits après départ/exclusion. |
| 6 — Dépend de 5 | Concurrence et notifications collectives privées | Deux derniers accords simultanés, rejeu, accord contre nouvelle commande/annulation/expédition, capacité insuffisante pour tout le lot, rollback après échec injecté au milieu du lot ; préservation stock/frais/règlement ; destinataires sortants notifiés ; absence de doublons et erreurs d'e-mail visibles. |
| 7 — Dépend des incréments concernés | Rétention compatible et parcours mobiles réels | Anonymisation de toutes les copies personnelles de commande à l'échéance, suspension pour litige, préservation des sources partagées nécessaires ; isolation HTTP et vieilles invitations non réutilisables ; clavier/labels et largeur mobile 375 px ; aucune exposition des commandes aux administrateurs de groupe. |

Après chaque incrément : tests ciblés sur le comportement ajouté, puis bilan de clôture comprenant suite Rails, suite navigateur exécutée séparément, RuboCop, Brakeman, audits des dépendances, Zeitwerk et contrôle du diff. Les seuils de réussite sont zéro échec/erreur et aucune régression introduite ; aucun résultat du bloc 10 n'est présenté comme une validation du bloc 11. Le bloc 12 attendra une clôture explicite du bloc 11.

### Dépendances validées des blocs 8 et 10

- Intégrer et tester le rattachement explicite de chaque commande personnelle à un seul groupe et à sa livraison commune, sans fusion de commandes ou de paiements ; vérifier la conservation des commandes personnelles après départ.
- Pour tout changement de remise groupée affectant des commandes confirmées, recueillir l'accord de tous les acheteurs concernés avant application atomique à toutes les commandes, sans application partielle ; un refus ou une absence de réponse maintient les modalités initiales, sans réaffectation ni annulation automatique. Tester ces cas et la concurrence.

### Objectif

Publier des paniers hebdomadaires et permettre à chaque membre de passer sa propre commande.

### Travaux

- Permettre au vendeur de préparer et publier une offre hebdomadaire.
- Diffuser l’annonce aux groupes concernés avec un aperçu du ciblage et un historique.
- Permettre au membre de composer et confirmer sa propre commande.
- Faire choisir explicitement un seul groupe pour chaque commande groupée et lier la commande et sa livraison au groupe choisi.
- Chaque membre paie individuellement hors site ; la plateforme ne traite pas le paiement en V1.
- Permettre au vendeur de marquer manuellement le règlement de chaque commande comme « en attente » ou « payé » ; toute correction exige un motif et conserve ancienne/nouvelle valeur, auteur et date, sans données bancaires.
- Regrouper les commandes pour la livraison au lieu commun du groupe, sans créer de commande ou de paiement collectif.
- Appliquer la planification de livraison du bloc 8.

### Critères de clôture

- Les tests d'intégration vérifient le rattachement des commandes à la livraison commune, leur maintien après départ et les consentements unanimes aux changements de remise, sans application partielle ni modification ou annulation automatique en cas de refus ou d'absence de réponse.
- L’administrateur de groupe ne peut pas commander à la place des membres.
- Chaque commande est liée au membre qui l’a passée, au groupe et à l’offre concernés.
- Les tests vérifient le choix explicite du groupe par un membre de plusieurs groupes et l’association de la commande et de la livraison au seul groupe choisi.
- Chaque membre reste responsable de son panier et de son paiement hors site ; le lieu commun ne donne pas accès aux détails privés des commandes des autres membres.
- Seul le vendeur autorisé peut confirmer le statut de règlement ; les changements sont historisés et ne sont pas assimilés à un paiement traité par la plateforme.
- La correction d’un statut « payé » en « en attente » exige un motif, conserve l’historique complet et informe l’acheteur concerné sans déclencher d’opération financière.
- Les tests couvrent les autorisations, le motif requis, l’historique ancienne/nouvelle valeur, auteur, date et motif, la notification à l’acheteur et l’absence d’opération financière automatisée.
- Une invitation utilisée ne permet pas de rejoindre un autre groupe que celui visé et ne peut être réutilisée.
- Les commandes sont rattachées uniquement à une livraison commune dont le lieu est accepté par la boutique et dont le jour/plage sont confirmés par le vendeur.
- Les règles de confidentialité et de stock sont vérifiées.

### Bilan d'implémentation et critères vérifiés — 16/11/2026

Huit nouvelles tables tenantées implémentent les offres/cibles/historiques et les livraisons/versions/propositions/réponses. Les deux migrations ont été appliquées et testées sur la base de test ; aucune migration de production ni mise en production n'a été exécutée. Les associations facultatives préservent les commandes historiques non groupées. Aucune dépendance n'a été ajoutée pour ce bloc.

**Quand faut-il de nouveaux accords ?**

- Tout nouveau contenu de proposition ou changement de lieu, jour, plage, heure ou mode nécessite une nouvelle proposition explicite, sans réutiliser les anciens accords.
- Une nouvelle commande, un refus définitif, une annulation acceptée ou une remise effective change le périmètre des commandes concernées et rend la proposition en attente obsolète. La nouvelle proposition inclut toutes les commandes encore non terminales, même soumises et non acceptées par le vendeur.
- Un vrai changement du point choisi par l'administration du groupe invalide immédiatement la proposition en attente ; une modification de la configuration cible est détectée à la réponse et empêche son application. Il faut présenter les modalités actualisées et recueillir de nouveau tous les accords.
- Un simple départ/exclusion ne retire pas la commande ni les accords personnels déjà donnés ; réenregistrer le même point n'invalide pas la proposition. Les anciens membres continuent de répondre depuis leur commande, sans accès retrouvé au groupe.
- Refus, retrait ou silence ne changent rien aux commandes. Un manque de capacité ou un échec transactionnel laisse les modalités initiales en place : le dernier accord n'est pas enregistré comme réussi. Une nouvelle tentative sans changement de périmètre/modalités peut réutiliser les accords antérieurs toujours valides ; si le périmètre ou la configuration change, une nouvelle proposition est indispensable.

| Critère | Statut et preuve de vérification |
|---|---|
| Offres, aperçu du ciblage et historique | Vérifié : préparation réservée au vendeur de la boutique ; aperçu signé 30 minutes ; publication atomique/idempotente ; contenu/cibles publiés immuables ; annonces consultables par les membres actifs seulement ; aucune promotion poussée automatiquement. |
| Lieu et planning confirmés | Vérifié : choix explicite du principal/suppléant, point de la boutique, version confirmée par le vendeur ; heure dans `[début, fin[` ; saisies locales Paris ambiguës/inexistantes rejetées ; confirmation d'une heure UTC déjà convenue conservant fuseau/précision exacte, même pendant le changement d'heure ; configuration générale sans déplacement rétroactif. |
| Commande personnelle et groupe unique explicite | Vérifié : rattachement acheteur/groupe/offre/livraison/version ; plusieurs groupes sans sélection implicite ; changement de choix rendant le récapitulatif signé obsolète ; aucune commande au nom d'un membre par l'administrateur. |
| Tarif groupe et habilitations professionnelles | Vérifié : moteur de prix existant, tarif groupe sans cumul professionnel ; permissions B2B recontrôlées à la soumission ; retrait du contexte groupe sans suppression des lignes, contacts ou contexte professionnel. |
| Stock et capacité individuels/groupés | Vérifié par vrais threads et connexions PostgreSQL : dernière unité de stock et dernière place disputées entre les deux contextes ; une seule commande/réservation gagnante, aucun effet partiel. Une place par commande ; changement d'heure dans un créneau occupé fermé sans double comptage. |
| Confidentialité et droits après départ | Vérifié par services et HTTP : aucun détail/montant/vote d'autrui dans le planning partagé ; isolation boutique et IDOR ; ancien membre limité à sa commande et sa réponse ; aucune récupération des pages de groupe. Les tests existants d'invitations nominatives, à usage unique et liées au groupe passent dans la suite complète. |
| Unanimité, refus et silence | Vérifié : toutes les commandes non terminales sont incluses ; accord partiel/refus/silence sans changement automatique ; retrait sans libération de stock ; commande soumise restant `submitted`, confirmation vendeur vide, puis acceptation vendeur distincte à l'heure commune exacte. |
| Concurrence et obsolescence | Vérifié : deux derniers accords simultanés et replays sans double version ; dernier accord contre soumission/annulation/expédition ; anciennes propositions et mutation individuelle incapables de contourner le protocole. |
| Rollback intégral | Vérifié : capacité insuffisante pour le lot et échec injecté au second événement ; annulation de la dernière réponse, des versions/liens/états/événements/notifications partiels ; conservation des réponses antérieures non appliquées et du stock. |
| Contrat, états et contact d'incident | Vérifié : prix, frais, stock et règlement inchangés ; retrait « prête » vers livraison repassant atomiquement en préparation, expédition obligatoire ; changement de mode bloqué après expédition, y compris ancienne proposition/requête forgée ; bouton d'accord incompatible masqué et contact individuel vendeur conservé. |
| Règlement personnel hors site | Vérifié par les tests du moteur existant et leur exécution intégrale : vendeur autorisé seulement, correction payé → attente motivée avec ancienne/nouvelle valeur, auteur/date et notification privée ; aucun traitement bancaire ou financier automatique. Le changement collectif conserve le règlement payé. |
| Notifications privées et logs | Vérifié : destinataires par commande, sans vote diffusé au groupe ; jobs avec identifiants seulement après commit ; rollback sans job, requêtes d'accord obsolètes non envoyées ; copies privées filtrées dans de vrais logs SQL et de livraison d'e-mail, sans supprimer le contenu du message reçu. |
| Conservation | Vérifié : échéance exacte de cinq ans après terminaison, idempotence, suspension pour litige puis anonymisation ; retrait des copies de contexte et identités des réponses ; version commune et autre commande préservées. Aucune nouvelle durée/purge activée. Inventaire autonome complété dans la matrice pour arbitrage final. |
| Parcours mobile réel | Vérifié dans Chromium à 375 px : publication vendeur → annonce consultée → panier personnel avec choix explicite → soumission → proposition → accord personnel sans acceptation implicite → acceptation vendeur ; absence de débordement horizontal et d'IDs DOM dupliqués. |
| Suite Rails complète | `PARALLEL_WORKERS=1 bin/rails test` : **497 tests, 4 073 assertions, aucun échec/erreur/test ignoré**. |
| Suite navigateur complète | `CHROME_BIN=/usr/bin/chromium-browser SE_CHROMEDRIVER=/usr/bin/chromedriver CHROME_NO_SANDBOX=1 PARALLEL_WORKERS=1 bin/rails test:system` : **15 tests, 237 assertions, aucun échec/erreur/test ignoré**, exécutés après Rails, sans concurrence entre suites sur la base de test. |
| Contrôles finaux | RuboCop : **433 fichiers, aucune infraction** ; Brakeman : **0 erreur, 0 avertissement** ; Bundler Audit / Importmap Audit : aucune vulnérabilité connue signalée ; Zeitwerk et contrôle du diff réussis. Avertissements habituels Rack::Test sur un futur gel des chaînes et Zeitwerk sur les aperçus de mailers non eager-loadés uniquement. |

Deux défauts révélés par les vérifications ont été corrigés à la source :

- **Verrous PostgreSQL :** un acteur verrouillé `FOR UPDATE` pouvait attendre la boutique pendant qu'une transaction tenant cette boutique attendait le verrou de référence FK de l'acteur pour une notification. Les chemins concernés utilisent `FOR NO KEY UPDATE`, compatible avec ces références FK tout en sérialisant les mutations du compte ; les courses réelles commandes/groupes/documents passent, sans ajout de retry masquant un deadlock.
- **Précision navigateur :** le champ natif `datetime-local` ne préserve pas six décimales. L'heure commune est affichée en heure de Paris puis transportée exactement en ISO8601 UTC dans un champ caché, revalidé côté serveur contre la version ; le choix individuel reste un champ natif à précision milliseconde. Le parcours réel vérifie l'acceptation vendeur après accord collectif ; un test HTTP couvre les microsecondes et une heure UTC déjà convenue dont l'affichage Paris tombe dans l'heure doublée, sans permettre une confirmation divergente.

**Éléments restant volontairement hors livraison de ce bloc :** conversations et préférences au bloc 12, SMS vérifié/consenti avec prestataire et tests d'accès sur de vrais messages après sortie/exclusion au bloc 12 ; permissions collaborateurs au bloc 13 selon les reports antérieurs. Les durées autonomes des offres/plannings et preuves restent à arbitrer ; les propositions B2B 36/12 mois restent non validées et hors configuration. Les documents restent « BROUILLON — NON ÉMIS », les revues juridique/comptable restent finales et les contrôles d'infrastructure des journaux restent un préalable de production.

**Aucun nouveau report métier n'est introduit. Aucun critère implémentable du bloc 11 ne reste en échec. La clôture du bloc 11 attend l'accord explicite du client ; le bloc 12 n'est pas commencé et le checkout reste bloqué en production.**

---

## Bloc 12 — Messagerie, actualités et notifications

### Dépendances validées depuis les blocs 8 et 10

- Critère obligatoire : notifications SMS de remise uniquement avec numéro vérifié, consentement et intégration du prestataire. Report approuvé le 16/11/2026 ; non implémenté au bloc 8.
- Critère obligatoire reporté du bloc 10 : tester sur de vrais messages qu'après départ volontaire ou exclusion l'ancien membre ne peut accéder ni aux anciens ni aux nouveaux messages du groupe, tout en conservant ses commandes personnelles ; vérifier aussi l'isolation des conversations des différents groupes et l'accès conservé aux autres groupes. Aucun socle de messagerie minimale n'est implémenté au bloc 10.

### Objectif

Mettre en place des communications dont les destinataires, le contexte et la conservation sont maîtrisés.

### Travaux

- Implémenter les conversations individuelles, de groupe et avec une boutique, avec pièces jointes PDF/JPEG/PNG (10 Mo maximum par fichier, 3 fichiers par message). Refuser les archives, exécutables et formats actifs tels que SVG ; stocker les fichiers de façon privée, vérifier leur type réel et les contrôler côté serveur, puis les analyser contre les malwares. Les fichiers restent inaccessibles jusqu’à un résultat sain ; en cas de détection ou d’échec de l’analyse, supprimer le fichier, le refuser et en informer l’expéditeur. N’envoyer le message textuel seul qu’après confirmation de l’expéditeur. Restreindre l’accès aux participants autorisés.
- Permettre les annonces vendeur, informations générales et envois ciblés, avec des préférences distinctes par catégorie et canal pour les annonces de groupe, les actualités de boutique et les promotions. Les promotions exigent le consentement de l’utilisateur.
- Gérer les e-mails et notifications dans l’application ; limiter les SMS aux numéros vérifiés, avec consentement, pour les alertes urgentes de livraison.
- Maintenir les notifications strictement nécessaires au compte, aux commandes et aux livraisons dans l’application et par e-mail. Respecter les préférences de canal pour les messages directs : ils restent visibles dans la messagerie sans e-mail si ce canal est désactivé. Historiser les préférences et les retraits de consentement.
- Prévoir le ciblage avec récapitulatif du nombre et du type de destinataires avant un envoi groupé.
- Enregistrer l’historique des communications, leur auteur, leur contenu et leur cible.
- Envoyer les informations de compte et de commande dans l’application et par e-mail ; n’envoyer de promotions qu’aux utilisateurs qui les ont acceptées.
- Définir comme indispensables les vérifications, alertes de sécurité et récupération de compte, changements d’état ou actions requises sur commande, modifications de livraison, informations de facturation et messages administratifs de sécurité/modération adressés à l’utilisateur. Ne pas permettre la désactivation globale de ces alertes, mais respecter les choix de canal lorsque possible. Maintenir les annonces générales de groupe, actualités de boutique et promotions dans les catégories facultatives ; ne pas rendre un contenu promotionnel indispensable parce qu’il cible un groupe ou est lié à une commande. Les promotions nécessitent un consentement et un retrait simple.
- En cas de changement confirmé du lieu ou de la plage horaire d’une livraison groupée, notifier tous les membres ayant une commande concernée dans l’application et par e-mail ; envoyer un SMS seulement si le membre possède un numéro vérifié et a accepté ce canal. Limiter le contenu des notifications au nécessaire et renvoyer vers l’espace authentifié pour les détails.
- Permettre aux utilisateurs de signaler un message ; l’administrateur global examine le signalement, peut masquer le contenu ou suspendre un compte avec motif et trace de son action, et la personne concernée peut contacter le support pour demander une révision.
- Permettre à l’administrateur global de suspendre temporairement un groupe pour un motif documenté, d’en informer ses administrateurs et le vendeur, de bloquer les nouvelles commandes groupées, invitations, messages et annonces sans annuler les commandes existantes, puis de réactiver le groupe avec motif et historique. Maintenir l’historique de conversation en lecture seule et permettre le contact du support.
- Retirer aux membres sortants tout accès à la conversation du groupe ; conserver les historiques selon la politique de rétention.

### Critères de clôture

- Les tests sur les conversations réelles couvrent le report du bloc 10 : départ, exclusion, anciens et nouveaux messages, commandes personnelles conservées et isolation des autres groupes.
- Un utilisateur ne consulte que les conversations auxquelles il est autorisé à participer.
- Report du bloc 5 : tester que l'absence de notes et d'avis publics ne bloque pas la messagerie.
- Les tests vérifient les formats autorisés et refusés, les limites de 10 Mo par fichier et 3 fichiers par message, le contrôle du type réel, l’inaccessibilité du fichier avant résultat anti-malware sain, le refus et la suppression du fichier en cas de détection ou d’échec de l’analyse, la notification à l’expéditeur et l’envoi du texte sans fichier uniquement après confirmation, ainsi que l’accès réservé aux participants autorisés.
- Un envoi groupé ne part pas sans confirmation du ciblage et de son contenu.
- Les tests vérifient les deux canaux pour les informations de compte et de commande, l’absence d’envoi promotionnel sans acceptation et le respect d’un retrait de consentement.
- Les tests vérifient les préférences par catégorie et par canal, la désactivation de l’e-mail des messages directs sans supprimer le message de la messagerie, le maintien des notifications indispensables, ainsi que l’absence d’envoi promotionnel sans consentement et l’historisation des choix/retraits.
- Les tests vérifient la classification des événements de service indispensables, leur délivrance malgré le retrait des communications facultatives, le respect des canaux possibles, l’absence de requalification d’un contenu promotionnel en notification indispensable, et le consentement/retrait et l’historisation des annonces générales, actualités et promotions.
- Les tests couvrent le signalement, l’accès réservé à l’administrateur global pour la modération, les motifs et la traçabilité du masquage ou de la suspension, ainsi que la demande de révision via le support.
- Les tests de suspension d’un groupe vérifient le blocage des nouvelles commandes groupées, invitations, messages et annonces, la consultation en lecture seule de l’historique, le maintien des commandes existantes, l’accès au support, les notifications, l’historique des motifs, la demande de révision et la réactivation.
- Les messages et notifications sont testés pour les différents profils et préférences.

---

## Bloc 13 — Espaces et opérations d’administration

### Objectif

Fournir aux vendeurs, administrateurs de groupe et administrateurs plateforme des interfaces adaptées à leurs tâches autorisées.

### Travaux

- Construire le tableau de bord vendeur : commandes, livraisons, stocks, groupes, clients professionnels, factures et messages retenus.
- Permettre au responsable vendeur de créer et révoquer des comptes collaborateurs nominatifs, d’attribuer séparément les permissions prévues et de journaliser chaque changement d’accès.
- Attribuer aux collaborateurs des permissions granulaires par action, refusées par défaut et limitées à la boutique concernée : catalogue/stock, commandes/livraisons, messagerie, règlements, exports et gestion d’autres collaborateurs. Ne jamais accorder implicitement les opérations sensibles ; exiger une permission explicite pour les exports. Historiser tout changement de droits et appliquer immédiatement leur révocation.
- Ne jamais conférer au rôle collaborateur des droits d’administration plateforme ou d’administration de groupe ; ces rôles restent distincts et ne peuvent être obtenus par héritage des permissions vendeur.
- Construire l’espace administrateur de groupe sans accès aux commandes des membres au-delà des droits confirmés.
- Construire le tableau de bord plateforme : demandes, comptes, boutiques, alertes et conversations à traiter.
- Mettre en place gestion de comptes, suspension, profils, contenus, catégories, points de retrait et paramètres selon la matrice du bloc 1 ; motiver et auditer les changements sensibles.
- Limiter l’accès administrateur aux données détaillées et conversations aux besoins de support, modération ou conformité ; auditer toute consultation sensible.

### Critères de clôture

- Les espaces ne contournent pas les policies ni les scopes multi-tenant.
- Report validé du bloc 6, à réaliser et tester pour clôturer le bloc 13 : notifier les seuls collaborateurs autorisés des stocks faibles ou épuisés et tester leurs permissions, l'isolation des boutiques et la révocation des accès.
- Report validé du bloc 9, obligatoire pour clôturer le bloc 13 : implémenter et tester les permissions explicites des collaborateurs pour les fiches professionnelles, leurs contacts et les brouillons de facturation, y compris leurs versions et PDF ; vérifier le refus par défaut, les seules actions autorisées, l'isolation entre boutiques et la révocation immédiate. Ce contrôle n'a été ni livré ni testé au bloc 9.
- Les tests vérifient que chaque collaborateur n’accède qu’aux fonctions et données autorisées, et que la révocation retire ses accès vendeur.
- Les tests vérifient le refus par défaut, chaque permission attribuée séparément, l’autorisation explicite des exports, le refus d’accès aux fonctions d’administration plateforme et de groupe, l’absence d’accès aux autres boutiques, l’historisation des changements et leur révocation immédiate.
- Les données sensibles et paiements ne sont jamais affichés en clair lorsqu’ils ne doivent pas l’être.
- Les tableaux et actions sont utilisables sur mobile et testés par rôle.

---

## Bloc 14 — Indicateurs, exports et finitions métier

### Objectif

Compléter les fonctions décrites dans les cahiers, dont les indicateurs et exports, une fois leurs données sources stabilisées.

### Travaux

- Ajouter les indicateurs vendeur et plateforme ; permettre l’export des commandes, clients, documents et indicateurs dans un format compatible avec Excel et en PDF. Réserver les fichiers générés à une session autorisée, les supprimer automatiquement 24 heures après génération et permettre une nouvelle génération sur demande autorisée.
- Pour les documents, fournir un PDF conservant leur présentation et un CSV contenant une ligne par article ou prestation, reliée au document correspondant. La liste de colonnes et les règles comptables sont mises en attente pour validation avec le comptable à la fin du projet.
- Permettre l’import du catalogue produits en CSV compatible avec Excel, réservé aux personnes disposant explicitement du droit de gérer le catalogue. Le CSV contient le code produit unique dans la boutique, le nom, la description, la catégorie, le prix de base, l’unité de vente, la quantité minimale et le pas de commande. Appliquer les règles confirmées de quantité : entiers pour les unités non fractionnaires ; jusqu’à trois décimales pour les unités de poids/volume, avec validation du minimum et du pas et refus sans arrondi automatique en cas de précision excessive ou de pas non respecté. La catégorie doit déjà exister dans la boutique et être référencée par son nom exact ; ne pas créer automatiquement de catégorie. Signaler une catégorie inconnue dans l’aperçu et bloquer tout l’import. Exclure le stock, les tarifs par client/quantité, les images et le statut de publication, gérés séparément. Créer les nouveaux codes et mettre à jour les codes existants sans rapprochement sur le nom seul. Présenter un aperçu avant confirmation ; si une ligne est invalide ou un code dupliqué, bloquer tout l’import sans modification partielle et permettre la correction puis une nouvelle soumission. Exclure les imports de commandes et de paiements en V1.
- Autoriser les exports au responsable de boutique et aux seuls collaborateurs explicitement autorisés, dans la limite des données auxquelles ils ont accès. Refuser l’export aux autres rôles par défaut, notamment aux administrateurs de groupe. Ne pas fournir d’export général à l’administrateur global ; une exception indispensable au support ou à la conformité est motivée, limitée aux données nécessaires et journalisée avec auteur, date et objet/type, sans conserver le contenu exporté dans le journal.
- Inclure fil d’actualité public des boutiques, suivi facultatif et favoris privés ; ne pas inclure d’avis publics ni de paiement d’abonnement dans la V1.
- Vérifier pagination, performances, index et absence de N+1 sur les listes et tableaux de bord.

### Critères de clôture

- Les indicateurs ont une définition documentée et des données cohérentes.
- Les exports respectent les mêmes règles d’accès que l’application ; aucun rôle autre que le responsable de boutique et les collaborateurs explicitement autorisés n’exporte par défaut. L’administrateur global ne dispose pas d’export général.
- Les tests vérifient l’accès du responsable, l’autorisation explicite des collaborateurs, le refus des collaborateurs non autorisés et des administrateurs de groupe, l’absence de données hors périmètre, ainsi que l’exception administrative motivée, limitée et journalisée sans contenu exporté.
- Les tests vérifient que chaque export est journalisé avec son auteur, sa date et son type, sans contenu exporté dans le journal.
- Les tests vérifient qu’un fichier d’export n’est accessible qu’à une session autorisée, qu’il est supprimé après 24 heures et qu’il peut être régénéré par une nouvelle demande autorisée.
- Les tests d’import couvrent la création de nouveaux produits, la mise à jour par code existant, l’absence de rapprochement par nom, les catégories existantes reconnues par leur nom exact, les catégories inconnues signalées sans création automatique, les codes dupliqués, les lignes invalides, l’absence de modification partielle avant confirmation, la possibilité de corriger et soumettre à nouveau, et les permissions explicites.
- Les tests couvrent le format UTF-8 avec en-têtes, le séparateur point-virgule, l’ordre variable des colonnes, les en-têtes manquants/répétés, les champs obligatoires, les espaces périphériques, la description vide en création et en mise à jour, les formats et limites du prix, les quantités positives entières ou fractionnaires selon l’unité, et l’absence de modification partielle en cas d’erreur.
- Les tests vérifient que l’import prend en charge les colonnes approuvées (code, nom, description, catégorie, prix de base, unité, quantité minimale et pas) et ne modifie pas le stock, les tarifs spécifiques, les images ni le statut de publication.
- Les tests vérifient que les exports tabulaires s’ouvrent dans un tableur compatible Excel et que les PDF présentent les données exportées lisiblement.
- Les tests couvrent les quatre catégories d’export : commandes, clients, documents et indicateurs, dans les deux formats prévus.
- Les tests vérifient que le CSV des documents contient une ligne par article ou prestation, reliée au bon document, et que le PDF conserve la présentation du document.
- Les tests d’import couvrent un CSV valide, les données erronées et leur aperçu avant confirmation, notamment le rejet d’une catégorie inconnue, l’absence de création automatique de catégorie et le blocage de l’import entier avant correction, ainsi que les droits d’accès définis pour l’import.
- Aucune fonctionnalité décrite dans les cahiers n’est supprimée du périmètre sans décision explicite du client ; toute fonction additionnelle non décrite est soumise à validation avant ajout.

---

## Bloc 15 — Durcissement, recette et préparation de livraison

### Objectif

Valider l’application complète, son exploitabilité et sa conformité aux exigences convenues.

### Travaux

- Exécuter les tests automatisés, tests système retenus, lint et audits de sécurité/dépendances.
- Effectuer une recette par rôle couvrant le périmètre V1 retenu à partir des quatre cahiers, sans exiger les fonctionnalités reportées.
- Vérifier l’isolation entre deux tenants et les tentatives d’accès non autorisé.
- Vérifier les transactions et scénarios concurrents de stock/commande.
- Vérifier les emails, jobs, médias, locales, logs, erreurs et comportements de reprise.
- Rendre les seeds idempotents avec des données réalistes non sensibles si ce jeu est requis.
- Documenter installation, configuration, migrations, sauvegardes, tâches d’exploitation et déploiement.
- Corriger les défauts de ce périmètre avant la livraison ; ne pas masquer un échec par un fallback silencieux.

### Critères de clôture

- Les critères de recette validés par le client sont satisfaits.
- Les vérifications automatisées convenues passent et les exceptions éventuelles sont documentées et acceptées.
- La procédure de déploiement et d’exploitation est testable.
- Le client valide la livraison.

## 4. Registre des arbitrages métier pour la V1

Les arbitrages proposés dans le registre complémentaire ont été validés par le client et sont intégrés au plan comme décisions de cadrage confirmées. Le tableau ci-dessous conserve leur trace et leurs limites. Le bloc 0, le bloc 1 et le plan complet sont approuvés ; seuls les contrôles juridiques et comptables de fin de projet restent des gates avant livraison et mise en production.

| Sujet | Décision validée / cadrage retenu | Motif / limite |
|---|---|---|
| Payeur d’une commande de groupe | Le membre qui passe la commande est son payeur ; le règlement reste individuel et hors site. Aucun tiers-payeur associatif n’est géré dans la V1. | Conforme à la décision du client selon laquelle chaque personne paie son panier. |
| Publication des produits | La publication directe par le vendeur, les motifs recevables et mesures proportionnées de modération, la notification, l’historique et le parcours de révision via le support sont confirmés au bloc 0. Les objectifs de service sont un accusé de réception sous 2 jours ouvrés et une décision sous 10 jours ouvrés après réception d’un dossier complet ; les cas urgents sont prioritaires. | Ces délais sont des objectifs de traitement, pas une promesse de remise en ligne. |
| Continuité de l’administration globale | Maxime Marty est désigné administrateur global et responsable des validations métier, de la recette, de la sécurité et des données personnelles. Aucun remplaçant n’est désigné pour le moment et le compte de Maxime ne doit pas être partagé, y compris avec sa conjointe. | Si un remplaçant devient nécessaire, le client définira une procédure distincte avant de lui attribuer des droits. La récupération sécurisée de l’accès au compte nominatif de Maxime reste à prévoir pour la production ; une revue indépendante des exigences juridiques et de protection des données est recommandée. |
| Vérification du compte | Le parcours de vérification des comptes ordinaires, les actions conditionnées, la consultation publique, la conservation pendant 30 jours des comptes non vérifiés sans prolongation au renvoi, leur purge à l’échéance et le changement d’adresse sont confirmés au bloc 0. | La vérification confirme l’accès à l’adresse, pas l’identité réelle ; la méthode et les preuves de récupération assistée par le support sont à définir avant d’offrir cette intervention. |
| Mot de passe des comptes ordinaires | La récupération par e-mail vérifié, le lien valable 24 heures et les protections associées sont confirmés au bloc 0. Sans accès à l’adresse, utiliser la session ouverte si possible, sinon un facteur déjà rattaché et vérifié ; sans facteur disponible, escalader à un responsable habilité pour vérification manuelle. Vérifier la nouvelle adresse avant réinitialisation, révoquer les autres sessions, journaliser au minimum, alerter l’ancienne adresse si possible et limiter les justificatifs. | Le client définit avant production la procédure manuelle détaillée, les responsables habilités et les preuves acceptables. Une nouvelle coordonnée non vérifiée, des informations publiques ou une pièce d’identité seule ne suffisent pas par défaut ; la récupération du compte administrateur global suit sa procédure renforcée. |
| Suspension d’un groupe | La suspension motivée et temporaire par l’administrateur global, ses effets sur les commandes, invitations et conversations, les notifications, la réactivation et la demande de révision sont confirmées au bloc 0. | La conversation reste en lecture seule pendant la suspension. |
| Refus de commande par la boutique | Les cinq motifs et définitions sont confirmés : stock insuffisant/rupture (quantité disponible insuffisante) ; indisponible (produit ou service impossible à fournir) ; erreur de prix/catalogue (information erronée ou obsolète) ; préparation/remise (impossibilité de préparer, retirer ou livrer) ; autre (message explicatif facultatif). Aucun sous-motif n’est bloquant en V1. Le motif et le message éventuel sont communiqués à l’acheteur concerné, historisés et ne sont pas divulgués aux autres membres d’un groupe ; la réservation est libérée au refus effectif. | Les transitions, autorisations, effets stock et notifications sont à modéliser au bloc 1 conformément à ces définitions. |
| Cycle de commande | États V1 : soumise/en attente, acceptée, en préparation, prête ou en livraison, remise effectuée ; refusée, annulation demandée, annulée et incident sont tracés séparément. La boutique reçoit un rappel 24 heures après soumission et doit répondre sous 48 heures ; sans réponse, la commande reste en attente, l’acheteur est informé et peut contacter le support, sans libération automatique du stock. Une demande d’annulation avant remise reçoit également un rappel à 24 heures et une réponse sous 48 heures ; elle reste en attente sans libération automatique en l’absence de réponse. Une annulation acceptée avant remise libère le stock ; après remise, les retours/remboursements sont hors plateforme. | Les transitions précises seront modélisées au bloc 1 ; pas de paiement en ligne ni d’état de transaction financière. |
| Correction d’un règlement | Un vendeur autorisé peut corriger un statut « payé » en « en attente » avec un motif obligatoire, historique complet et notification à l’acheteur ; aucun mouvement financier n’est déclenché. | Les collaborateurs ne peuvent effectuer cette action que si la permission correspondante leur a été explicitement attribuée. |
| Priorité entre tarifs | La règle combinée type de client + quantité, puis type de client, puis quantité, puis tarif de base, sans cumul implicite, est confirmée au bloc 0. | Le prix applicable doit être affiché et figé dans la commande. |
| Unités et quantités | Une unité de vente explicite, un minimum et un pas sont requis. Les unités non fractionnaires acceptent uniquement des quantités entières ; les quantités de poids/volume sont représentées en décimal exact à trois décimales au maximum. Toute précision supérieure ou valeur ne respectant pas le minimum ou le pas est refusée sans arrondi automatique. Aucune conversion automatique entre unités en V1. La même règle s’applique au catalogue, à l’import CSV et aux commandes ; les montants restent des entiers en centimes. | Définir au bloc 1 la liste contrôlée d’unités et le schéma exact, sans mélanger quantité et montant financier. |
| Rattachement d’une entreprise à une boutique | Les deux parcours de création et de rattachement ainsi que les modalités d’invitation de l’administrateur sont confirmés au bloc 0. | L’accord requis pour une invitation initiée par le vendeur et sa traçabilité sont précisés dans la décision sur les administrateurs de groupe. |
| Administrateur de groupe | Un administrateur principal et un suppléant facultatif, leurs droits, les modalités de consentement écrit, la traçabilité et les destinataires des notifications pour l’ajout d’un suppléant ou le remplacement du principal sont confirmés au bloc 0. | Le vendeur valide les lieux et modalités de livraison du groupe. |
| Adhésion simultanée | L’appartenance à plusieurs groupes et le choix explicite d’un groupe par commande sont confirmés au bloc 0. | Les conversations et les accès restent isolés par groupe. |
| Visibilité par la boutique et la plateforme | Le principe de visibilité des données et conversations et la journalisation des accès administratifs sont confirmés au bloc 0. Pour les collaborateurs, les droits sont refusés par défaut, accordés par action et limités à leur boutique ; le responsable principal garde la gestion des accès et aucun droit de groupe ou de plateforme n’est attribué. | Appliquer la matrice détaillée rôle × ressource × action de l’architecture approuvée ; respecter la matrice de conservation et ses durées/exceptions validées. |
| Préférences de communication | Les préférences par catégorie et canal pour annonces de groupe, actualités de boutique et promotions, la liste des notifications indispensables, l’e-mail des messages directs, la distinction entre communications facultatives et indispensables, et l’historisation des choix/retraits sont confirmés au bloc 0. | Vérifier les exigences applicables au contrôle juridique final, juste avant livraison et mise en production. |
| Localisation | Le GPS facultatif, non conservé après la recherche, et l’alternative par saisie manuelle d’une commune/adresse et d’un rayon sont confirmés au bloc 0. | Réduit la collecte de données de localisation au strict besoin de recherche. |
| Pièces jointes dans la messagerie | Les pièces jointes sont incluses en V1, limitées à 10 Mo par fichier et 3 fichiers par message, aux formats PDF/JPEG/PNG. Elles restent privées et inaccessibles avant résultat anti-malware sain ; en cas de détection ou d’échec, le fichier est refusé, supprimé et l’expéditeur est informé, le texte seul ne pouvant partir qu’après confirmation. | Exclure archives, exécutables et formats actifs tels que SVG ; vérifier le type réel et l’accès avant disponibilité du fichier. |
| Commentaires et évaluations publiques | Pas de notes ni d’avis publics en V1 ; favoris privés, suivi des boutiques, leur fil de publications et messagerie restent disponibles. Les avis pourront être réexaminés après la V1 si le client les demande. | Évite d’ajouter au lancement un système de modération de réputation non spécifié par les cahiers. |
| Imports et sécurité des exports | L’import CSV du catalogue, ses champs, sa création/mise à jour par code, son blocage complet en cas d’erreur, sa référence par nom exact à une catégorie existante, ses validations de format et la permission explicite sont confirmés au bloc 0. Les quantités sont entières pour les unités non fractionnaires ; pour le poids/volume, le minimum et le pas acceptent au plus trois décimales, sans arrondi automatique, et les quantités non conformes bloquent l’import complet. Le stock, les tarifs spécifiques, les images et le statut de publication sont exclus de l’import ; les imports de commandes et paiements le sont également. Les exports sont réservés au responsable de boutique et aux collaborateurs explicitement autorisés, pour leurs seules données accessibles ; les autres rôles n’ont pas d’export par défaut et l’administrateur global n’a pas d’export général, sous réserve d’une exception motivée, limitée et journalisée pour le support ou la conformité. | Les colonnes et règles comptables des exports de documents restent en attente pour validation avec le comptable à la fin du projet. |
| Suppression de compte et conservation | La fermeture des comptes ordinaires et la matrice de conservation sont validées, y compris les catégories, événements déclencheurs, finalités, actions de conservation/suppression/anonymisation, accès nécessaires après un départ ou une fermeture, durées et exceptions. | Appliquer les durées et exceptions approuvées sans les modifier. La revue juridique et la vérification des droits des personnes sont des contrôles finaux juste avant livraison et mise en production. |
| Adresse IP et audit | L’adresse IP est exclue des historiques métier et des journaux techniques contrôlés par l’application ; les événements nécessaires gardent auteur, date, action et objet. | Vérifier les journaux d’hébergement et services tiers au contrôle final de protection des données, juste avant livraison et mise en production. |
| Messages et communications | Messagerie interne et notifications de service dans l’application et par e-mail ; SMS seulement numéro vérifié, consentement et notification urgente de livraison. Promotions par e-mail/app uniquement selon les préférences et règles de consentement. Les envois groupés montrent cible et nombre avant confirmation. | Différencie messages opérationnels et communications promotionnelles. |
| Livraisons et changements | Points individuels définis par le vendeur ; pour un groupe, le vendeur fixe jour/créneau et valide le lieu choisi par l’administrateur du groupe. Le vendeur configure la capacité en nombre de commandes individuelles et l’heure de clôture par point/tournée ; les autres options sont proposées lorsqu’une tournée est clôturée ou complète, sans réaffectation automatique des commandes soumises. | Une commande volumineuse compte comme une commande ; le client reçoit les modalités finales après acceptation et toute modification est communiquée sans exposer les commandes des autres. |
| Validation de tournée à la commande | À la soumission, l’heure limite et la capacité sont revalidées ; une tournée devenue indisponible bloque la commande et la réservation, puis exige un nouveau choix et une confirmation de l’acheteur. | Aucune commande ne peut être placée sur une tournée clôturée ou complète par une concurrence entre sélection et soumission. |
| Modification d’une livraison confirmée | La boutique propose le changement avec motif ; chaque acheteur concerné l’accepte avant application. Pour un groupe, l’administrateur choisit le nouveau lieu accepté par la boutique et les acheteurs concernés confirment individuellement. Les modalités initiales restent la référence avant accord. | Un refus ou une absence de réponse conserve les modalités initiales ; un changement de lieu commun n’est appliqué qu’avec l’accord de tous les acheteurs concernés, sans application partielle. En cas d’impossibilité matérielle d’assurer les modalités initiales, la boutique contacte les personnes concernées ; aucune modification ni annulation automatique. |
| Retrait et livraison individuelle | La boutique peut proposer des modalités de retrait et/ou de livraison avec leurs points, créneaux et frais ; l’acheteur choisit parmi les modalités actives affichées avant commande. | Maintient le parcours de retrait prévu au cahier tout en respectant le choix du client d’un point configuré. |
| Intervention de la plateforme sur une commande | L’administration peut consulter une commande pour support ou conformité ; toute modification de son état commercial ou du suivi de règlement doit être motivée, historisée et notifiée aux parties concernées. Le vendeur reste responsable de l’acceptation et du statut de paiement. | Évite que l’administration remplace silencieusement le vendeur dans les décisions commerciales. |
| Informations légales de boutique | Les changements de présentation, horaires et points sont gérés par le vendeur ; changement de propriétaire ou d’identité légale requiert validation plateforme et contrôle des informations de la demande d’ouverture. | Sépare la gestion quotidienne du transfert du compte vendeur. |
| Unités et quantités | Une unité de vente explicite, un minimum et un pas sont requis. Les unités non fractionnaires acceptent uniquement des quantités entières ; les quantités de poids/volume sont représentées en décimal exact à trois décimales au maximum. Toute précision supérieure ou valeur ne respectant pas le minimum ou le pas est refusée sans arrondi automatique ni conversion automatique en V1. La règle s’applique au catalogue, à l’import CSV et aux commandes ; les montants restent des entiers en centimes. | Définir au bloc 1 la liste contrôlée d’unités et le schéma exact, sans mélanger quantité et montant financier. |

### Contrôles finaux avant livraison et mise en production

- **Validation comptable :** à la toute fin du projet, faire examiner par le comptable la numérotation, les mentions, taxes, règles d’émission et de conservation des factures B2B, les taxes et mentions des frais, ainsi que les colonnes et règles comptables des exports de documents. Cette validation est un gate avant la livraison/mise en production et avant toute émission de facture définitive. Jusque-là, les factures générées restent des brouillons clairement identifiés.
- **Validation juridique et données personnelles :** à la toute fin du projet, vérifier les mentions, les bases et règles de consentement promotionnel, les droits des personnes, ainsi que les journaux d’hébergement et de services tiers. La matrice des données et ses durées/exceptions de conservation sont déjà validées et doivent être appliquées telles quelles.
- **Demande vendeur :** l’administration configure les pièces nécessaires selon la forme juridique et l’activité, sans demander d’éléments superflus ; les compléments sont motivés et l’accès au dossier est réservé aux personnes habilitées. Le formulaire couvre l’identité, l’entreprise, SIRET, TVA si disponible, activité, adresse et produits proposés. Les durées et actions de conservation suivent la matrice et les exceptions validées par le client.
- **Notification promotionnelle :** les messages de service liés au compte, à la commande et à la livraison sont séparés des promotions ; les promotions respectent les préférences et exigences de consentement applicables.

Ces validations sont les derniers gates avant livraison et mise en production ; elles ne rouvrent pas les décisions métier approuvées. Aucun document ne sera présenté comme facture définitive avant la validation comptable.

### Détails fonctionnels déjà cadrés pour les blocs

- Comptes : confirmation de la nouvelle adresse avant changement ; fermeture d’un compte ordinaire demandable par l’utilisateur, mise en attente tant que des commandes sont en cours, puis révocation des sessions et traitement des données selon les règles de conservation validées. Les commandes et documents comptables gardent le lien nécessaire à leur conservation légale.
- Rôles : profils acheteur, vendeur/responsable, collaborateur vendeur, administrateur de groupe et administrateur plateforme ; un compte peut cumuler les droits acheteur et vendeur. Les comptes privilégiés sont nominatifs ; les suspensions et changements de rôle sont motivés et audités.
- Boutique : modifications opérationnelles (horaires, disponibilité, catalogue) possibles par les droits vendeurs ; changements d’identité légale, propriétaire ou coordonnées sensibles nécessitent une validation plateforme.
- Commandes : aucun changement de lignes, prix ou payeur après accord sans consentement de l’acheteur. Les annulations/refus et corrections de règlement sont tracés ; les retours/remboursements éventuels sont gérés hors plateforme conformément à la politique du vendeur et aux obligations applicables.
- Groupes : un membre ne peut passer commande qu’en son nom ; il peut appartenir à plusieurs groupes et choisit un seul groupe pour chaque commande groupée. Le membre quitte le groupe lui-même ; l’administrateur peut le retirer avec motif. L’administrateur de groupe ne voit ni commande, ni montant, ni statut de règlement individuels.
- Livraison : l’acheteur choisit un point individuel actif ; la boutique confirme le créneau après acceptation. En groupe, le vendeur fixe jour/créneau et accepte le lieu commun proposé par l’administrateur du groupe. Les changements confirmés sont historisés et communiqués aux personnes concernées.
- Contenus et échanges : favoris privés ; suivi de boutique facultatif ; fil général des publications de boutiques. Pas d’avis ni de notes publics en V1 ; réexaminer cette fonctionnalité après la V1 si le client la demande. La messagerie interne accepte les pièces jointes PDF/JPEG/PNG dans les limites et avec les contrôles définis au bloc 0.
- Administration : les administrateurs plateforme peuvent agir sur les utilisateurs, boutiques, produits, commandes et contenus pour les fonctions décrites au cahier. Les accès aux données personnelles/conversations et les actions sensibles sont motivés et audités ; les mots de passe et données de carte ne sont jamais visibles.
- Indicateurs et exports : tableaux de bord vendeur et plateforme selon les rôles ; exports contrôlés des données autorisées et journalisés. Import du catalogue en CSV par code produit unique, avec aperçu, permission explicite et blocage total en cas d’erreur ; aucun import de commandes ou de paiements en V1.

### Évolutions explicitement reportées après la V1

- Paiement en ligne.
- Abonnements payants ou récurrents proposés aux utilisateurs ou vendeurs ; le suivi gratuit des boutiques par les acheteurs reste inclus.
- Espace fournisseur.
- Notes et avis publics, à réexaminer après la V1 uniquement si le client les demande.
- Toute fonctionnalité nouvelle non décrite dans les quatre cahiers, à prioriser après les tests de la V1.

## 5. Rappels de conformité permanents

- Appliquer le moindre privilège et vérifier chaque accès côté serveur ; masquer un bouton dans l’interface ne constitue pas une autorisation.
- Tous les identifiants tenant/utilisateur/rôle sont établis côté serveur et exclus des paramètres autorisés du client.
- Chaque ressource métier est scoppée au tenant approprié et autorisée par Pundit ; les accès par identifiant ne remplacent jamais le scope.
- Tester explicitement les refus d’accès, les tentatives IDOR, l’escalade de privilèges et l’absence de fuite entre tenants.
- Chaque clé étrangère requise est non nullable, contrainte par clé étrangère et indexée.
- Les listes sont paginées ; les chargements évitent les N+1.
- Les montants utilisent des entiers en centimes ; aucun `float` pour les montants financiers.
- Les opérations critiques de stock/commande sont transactionnelles et protégées contre les accès concurrents.
- Les entrées utilisateur ne sont jamais rendues avec `raw` ou `.html_safe` sans justification sûre.
- Protéger sessions, jetons de récupération, formulaires, imports/exports, uploads et notifications selon leur menace et leur sensibilité.
- Ne jamais journaliser de secrets ou de données sensibles sans nécessité documentée ; appliquer une rétention définie aux journaux d’audit.
- Les interfaces sont mobile-first, en français via I18n ; les interactions JavaScript passent par Stimulus et Turbo.
- Les secrets ne sont pas inscrits dans le code ou les documents.
- Les seeds sont idempotents et les tests couvrent permissions, isolation tenant et transitions métier.

## 6. Vérifications de fin de bloc

À la clôture de chaque bloc, consigner :

- périmètre effectivement livré et éléments reportés ;
- décisions client prises et éventuelles dérogations explicitement acceptées ;
- migrations et changements de schéma, le cas échéant ;
- tests exécutés et résultats ;
- vérifications de sécurité et d’isolation pertinentes ;
- documentation mise à jour ;
- validation explicite autorisant le passage au bloc suivant.

Pour les changements de fonctionnalité, les consignes du dépôt demandent aussi de lancer en fin de fonctionnalité `bin/rubocop -a`, `bin/brakeman`, `bin/bundler-audit` et `bin/rails test`. Toute autocorrection ne doit toucher que les fichiers du périmètre autorisé et ses effets doivent être relus.
