# Plan détaillé de développement — YooMarkeet / Yoo-Drive

## 1. Objet et règles de pilotage

Ce document organise la réalisation de la plateforme à partir des cahiers des charges de travail :

- compte utilisateur ;
- compte vendeur Yoo-Drive ;
- administrateur de groupe ;
- administrateur de la plateforme.

**Cadrage initial : bloc 0 clôturé et approuvé ; bloc 1 et le plan complet approuvés par le client.** Maxime Marty est désigné administrateur global et responsable des validations métier, de la recette, de la sécurité et des données personnelles. La matrice des données, ses durées de conservation et ses exceptions sont validées. Les validations juridiques et comptables sont explicitement reportées à la toute fin du projet, juste avant la livraison et la mise en production. Aucun compte administrateur partagé ni remplaçant n’est prévu à ce stade. Le cadrage et les autorisations préalables sont approuvés ; le développement n’était pas commencé au moment de cette mise à jour documentaire.

Le projet doit être réalisé **bloc par bloc et dans l’ordre**, sauf exception explicitement validée ci-dessous. Un bloc n’est terminé que lorsque ses livrables, critères d’acceptation, tests et documentation sont vérifiés. **Aucun bloc suivant ne commence avant la clôture explicite du bloc en cours sans accord distinct.** Une dépendance ou une décision en attente bloque les seuls éléments concernés ; elle ne doit pas être remplacée silencieusement par une supposition.

### État courant — clôture du bloc 13 validée le 26/11/2026

Le bloc 12 est commencé mais reste en pause et non clôturé ; Brevo et les SMS restent désactivés. Les travaux du bloc 13 constituent une exception à l'ordre prévu, sans valider ni clôturer le bloc 12. Le client a clôturé explicitement le bloc 13 avec les réserves et reports de la section 19 : les trois tableaux de bord sont livrés en lecture seule, mais les critères non démontrés ne sont pas déclarés satisfaits. Aucun autre incrément ni le bloc 14 ne commence sans validation distincte. Les bilans datés ci-dessous conservent les autorisations et états historiques à leur date.

Pas d'envoi réel, de migration hors test, de commit ni de push. Aucun provisionnement ou déploiement n'est autorisé par cette clarification.

### Séquence fonctionnalités, design et déploiement — décision du 18/11/2026

1. Terminer les fonctionnalités bloc par bloc et tester les parcours avec les interfaces actuelles, qui restent provisoires.
2. Une fois les fonctionnalités implémentées et les maquettes validées par le client transmises, intégrer le design final. Les références et maquettes de travail existantes ne déclenchent pas la refonte. Retester les parcours concernés sur mobile et sur ordinateur.
3. Attendre la validation de l’ensemble du site par le client **et** le porteur du projet avant toute mise en préproduction ou en production. Render est la cible privilégiée pour les deux environnements ; Hetzner est écarté et son chiffrage n’est plus d’actualité. À ce stade, aucun déploiement, aucune création de ressources et aucune dépense.
4. Après ce double feu vert et l’autorisation de provisionnement, effectuer la recette sur une **préproduction Render isolée**, avec des données synthétiques, sans copie de données ni réutilisation des secrets de production.
5. N’envisager la mise en production qu’après réussite de cette recette, revues juridique et comptable finales, et accord explicite du porteur du projet. Cet accord ne lève pas à lui seul les garde-fous du checkout ou de Twilio.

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

- Ruby 4.0.10, Rails 8.1.4.1, PostgreSQL ;
- authentification Rails native et `bcrypt` ;
- `acts_as_tenant` pour l’isolation multi-tenant, Pundit pour les autorisations ;
- Pagy, AASM, money-rails, Active Storage avec `image_processing` ;
- Propshaft, Importmap, Turbo, Stimulus, Tailwind CSS et ViewComponent ;
- Solid Queue, Solid Cache et Solid Cable ;
- pas de Redis, Sidekiq, Devise, React, Vue, Webpack ou paiement Stripe dans le périmètre actuel.

Les versions effectives des dépendances sont celles du `Gemfile.lock`. Avant toute intervention touchant les données, consulter `db/schema.rb` et les annotations des modèles disponibles.

Le 20/11/2026, la version cible de Ruby est passée de 4.0.9 à 4.0.10 ; `.ruby-version` et le `Dockerfile` sont alignés. Les bilans antérieurs conservent leur version historique : leurs résultats ne constituent pas une validation sous 4.0.10. Vérifier les dépendances, la suite Rails et navigateur, les contrôles de qualité et la construction de l'image avec cette version avant de considérer la mise à jour validée. Les changements préexistants de `Gemfile.lock`, notamment Bundler, restent à examiner séparément.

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
| Exports | Confirmé | Permettre l’export des commandes, clients, documents et indicateurs dans un format compatible avec un tableur de type Excel, par exemple CSV, ainsi qu’en PDF. Pour les documents, le PDF conserve leur présentation et le CSV présente une ligne par article ou prestation, avec des colonnes permettant de retrouver le document associé. Le responsable de boutique et les collaborateurs explicitement autorisés peuvent exporter uniquement les données auxquelles ils ont accès. Les autres rôles, dont les administrateurs de groupe, n’ont aucun droit d’export par défaut. L’administrateur global ne dispose pas d’un export général ; un export exceptionnel indispensable au support ou à la conformité doit être motivé, limité aux données nécessaires et journalisé avec auteur, date et objet/type, sans conserver son contenu dans le journal. Les fichiers d’export sont accessibles uniquement dans une session autorisée et supprimés automatiquement 24 heures après leur génération ; ils peuvent ensuite être régénérés par une nouvelle demande autorisée, sauf exception validée pour les indicateurs vendeur décrite au bloc 14. | Les colonnes de document et règles comptables à valider par le comptable sont mises en attente jusqu’à la fin du projet. |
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

### Statut et analyse — clôturé explicitement par le client le 17/11/2026

- Bloc 10 clôturé explicitement par le client le 16/11/2026. Architecture du bloc 11 validée explicitement le même jour, puis implémentation et vérifications terminées le 16/11/2026 ; résultats et tableau de critères ci-dessous.
- **Clôture du bloc 11 validée explicitement le 17/11/2026** sur la base de ce bilan et des vérifications consignées. Les reports aux blocs 12 et 13 restent des critères obligatoires de leurs blocs. Cette clôture ne valide aucune nouvelle durée de conservation et ne lève aucun préalable de production. Seules l'analyse et l'architecture du bloc 12 sont autorisées, pas son implémentation.
- Précisions validées : inclure les commandes soumises dans les accords collectifs sans acceptation vendeur implicite ; rendre une proposition obsolète si son périmètre change ; contexte groupe explicite avec tarif groupe sans cumul professionnel et habilitations B2B préservées ; annonces consultables sans promotion poussée, conversations/préférences au bloc 12. Aucune nouvelle durée de conservation n'est autorisée.
- Fondations inspectées : commandes individuelles et B2B, panier unique par acheteur/boutique, tarifs par type de client, stock transactionnel, propositions de remise, groupes/adhésions/invitations, notifications et anonymisation. Stack au moment de cette analyse : Ruby 4.0.9, Rails 8.1.4.1, PostgreSQL, `acts_as_tenant` 2.2.2, Pundit 2.5.2, AASM 6.0.0, Pagy 43.8.2 et Hotwire ; aucune dépendance nouvelle proposée.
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

**Aucun nouveau report métier n'est introduit. Aucun critère implémentable du bloc 11 ne reste en échec. Le client a validé sa clôture le 17/11/2026. L'implémentation du bloc 12 n'est pas commencée et le checkout reste bloqué en production.**

---

## Bloc 12 — Messagerie, actualités et notifications

### Décision du 23/11/2026 — remplacement de Twilio par Brevo : architecture proposée, sans implémentation

L'utilisateur choisit **Brevo pour les SMS** en remplacement de Twilio Messaging et Verify. Les décisions, tarifs, pilotes et formulations Twilio ci-dessous sont conservés comme **historique**, non comme plan d'activation actuel ; aucun résultat Twilio hors réseau ne vaut validation Brevo. Les SMS restent désactivés et le bloc 12 en pause. Aucun compte, achat, appel API ou SMS réel sans accord distinct ; l'essai réel reste obligatoire au bloc 12 avant production. Les interfaces restent provisoires, NVDA est prévu après le design final et le checkout de production reste bloqué. Aucun déploiement ni ressource Render sans validation préalable.

#### Contrat Brevo vérifié dans la documentation publique le 23/11/2026

| Point | État vérifié et décision proposée |
|---|---|
| Endpoint | [Référence officielle](https://developers.brevo.com/reference/send-async-transactional-sms) : `POST https://api.brevo.com/v3/transactionalSMS/send`, JSON et en-tête `api-key`. L'ancien `/v3/transactionalSMS/sms` est [déprécié](https://developers.brevo.com/changelog/2025/5/1), même s'il reste provisoirement opérationnel. Proposer `Net::HTTP`, sans SDK fournisseur ni nouvelle gem, clé lue depuis les credentials ; aucun secret dans le dépôt ou les journaux. |
| Champs | `sender`, `recipient`, `content`, `type: transactional` et `tag` sont documentés. Le numéro accepte 6 à 15 chiffres, avec `+` facultatif ; conserver E.164 en interne et valider sa conversion à l'interface. `YooMarkeet` contient **10** caractères et respecte la limite API de 11 alphanumériques, sans préjuger de son approbation par Brevo. |
| Expéditeur France | Brevo indique que l'[enregistrement par pays](https://help.brevo.com/hc/fr/articles/28255350696466-Enregistrer-un-ID-d-exp%C3%A9diteur-pour-envoyer-des-SMS) est obligatoire, y compris pour le transactionnel ; en France, seules lettres latines simples et chiffres sont acceptés, avec [réécriture possible](https://www.brevo.com/releases/sender-id-compliance/). Confirmer l'éligibilité de la marque, le titulaire, les justificatifs, les délais, coûts et l'expéditeur effectivement affiché avant tout essai. |
| Contenu et STOP | La limite de 160 concerne un **segment**, pas la longueur maximale de l'API. ASCII seul ne garantit pas un segment GSM-7 : les caractères d'extension peuvent compter double et certains caractères ASCII ne sont pas dans l'alphabet GSM. Proposer des modèles transactionnels contrôlés, un alphabet GSM-7 restreint et un comptage en septets, préfixes inclus, refusant plus de 160 septets avant réservation. Selon le [guide Brevo](https://developers.brevo.com/docs/transactional-sms-endpoints), un **code de désinscription** dans le contenu fait basculer le message en marketing même avec `type: transactional` ; ne pas en inclure dans ces modèles. Cela ne permet pas de requalifier une promotion en transactionnel. |
| Réponses | `201` contient un `messageId` **entier long** et signifie acceptation asynchrone, pas remise. Le représenter sans perte sous forme de chaîne décimale, sans supposer un SID Twilio. `400` et ses codes documentés comprennent notamment paramètres invalides et crédits insuffisants ; `429` est documenté pour les [limites API](https://developers.brevo.com/docs/api-limits). Les correspondances systématiques `401 = clé invalide` et `402 = crédits épuisés` ne sont pas établies pour cet endpoint : classer selon la réponse réellement documentée, sans exposer son corps, et traiter l'inconnu avec prudence. |
| Statuts et données | Les [événements SMS](https://developers.brevo.com/docs/transactional-webhooks) distinguent notamment accepté, envoyé, livré et échec ; le [rapport d'événements](https://developers.brevo.com/docs/transactional-sms-endpoints) existe aussi. `messageId`, et non le seul numéro, sert à une corrélation vérifiable. L'authentification, les rejeux et l'ordre des webhooks Brevo ne sont pas établis par les pages consultées : ne pas réutiliser la signature Twilio ni exposer de webhook avant revue et validation. L'absence de preuve de livraison reste `unknown`. |

#### Schéma et parcours OTP proposés — à valider avant migration

Le numéro reste personnel dans `user_phone_contacts`, chiffré et lié à sa révision ; cette table n'est pas une table métier de boutique. L'OTP prouve la possession uniquement : il ne donne pas le consentement aux alertes de livraison, qui reste une action séparée et révocable.

| Évolution proposée | Types, relations et invariants à valider |
|---|---|
| Nouvelle table `sms_verification_challenges` | Identifiant `bigint` ; clés étrangères indexées vers `users`, `user_phone_contacts` et la tentative `sms_attempts` de démarrage ; `contact_revision` entier non nul ; `phone_digest` HMAC non nul ; `code_digest` HMAC nullable avant génération ; compteur d'échecs entier non nul, borné de 0 à 5 ; statut explicite, dates de génération, expiration et consommation nullables selon l'état, timestamps. Unicité de la tentative et index partiel garantissant un seul challenge actif par contact ; index sur expiration. Vérifier en base l'appartenance compte/contact, y compris par clé composite si nécessaire. Lier la vérification à la session à l'origine de la demande, sans empêcher sa révocation ou sa suppression ; préciser la clé étrangère nullable et l'invalidation à la fermeture de session avant migration. |
| Adaptation de `sms_attempts` | Conserver les lignes et l'audit existants ; ajouter une identification explicite du prestataire et adapter les validations et contraintes de référence (`SM`/`VE` aujourd'hui), l'index d'unicité fournisseur, les statuts, et l'obligation actuelle de jeton callback pour `delivery`. Une migration distincte devra traiter les données existantes **sans inventer leur provenance**, après inspection et validation ; aucune suppression ni réécriture de l'historique n'est autorisée par ce cadrage. |
| Budget et reçus | Réutiliser après adaptation `sms_budget_periods`, `sms_budget_buckets` et `sms_budget_reservations` : références, montants entiers, verrous, plafonds et rapprochement. `sms_callback_inboxes` et son processeur vérifient aujourd'hui des contrats Twilio ; concevoir séparément un éventuel reçu Brevo authentifié, sans attribuer son statut aux contrôles de signature Twilio. Aucun changement de rétention des historiques. |

**Création et vérification proposées :**
1. Une demande explicite d'un compte actif et vérifié crée, sous verrous et après contrôles de limites/budget, une tentative et un challenge en attente. Le job persistant ne contient que son identifiant ; aucun numéro, code, corps ou secret dans ses arguments.
2. Le worker réclame atomiquement une seule tentative, génère **en mémoire** six chiffres avec `SecureRandom.random_number(1_000_000)` et préserve les zéros initiaux. Il persiste seulement un **HMAC-SHA-256** du code lié à l'identifiant du challenge et à son contexte, avec une clé secrète dédiée hors base ; un simple SHA-256 est insuffisant face aux **un million** de codes possibles. Comparaison à temps constant ; rotation de clé et invalidation des challenges concernés à prévoir. Aucun code brut ou chiffré n'est persisté.
3. La génération fixe l'expiration à **10 minutes** ; juste avant l'appel, revalider sous verrou compte, session, contact, révision, challenge, coupe-circuit et budget. L'ordre des verrous doit être commun à l'envoi, au changement de numéro et à la vérification. La revendication et le digest sont durables avant l'appel ; si le processus s'interrompt après une émission possible, conserver `unknown` et la réserve, sans renvoi automatique. Si le job est perdu avant toute revendication, sa récupération est possible sans nouvel envoi.
4. Sous verrou, comparer le code, contrôler expiration et révision, compter atomiquement au plus **5 essais**, y compris les saisies invalides, puis consommer le succès une seule fois et mettre `verified_at` sur le contact courant. Une soumission concurrente ou un rejeu ne vérifie pas deux fois ; réponses génériques contre l'énumération. Si le départ est incertain mais que le code a été reçu, sa saisie peut prouver la possession : la tentative d'envoi et sa réserve restent toutefois incertaines jusqu'au rapprochement. L'accusé de livraison ne vérifie jamais le numéro.
5. Un renvoi explicite crée un nouveau code et invalide l'ancien sans prolonger son délai ; les compteurs d'abus restent cumulatifs par utilisateur et empreinte de numéro. Maintenir **3 demandes/15 minutes et 5/jour**, sous verrous persistants partagés entre processus ; ajouter des limites globales et par adresse IP/proxy fiable. Le délai proposé de **60 secondes** entre renvois et tout plafond supplémentaire restent à arbitrer, sans remplacer les limites déjà validées.

#### Budget, données et garde-fous du pilote

- **Aucun prix Brevo France ni plafond n'est validé.** Brevo indique des [crédits prépayés à partir de 100](https://help.brevo.com/hc/fr/articles/4409354969746-Personnaliser-votre-offre-avec-des-add-ons), dont le prix varie selon le pays ; le tarif exact France, le nombre de crédits par segment, l'avance minimale en euros, TVA, frais, remboursement, restrictions et recharge automatique restent à confirmer par écrit. Les montants, tarifs et hypothèses du pilote Twilio ne sont pas transposables ; le plafond de 2 USD était une proposition Twilio, pas une autorisation Brevo.
- Avant tout départ, réserver atomiquement le **coût maximal documenté**, segments, frais et taxes compris, dans une devise et des unités entières explicitement approuvées ; plafonds global, compte et numéro pseudonymisé. Sans borne de prix fiable, aucun essai. Séparer avance prépayée, plafond de dépense et seuil d'arrêt ; un solde ou une alerte fournisseur ne constitue pas un plafond dur sans confirmation écrite. Toute incertitude conserve la réserve ; rapprochement motivé, attesté et audité avec MFA, sans renvoi automatique.
- Pilote futur proposé : numéro volontaire unique autorisé par HMAC, période et budget approuvés, coupe-circuit applicatif et secret fournisseur révocable, SMS désactivés pour tous les autres, arrêt sur coût/segment incohérent, limite ou état incertain. Statut et coût à rapprocher par console ou événements lorsque la correspondance est probante ; aucune preuve déduite d'un simple `201`. Les tests réels de callbacks, s'ils sont retenus, restent bloquants avant production et leur report au bloc 15 ne valide pas leur sécurité.
- Les [conditions Brevo](https://www.brevo.com/legal/termsofuse/) comprennent un DPA et indiquent que les messages sont stockés ; l'[aide Brevo](https://help.brevo.com/hc/fr/articles/4445508727698-Acc%C3%A9der-aux-logs-transactionnels-des-SMS-et-g%C3%A9rer-leur-p%C3%A9riode-de-conservation) indique une conservation **sans limite par défaut** des logs SMS et un réglage de 1 à 60 mois, rétroactif. Vérifier expressément si numéro et OTP figurent dans les contenus/logs, masquage, sous-traitants, régions, transferts, sauvegardes et effacement. Aucune durée ni purge n'est approuvée ici ; leur arbitrage et la revue contractuelle restent préalables à l'essai.
- Le transactionnel est défini par sa finalité réelle, pas par l'absence de STOP : aucun contenu promotionnel dans l'OTP ou l'alerte urgente. La [CNIL](https://www.cnil.fr/fr/communication-electronique-quelles-regles) distingue les communications nécessaires et la prospection ; la qualification juridique, l'information des personnes et les règles françaises applicables restent à faire valider. Les alertes SMS du projet exigent toujours numéro vérifié **et consentement distinct**, même si une autre base légale pourrait être examinée pour un autre usage.

#### Réutilisation, ordre de livraison et tests proposés

- **Réutilisable sous réserve d'adaptation et de non-régression :** contact chiffré, révision et consentement, HMAC, plafonds persistants, réservation atomique, revendication, audit et rapprochement. Les scénarios hors réseau et tests de concurrence existants sont une base, pas une preuve Brevo.
- **Spécifique Twilio à remplacer ou retirer ultérieurement après validation :** `TwilioSmsGateway`, logique Verify distante, validation et route de callback Twilio, règles de SID, `twilio-ruby`, configuration, messages et documentation associés. Ne rien supprimer maintenant ; conserver les historiques et adapter explicitement les dépendances avant toute suppression. Le README et le texte de l'interface mentionnent encore Twilio : leur actualisation fera partie de l'implémentation validée, pas de ce seul cadrage.
- **Ordre proposé :** validation du schéma et des décisions ouvertes ; migrations et modèle OTP ; contrôles métier/worker et budget ; adaptateur Brevo strictement hors réseau ; parcours et états I18n ; tests et audits ; éventuel transport réel désactivé ; puis seulement pilote séparément autorisé.
- **Tests hors réseau :** génération uniforme avec zéros initiaux, absence de code brut en base/jobs/logs, HMAC et clé absente, 10 minutes exactes, 5 essais, rejeu et doubles validations concurrentes ; limites 3/15 minutes et 5/jour par compte et numéro, refus du changement de numéro ou de session, abus et course changement/envoi. Tester doublons de jobs, crash avant/après départ, refus de renvoi après incertitude, réservation concurrente, 201 sans preuve de livraison, erreurs 400/429 et réponses inattendues, `messageId` long, GSM-7/segments, expéditeur et classification transactionnelle. Le faux transport ne fait aucun appel réseau et son résultat est étiqueté **simulation**, jamais « SMS livré ».

**Décisions ouvertes avant code :** validation explicite de cette architecture et des migrations, liaison à la session, politique de renvoi et limites supplémentaires ; puis accord séparé sur prix, budget, expéditeur, traitement des données, compte, achat et essai réel. Aucun de ces accords n'est présumé.

### Statut — architecture validée le 17/11/2026, implémentation autorisée

- Le client a clôturé explicitement le bloc 11 puis validé l'architecture du bloc 12 le 17/11/2026 avec les décisions complémentaires ci-dessous. L'implémentation incrémentale du seul bloc 12 est autorisée. Aucun résultat de test des blocs précédents ne vaut recette du bloc 12.
- Périmètre : échanges individuels, boutique, groupe et support ; pièces jointes privées ; annonces et ciblages confirmés ; préférences par catégorie/canal ; notifications indispensables ; SMS urgents de remise vérifiés et consentis ; signalement/modération et suspension/réactivation de groupe. Aucune messagerie minimale ni fonctionnalité reportée n'est réputée déjà livrée.
- Hors périmètre : paiement, émission fiscale, exports et tableaux de bord généraux des blocs 13–14. Les seuls écrans de modération indispensables à la messagerie sont dans ce bloc. Les permissions collaborateurs restent à intégrer et tester au bloc 13, sans leur donner un accès provisoire.
- Conserver le blocage de production du checkout, les documents « BROUILLON — NON ÉMIS », les propositions B2B 36/12 mois non validées et désactivées, l'absence de durée/purge des preuves de désignation et les revues juridique/comptable de fin de projet.

#### Décisions explicites du 17/11/2026 et limites

- Conversations directes et support globales sans boutique, limitées aux participants ; chaque consultation administrateur motivée, sous MFA et journalisée. Aucune exception implicite liée au rôle plateforme.
- **Historique groupe : uniquement les messages publiés pendant la période d'adhésion active courante.** Départ/exclusion : révocation immédiate. Réadhésion : nouvelle période, sans récupération des anciens messages, y compris ceux de la précédente adhésion. Cette décision remplace la proposition initiale d'historique antérieur consultable.
- Application/e-mail maintenus pour les notifications indispensables. E-mails de messages directs activés par défaut et désactivables ; annonces de groupe, actualités, promotions et SMS désactivés par défaut. Consentements promotions et SMS distincts ; désactiver l'alerte ne masque pas un message autorisé.
- Paramètres centralisés validés : sujet 200 caractères, corps 10 000 ; 20 envois par compte et contexte sur 3 minutes ; challenge téléphone 10 minutes, 5 essais, 3 demandes/15 minutes et 5/jour. Ajouter protections par numéro et plafond global contre abus/coûts, sans émission ni dépense avant validation des conditions Brevo et du budget.
- Conservation validée : messages liés à une commande 24 mois après terminaison réelle de la commande ; support 12 mois après clôture ; messages sans commande 24 mois depuis leur création. Les pièces suivent chaque message ; litige suspendant les purges, sans remise à zéro du délai. La clôture d'un support ne doit pas être inventée à partir d'une simple inactivité.
- Aucune purge des historiques de consentement, coordonnées téléphoniques ou traces SMS avant proposition séparée d'une durée et validation du client. Ne pas déduire leur échéance des messages ou des challenges.
- Twilio Programmable Messaging + Verify choisi par le client le 18/11/2026 en raison de son expérience antérieure. Aucun compte/crédit créé ni dépense engagée sans accord distinct. L'intégration réelle et l'essai prestataire restent obligatoires pour clôturer le bloc 12 ; configuration absente = critère bloqué, pas réussite simulée ni report automatique.
- Bloc 13 interdit avant clôture explicite du bloc 12. Checkout de production toujours bloqué.

### Contexte inspecté avant implémentation et réutilisation

| Socle réel | Réutilisation et écart à traiter |
|---|---|
| Schéma et modèles | `users` porte les préférences globales `service_email_notifications`, `promotional_emails_enabled`, `promotional_consent_at`, mais aucun numéro personnel vérifié ni suspension de compte. Pas de tables de conversations/messages/préférences granulaires. `groups` possède déjà l'état `suspended`, son horodatage et son motif ; le workflow de suspension plateforme/réactivation reste à réaliser. |
| Notifications | `OrderNotification`, `GroupNotification` et leurs jobs fournissent traces privées, tentatives/erreurs et mécanismes de reprise. Les commandes groupées notifient déjà leurs acheteurs, même sortis du groupe. Les informations de compte passent notamment par les mailers de compte et les événements de sécurité : compléter la présence dans l'application, sans remplacer aveuglément les parcours de vérification/récupération. |
| Offres et actualités | `WeeklyOfferWorkflow` fournit aperçu signé, révision, publication atomique et ciblage historique. `ShopPost` et le suivi de boutique existent. Réutiliser leurs sources ; aucune nouvelle copie commerciale ne doit être publiée ou poussée implicitement du seul fait de cette intégration. |
| Fichiers | Active Storage privé, routes publiques désactivées, références directes `blob_id` et `ClamAvDocumentScanner` via ClamD privé. Le circuit vendeur actuel n'impose pas les mêmes limites que les messages : créer le workflow propre au message, réutiliser le scanner, ne pas modifier les limites des dossiers vendeurs. |
| Autorisations et concurrence | Authentification native, Pundit, `acts_as_tenant`, sessions persistées/MFA administrateur, `ModerationAccess` et `PlatformAdminAccessLog`. Conserver l'ordre acteur `FOR NO KEY UPDATE` → session → boutique pour les chemins boutique, sans verrou de compte destinataire acquis après boutique. |
| Conservation | La configuration enregistre déjà conversations et pièces jointes à 24 mois, différées au bloc 12 ; la matrice fait partir le délai de la clôture de la commande liée. Les conversations sans commande liée n'ont pas de déclencheur validé. Les signalements et décisions relèvent des catégories de modération existantes, à mapper explicitement, pas d'un délai inventé. |
| Stack et design | Au moment de cette analyse : Ruby 4.0.9, Rails 8.1.4.1, Pundit 2.5.2, `acts_as_tenant` 2.2.2, Pagy 43.8.2, AASM 6.0.0, Active Storage et Hotwire ; versions verrouillées conservées. La maquette prévoit fil de messages, fichiers en quarantaine, signalement et préférences. Reprendre cartes, couleurs et composition mobile à 375 px, sans son JavaScript inline ni ses préférences regroupant deux canaux. |

### Frontières d'accès validées — référence d'architecture

Les conversations de groupe et de boutique sont des données de boutique : `shop_id NOT NULL`, `acts_as_tenant :shop`, clés composites et policies. Mais une conversation entre comptes ou avec le support plateforme ne peut pas recevoir une boutique fictive : un utilisateur peut n'avoir aucune commande et aucune boutique.

**Architecture validée : une enveloppe de conversation à portée explicite**, `scope_kind` parmi `direct/shop/group/support`, avec `shop_id` obligatoire pour `shop/group` et nul pour `direct/support`. Les messages et pièces jointes héritent exactement cette portée. Les tables de préférences, coordonnées et notifications personnelles sont rattachées à `user_id`, comme les sessions/événements de compte existants, pas à une boutique arbitraire.

Il s'agit d'une **exception explicitement validée le 17/11/2026** à la règle générale des nouvelles tables métier toutes tenantées par boutique, nécessaire aux échanges globaux prévus par les cahiers. Pour les tables mixtes, le scope global n'est jamais un accès public : `policy_scope` impose la participation personnelle ; les branches boutique ajoutent le tenant. Toute utilisation de `without_tenant` reste localisée au routage de ces enveloppes ou à l'accès plateforme motivé, jamais à une recherche libre de messages.

- Conversation directe : comptes nominatifs explicitement sélectionnés, deux participants ; pas d'annuaire révélant les adresses de tous les utilisateurs. Proposition de démarrage depuis un contexte autorisé existant ou un identifiant exact, sans énumération de comptes. Le support MFA peut initier un échange avec un compte conformément au cahier.
- Conversation boutique : responsable de la boutique et interlocuteur personnel autorisé ; un contact B2B n'est pas un compte et une permission de commande ne donne pas accès aux conversations d'autrui.
- Conversation groupe : vendeur de la boutique et adhérents courants autorisés ; principal/suppléant sans privilège de lecture des conversations privées des membres. L'appartenance active reste vérifiée à chaque lecture, téléchargement et écriture ; la table des participants ne devient jamais une autorisation périmée.
- Historique validé : les membres ne consultent que les messages publiés pendant leur période d'adhésion active courante ; un membre sorti/exclu n'en consulte plus aucun. Une réadhésion ouvre une nouvelle période et ne réautorise pas les messages précédents. Les droits fichiers et notifications suivent la même frontière.
- Groupe suspendu : anciens membres toujours refusés ; participants encore habilités en lecture seule. La suspension ne doit donc pas réutiliser un scope qui exige sans distinction `group.active?` pour lire. Support toujours accessible.
- Accès plateforme hors participation : MFA, besoin support/modération/conformité, motif borné dans le temps lié à la session, journalisation de chaque consultation sensible et fichier ; aucun droit général silencieux sur les conversations.
- Aucun droit collaborateur implicite. Au bloc 13, autorisation messagerie explicite, isolation des boutiques, révocation immédiate et refus d'héritage des rôles plateforme/groupe : critères obligatoires, pas tests annoncés au bloc 12.

### Schéma proposé — champs, contraintes et relations

Noms anglais, identifiants `bigint`, dates `datetime`, contenu `text` échappé et métadonnées structurées `jsonb` avec liste de clés autorisées. Clés étrangères et index sur les associations/filtres ; états contraints en base et révisions non négatives ; index `(created_at, id)` pour pagination stable. Aucune coordonnée ni liste de destinataires n'est placée dans un job.

| Tables / évolution proposées | Champs et relations | Invariants structurants |
|---|---|---|
| `conversations` | `scope_kind string`, `shop_id bigint` conditionnel, `group_id bigint` optionnel, `created_by_id bigint`, `subject string`, `status string`, `revision integer` | `group_id` obligatoire seulement pour `group`, cohérent avec boutique ; `direct/support` sans boutique/groupe. Index unique partiel sur `group_id` pour le fil commun ; aucune unicité artificielle sur les autres fils. États `open/closed` distincts de la suspension du groupe. |
| `conversation_participants` | `conversation_id`, `user_id`, `joined_at`, `revoked_at`, `last_read_message_id` optionnel | Unicité conversation/utilisateur ; marqueur de lecture appartenant au même fil ; participants déterminés côté serveur. Les droits groupe/boutique sont revérifiés dynamiquement ; la ligne historique n'accorde pas l'accès après révocation. |
| `messages` | `conversation_id`, portée boutique conditionnelle, `author_id`, `body text`, `status string`, `idempotency_key string`, `published_at`, `order_id` optionnel, `communication_id` optionnel | États `pending_scan/attachment_failed/awaiting_text_confirmation/published/hidden` ; pas de modification silencieuse après publication. Unicité conversation/auteur/clé ; commande du même contexte et autorisée, aucune commande imposée pour parler. Les messages liés à une commande privée ne sont pas publiés dans le fil partagé. |
| `message_attachments` | `message_id`, portée identique, `blob_id` optionnel unique, `scan_status`, `scan_result`, `scanned_at`, `position integer` | Positions 1–3 uniques par message et quota contrôlé sous verrou ; PDF/JPEG/PNG seulement, taille réelle ≤ 10 Mo par fichier selon la convention binaire déjà employée (`10.megabytes`, valeur exacte affichée). Suppression du blob rejeté, aucune URL publique. Réutilisation d'un blob tiers refusée. |
| `communications` | portée `shop/platform`, `shop_id` conditionnel, `author_id`, `category string`, `subject`, `body`, `status`, `revision`, `target_rules jsonb`, `weekly_offer_id` ou `shop_post_id` optionnel, `confirmed_at`, `idempotency_key` | Brouillon → aperçu → confirmation ; catégories facultatives distinctes des événements de service fermés. Une communication publiée est immuable ; sources/cibles boutique cohérentes. Index auteur/état/date et unicité auteur/clé. |
| `communication_recipients` | `communication_id`, `user_id`, `group_id` optionnel, `channel`, `status`, `suppression_reason`, `confirmed_revision` | Ciblage confirmé figé sans liste exposée aux destinataires ; unicité communication/utilisateur/canal, et traçabilité des contextes groupe sans double e-mail. Droits/consentements recontrôlés avant départ ; aucun nouveau destinataire ajouté après confirmation. |
| `notification_preferences`, `notification_preference_events` | `user_id`, `category`, `channel`, `enabled boolean`, `revision` ; événements auteur/session/date, ancienne/nouvelle valeur, origine et version du libellé de consentement | Unicité utilisateur/catégorie/canal. Historique append-only, retrait enregistré sans IP. Catégories `direct_messages/group_announcements/shop_news/promotions/urgent_delivery_sms`. Aucune préférence ne désactive les événements de service indispensables. |
| `personal_notifications` | `user_id`, `kind`, référence typée et contrainte à l'événement de compte/message/communication source, `read_at`, `idempotency_key` | Inbox personnelle pour les sources non couvertes ; pas de recopie des secrets de vérification/récupération ni du corps privé. Les notifications commande/groupe existantes gardent leurs sources et règles ; vue unifiée par projections, sans migration destructive de l'historique. |
| `notification_deliveries` | source personnelle/communication/notification existante, `recipient_id`, `channel`, `status`, `attempts`, `next_attempt_at`, `last_error_code`, `provider_reference`, `idempotency_key` | Source valide et destinataire cohérent ; un état par source/destinataire/canal. Sert aux nouveaux canaux/messages, sans doubler les e-mails déjà envoyés par les jobs commandes/groupes. Index des échéances et erreurs, aucun corps/téléphone/secret en JSON. |
| `user_phone_contacts`, `phone_verification_challenges` | `user_id`, numéro E.164 chiffré, `verified_at`, `revision` ; challenge lié utilisateur/numéro/révision, vérificateur de secret ou référence opaque prestataire, `expires_at`, `attempts`, `consumed_at` | Un numéro courant par compte ; vérification invalidée au changement. Secrets ni bruts en base/logs/jobs, ni URL contenant le numéro. Chiffrement Active Record avec clés d'exploitation requises. Consentement SMS séparé, lié à la version du numéro. |
| `message_reports` | `message_id`, `reported_by_id`, `reason`, `status`, `closed_at`, contexte boutique hérité | Signalement seulement d'un message lisible au déclarant ; motif privé ; une demande active par auteur/message. La personne signalée ne reçoit ni identité du déclarant ni accès à sa demande. Signalement ne masquant/suspendant rien automatiquement. |
| `communication_moderation_events` | référence contrainte message/compte/groupe/signalement, `actor_id`, `action`, `reason`, `occurred_at`, ancienne/nouvelle valeur structurée | Historique append-only pour masquage, suspension/réactivation, décision et demande de révision. Aucun contenu de conversation dans le log technique ; lecture détaillée sous accès motivé existant. Réutiliser `RetentionHold` et `PlatformAdminAccessLog`, sans second système de litiges/audit. |
| `users`, `groups` et sources existantes | suspension de compte : `moderation_suspended_at` et référence de décision ; `groups` réutilise statut/date/motif et ajoute si nécessaire l'état antérieur pour réactivation ; événements source liés aux nouvelles projections | Distinguer fermeture, suspension de compte et suspension de groupe. Ne retirer aucun rôle ni consentement de désignation automatiquement. Réactivation du groupe actif seulement si ses invariants de principal accepté sont satisfaits ; sinon erreur explicite, pas de nomination automatique. |

Pour les données boutique : clés composites `(id, shop_id)` et FKs correspondantes. Pour les enveloppes mixtes, une FK avec `shop_id NULL` ne suffit pas (PostgreSQL peut ignorer sa vérification) : conserver aussi les FKs simples obligatoires de parenté et des contraintes de cohérence null-safe en base, avec trigger limité à ces relations si nécessaire. Un message, un blob, un signalement ou une livraison ne peut changer de contexte par mass assignment. Les références de source typées sont contraintes, pas une association polymorphe non vérifiée.

### Parcours de messagerie et pièces jointes

1. Créer le fil depuis un contexte autorisé, puis publier le message via service transactionnel : acteur/session → boutique éventuelle → groupe éventuel → conversation → message/pièces triés. Corps texte échappé, pas de HTML actif ni Action Text supplémentaire. Bornes validées : sujet 200 caractères, corps 10 000, envois 20/3 minutes par compte et contexte ; erreurs localisées explicites. Lecture seule et contact support restent possibles selon la suspension.
2. À l'ajout, contrôler nombre, taille effectivement reçue, extension et MIME détecté par les outils déjà disponibles, sans se fier au navigateur. Refuser les incohérences, archives, SVG et exécutables. Les rejets de validation n'envoient pas automatiquement le texte.
3. Persister texte et pièces en quarantaine ; aucun participant autre que l'auteur n'accède à ce brouillon. Le scanner ne reçoit que des identifiants, traite le blob privé et publie seulement quand **toutes** les pièces requises sont saines. Recontrôler l'autorisation de l'auteur et la suspension juste avant publication.
4. Si une analyse détecte un malware ou échoue : refus explicite, blob supprimé ; aucun message textuel envoyé. Informer l'auteur dans l'application/par e-mail de service minimal ; action explicite « envoyer uniquement le texte » sur la révision actuelle, excluant toutes les pièces du message initial. Un rejeu ne publie qu'une fois ; remplacer une pièce relance analyse et confirmation. Pas de réussite simulée si ClamD est indisponible.
5. Ne pas tenir une transaction de verrouillage pendant l'analyse réseau : revendiquer l'analyse sous verrou puis revalider révision/blob/statut sous verrou à son retour. Une réponse de scan tardive ne republie pas une pièce supprimée, un message modéré ou un message dont l'auteur a perdu ses droits. Échec de suppression physique : téléchargement déjà interdit, tâche de purge durable et échec visible, pas blob accessible oublié.
6. Télécharger en passant par policy et parent autorisés, résultat sain, absence de masquage et absence de purge. Réponse privée `no-store`, `nosniff`, pièce téléchargée plutôt qu'HTML rendu ; pas de redirection vers URL de stockage réutilisable ni de lien Active Storage public.
7. Fil paginé, marqueurs non lus personnels, formulaires Turbo/Stimulus, labels/clavier et cartes 375 px. Proposition initiale : rafraîchissement HTTP autorisé via Turbo, sans diffuser de contenu privé dans un abonnement groupe persistant. Si Solid Cable est utilisé, n'émettre qu'une invalidation personnelle sans corps, puis relire via policy ; aucun stream conservant les anciens droits après départ. Aucune promesse de temps réel au détriment de la révocation.

### Catégories, ciblage et intégration des offres

| Catégorie | Application | E-mail | SMS |
|---|---|---|---|
| Compte/sécurité/vérification/récupération, états et actions commande/livraison, facturation, modération de service | Obligatoire pour les informations affichables ; aucun jeton secret ni détail avant authentification | Maintenu vers les adresses autorisées par le parcours ; aucune préférence facultative ne le coupe | Pas par défaut ; seulement cas urgent de remise autorisé ci-dessous |
| Message direct / boutique / support ordinaire | Message conservé et lisible dans sa messagerie autorisée | Préférence dédiée ; désactivation sans suppression du message | Non |
| Annonce générale de groupe | Consultation du fil autorisée ; alerte facultative distincte | Préférence dédiée | Non |
| Actualité de boutique suivie | Fil public existant inchangé ; alerte facultative distincte | Préférence dédiée, suivi ne valant pas consentement promotionnel | Non |
| Promotion / offre hebdomadaire commerciale | Consentement au canal pour toute alerte poussée ; consultation volontaire de l'offre conservée | Consentement promotionnel explicite + préférence canal | Non |
| Urgence de remise, dont changement confirmé lieu/plage groupés | Notification de service normale maintenue | Notification de service normale maintenue | Numéro courant vérifié, consentement SMS toujours valable, événement autorisé et nécessaire |

- Classification fixée par une liste fermée de sources de service ; aucun paramètre vendeur/admin permettant de déclarer un texte libre « indispensable ». Un échange support ordinaire n'est pas requalifié automatiquement en sécurité. Une annonce mélangée à une promotion suit la règle promotionnelle.
- Proposition de valeurs initiales à valider : e-mails de messages directs activés ; alertes facultatives de groupe/boutique et SMS désactivés tant qu'un choix n'est pas enregistré ; promotions désactivées sans preuve. Le message lui-même n'est jamais caché parce que son alerte est désactivée.
- Compatibilité : reprendre la preuve existante `promotional_consent_at` uniquement pour l'e-mail promotionnel déjà accepté, sans inventer un accord in-app ou SMS ; historiser l'import comme reprise d'une preuve existante avec date d'origine, pas comme nouveau consentement. Les options historiques ne doivent jamais couper les services obligatoires ; adapter aussi les call sites comme les alertes stock pour éviter un contournement par l'ancien booléen.
- Retrait simple depuis les préférences authentifiées ; toutes les sources consultent la même règle effective. Historiser chaque modification ; recontrôler avant chaque émission, y compris reprise de job.
- Annonce vendeur : préparer contenu, groupes ou boutiques suivies autorisés, catégorie et canaux ; aperçu signé liant auteur/session, révision du contenu, cibles et comptes exacts, nombres éligibles/exclus par type/canal, sans exposition de coordonnées. Proposition : validité 30 minutes comme les offres.
- Si contenu, groupes ou destinataires ont changé depuis l'aperçu, refuser la confirmation et demander un nouvel aperçu. Après confirmation, un retrait de consentement ou une sortie/suspension exclut un destinataire encore en attente ; ne jamais élargir le lot. Historiser les exclusions sans transformer l'envoi partiel dû à un retrait en « tout envoyé ».
- Intégration bloc 11 : action vendeur distincte pour diffuser l'offre déjà publiée aux conversations ciblées ; la publication d'une offre seule ne pousse toujours rien. L'offre est commerciale : pas d'e-mail ni d'alerte promotionnelle sans consentement. Un post référencé dans un fil de groupe reste consultable volontairement selon les droits ; présence dans le fil et envoi d'une alerte sont deux actions distinctes. Unicité offre/révision/groupe pour les rejeux.
- Envoi plateforme : mêmes aperçu, confirmation, classification et préférences pour sélection par profils/boutiques/comptes ; pas de conversation collective divulguant la liste à tous, ni CC/BCC révélant les adresses. Historique de contenu/cible/auteur disponible seulement aux personnes habilitées.

### Notifications fiables et SMS — critère obligatoire, pas option reportée

- Préserver les événements et jobs commandes/groupes existants, puis ajouter les projections/canaux manquants de manière idempotente. Écriture durable dans la transaction métier, enqueue après commit et rattrapage des lignes non planifiées : pas de notification avant rollback ni de dépendance à un seul callback réussi.
- Une ligne par source/destinataire/canal, reprise avec clé stable et état `pending/sending/sent/failed/suppressed/unknown`. Revalidation compte, droits, préférences, obsolescence et coordonnées avant émission ; erreurs classées et visibles, sans corps privé. E-mail/SMS de nouveaux messages contient expéditeur/contexte minimum et lien authentifié, pas la pièce jointe ni le texte sensible.
- Ne pas promettre exactement une remise SMTP : une coupure après acceptation distante peut laisser un état incertain. Exploiter l'idempotence prestataire quand disponible, rapprocher les statuts ; ne pas réexpédier aveuglément les états ambigus, surtout SMS payants. Les tentatives connues échouées suivent une reprise bornée et monitorée.
- Vérification du téléphone séparée du consentement : saisie E.164, challenge court à usage unique et tentatives bornées. Limites validées : expiration 10 minutes, 5 essais maximum, 3 demandes/15 minutes et 5/jour par compte, plus protections contre les abus par numéro et garde de coût globale. Ce TTL technique n'est pas une nouvelle durée de conservation métier.
- Recommandation : vérification gérée par le prestataire, avec référence opaque du challenge ; pas de stockage applicatif du code brut. Ne jamais mettre OTP/numéro dans jobs ou logs : le worker charge le numéro chiffré autorisé puis demande au prestataire d'émettre/vérifier son challenge. Si le prestataire ne propose pas cette capacité, présenter un complément d'architecture avant code plutôt qu'introduire un stockage de secrets ad hoc.
- Changement de numéro : invalider challenge, vérification et consentement lié à l'ancien numéro ; aucune récupération de mot de passe/MFA par SMS ajoutée. Retrait du consentement bloque les SMS encore en attente, sans désactiver application/e-mail.
- Sur changement confirmé de lieu/plage groupés, utiliser les événements privés par commande du bloc 11 : tous les acheteurs concernés restent notifiés application/e-mail, y compris après sortie. SMS minimal vers les seuls acheteurs éligibles, dédupliqué par événement collectif/destinataire/numéro, jamais vers tous les membres sans commande.
- **Conditions à confirmer avant intégration réelle Twilio** : identité d'expéditeur, coûts, compte/crédits, gestion des secrets, chiffrement, région/sous-traitance, vérification, idempotence, statuts et callbacks signés/anti-rejeu. Le fournisseur est choisi ; aucun compte ni dépense n'est autorisé implicitement. En absence de configuration, erreur/gate explicite ; pas de SMS fictif présenté comme livré.
- Critère de clôture maintenu : tests contractuels + vérification contrôlée réelle du prestataire sur numéro de test autorisé, résultat tracé sans secret. Un double de test ne prouve pas l'intégration réelle. Si les accès prestataire manquent, ce critère reste bloquant, sans nouveau report automatique. La revue juridique finale reste nécessaire avant production.

### Modération, suspension et support

- Signalement par participant autorisé ; examen réservé à l'administrateur global MFA avec motif d'accès audité. Masquage du texte et des pièces pour les participants sans effacement de preuve tant qu'un dossier/litige impose sa conservation ; téléchargement interdit même avec une ancienne URL applicative. Décision motivée, auteur/date et notification privée ; demande de révision via une conversation support liée au dossier.
- Suspension de compte : état distinct, sessions et droits d'action révoqués, envois différés empêchés ; aucune annulation de commande, modification de prix, de paiement ni transfert de rôle automatique. Le parcours de contact/révision doit rester accessible par un accès restreint au support ne permettant aucune donnée tierce. Vérifier l'impact sur `User#active?`, connexion et workflows existants plutôt que modifier ce prédicat sans analyse.
- Suspension plateforme d'un groupe : transaction boutique → groupe après acteur/session MFA, motif obligatoire, statut précédent et événement tracés ; bloquer nouvelles commandes groupées, invitations/acceptations, messages et annonces. Vérifier ce blocage dans services et jobs, pas seulement vues.
- Conserver commandes, réservations, paiements et accès personnels aux commandes/accords existants ; les changements urgents de remise restent des notifications de service. Historique commun en lecture seule pour les seuls participants encore autorisés ; support accessible même si le groupe est suspendu.
- Informer vendeur, principal et suppléant des décisions et du parcours de révision, sans exposer de signalement privé. Réactivation motivée et historisée avec revalidation des invariants du groupe ; ne ressusciter ni invitation révoquée ni communication abandonnée, ni réattribuer un rôle.

### Conservation, confidentialité et observabilité proposées

- **La clôture du bloc 11 ne valide aucune nouvelle durée ; les durées complémentaires suivantes ont été validées séparément le 17/11/2026 pour le bloc 12.** Commande : 24 mois après terminaison réelle ; support : 12 mois après clôture explicite ; sans commande : 24 mois par message après sa création. Pièces jointes et copies personnelles suivent le message ; litige suspendant la purge sans redémarrage du délai.
- Un fil pouvant couvrir plusieurs commandes, ne pas supprimer tout le fil à l'échéance de la première : éligibilité par message/source, holds propagés aux pièces, copies de notifications et éléments de preuve concernés ; pas de conservation de tout un fil parce qu'un message concerne une autre commande.
- **Restent à arbitrer avant activation d'une purge propre :** annonces/offres sources, historiques de préférences/consentements, coordonnées et challenges résiduels, traces de livraison SMS et brouillons non envoyés. Ne pas étendre à ces sources les durées des messages ; aucune conservation indéfinie réputée validée et aucun report tacite. Les messages publiés dans les conversations suivent les règles validées, sans supprimer leurs sources soumises à des règles distinctes.
- Réutiliser les catégories validées de modération : dossiers clos 12 mois, décisions anonymisées à 36 mois, accès administratifs 36 mois, sous leurs holds applicables. Séparer contenu source, copie de preuve nécessaire et trace non personnelle ; ne pas contourner l'échéance d'un message en le recopiant librement dans des JSON/audits.
- Fermeture de compte : révocation immédiate et affichage neutre « compte fermé », aucune suppression précoce des sources soumises à leurs propres règles ; détacher/anonymiser les coordonnées selon les règles de compte sans réattribuer de message. Fichiers partagés/référencés : supprimer seulement quand aucun élément légitimement conservé ne les requiert ; ne pas employer de purge générale `ActiveStorage::Blob.unattached`.
- Filtrer corps, sujets privés, numéros, OTP, consentements détaillés, noms de fichier, paramètres de scan et contenu des callbacks dans HTTP/SQL/mailer/APM ; tests avec marqueurs synthétiques. Jobs : IDs seulement ; audit métier restreint distinct des logs techniques.
- Métriques proposées : attente/échec ClamD, purges physiques en échec, livraisons en échec/incertaines, retard de file, refus d'accès, exclusions après retrait, limites/coûts SMS et délais de modération. Identifiants techniques/codes/compteurs seulement ; pas de téléphone, message ou pièce dans les labels. Vérifications proxy/SMTP/prestataire/APM au staging avant production.

### Plan incrémental et critères de vérification à exécuter après validation

| Étape et dépendances | Livraison proposée | Vérifications requises |
|---|---|---|
| 1 — Après validation de la portée des données | Modèles/contraintes des conversations, participants, messages ; policies et lectures paginées | Direct/boutique/groupe/support ; comptes sans commande et sans avis public ; accès croisés deux boutiques/groupes refusés ; aucun accès du seul fait d'un rôle B2B/collaborateur/admin de groupe ; accès plateforme motivé et audité. |
| 2 — Dépend de 1 et du scanner existant | Envoi idempotent, quarantaine, scan, téléchargement et confirmation texte seul | 0 à 3 fichiers, quatrième refusé ; taille exacte et dépassement ; MIME réel/extension/PDF JPEG PNG ; SVG/archive/exécutable refusés ; quarantaine inaccessible ; malware/panne/timeout → refus et purge, auteur notifié ; texte jamais envoyé sans confirmation ; concurrence scan/rejeu/départ/masquage/purge sans fuite. |
| 3 — Dépend de 1 et des sources de service existantes | Préférences historisées, inbox personnelle, livraisons durables | Les deux canaux compte/commande, sans secret recopié ; messages directs conservés sans e-mail ; préférences distinctes catégorie/canal ; reprise consentement existant sans extension ; aucun service indispensable désactivé ; texte commercial incapable d'emprunter ce chemin. |
| 4 — Dépend de 1–3 et des offres bloc 11 | Aperçus/confirmation des communications, annonces groupe, actualités et ciblage plateforme | Modification contenu/cible avant confirmation refusée ; compte/canal ciblé exact ; aucune promotion sans consentement ; retrait/sortie/suspension pendant file → suppression de l'envoi restant, pas ajout de destinataires ; absence de double publication/envoi au rejeu ; aucune liste privée visible. |
| 5 — Dépend de 3 et du choix/configuration prestataire | Numéro vérifié, consentement SMS, intégration alertes urgentes | Challenge expiré/consommé/trop d'essais ; changement numéro ; retrait ; signature callback/rejeu ; course retrait/envoi ; déduplication collectif/acheteur ; destinataire sorti conservant commande ; erreur/état incertain sans faux succès ; contrat prestataire et essai réel contrôlé. Critère obligatoire non clos sans preuve d'intégration. |
| 6 — Dépend de 1–4 et modération existante | Signalements, masquage, suspension compte/groupe, support/révision/réactivation | MFA/motifs/audit ; accès aux preuves restreint ; lecture seule groupe suspendu ; blocage commandes/invitations/messages/annonces, y compris jobs en attente ; commandes/paiements inchangés ; notification des personnes prévues ; révision accessible ; réactivation cohérente sans restauration des droits révoqués. |
| 7 — Dépend des étapes concernées | Conservation, confidentialité et QA bout en bout | Report obligatoire bloc 10 sur **vrais messages et pièces** : départ/exclusion → anciens/nouveaux messages refusés, autres groupes accessibles et commandes personnelles conservées ; heures limites de rétention et holds ; logs réels HTTP/SQL/mailer/callback sans marqueurs ; mobile 375 px, clavier/labels, pagination et absence de N+1. |
| 8 — Après toutes les étapes et arbitrages bloquants | Bilan de clôture du bloc 12 | Suite Rails puis navigateur séparées ; RuboCop, Brakeman, Bundler Audit, Importmap Audit, Zeitwerk et diff ; tableau livré/non livré avec preuves et aucun report implicite. Clôture explicite avant bloc 13. |

**Implémentation autorisée le 17/11/2026** selon les décisions explicites ci-dessus, qui prévalent sur les propositions initiales. Le choix du prestataire et les durées des consentements/coordonnées/traces SMS ne sont pas approuvés par défaut. Le bilan devra distinguer chaque incrément testé des critères encore non réalisés ou bloqués ; la clôture du bloc 12 n'est pas acquise.

### Premier incrément implémenté et vérifié le 17/11/2026 — bloc toujours en cours

| Périmètre | État réel et preuves |
|---|---|
| Conversations et publication | Modèles, contraintes de contexte, policies, services transactionnels, contrôleurs et vues paginées livrés pour direct/boutique/groupe/support. Accès participant, auteur/session actifs, MFA/motif/audit administrateur ; publication idempotente et limites centralisées testées. La portée est héritée par association à la conversation, sans boutique fictive ni duplication de `shop_id` sur les pièces. Marqueurs de lecture et accès de modération hors participation non livrés à ce stade. |
| Report du bloc 10 — vrais messages et fichiers | Tests services et HTTP sur départ volontaire et exclusion : anciens et nouveaux messages/fichiers refusés ; accès à un autre groupe et à la commande personnelle maintenu. Réadhésion : anciens messages/fichiers toujours refusés, nouveaux autorisés. Courses publication/rejeu/départ testées avec de vrais threads PostgreSQL. Ces vérifications ne valent pas recette des futures annonces/modérations. |
| Pièces jointes | Quarantaine, PDF/JPEG/PNG détectés côté serveur, trois pièces maximum et seuil exact de 10 485 760 octets ; dépassement et formats actifs refusés avec rollback. Publication après toutes les analyses saines, revalidation des droits, échec/malware sans envoi du texte ; confirmation explicite texte seul et rejeu testés. Téléchargement privé sans URL de stockage, contrôle du parent et audit administrateur. Les tests de panne/malware utilisent des résultats de scanner contrôlés ; ils ne constituent pas une nouvelle recette d'exploitation ClamD. |
| Préférences | Catégories/canaux distincts, défauts validés et événements historisés ; reprise du consentement promotionnel historique avec sa vraie date, retrait cohérent depuis l'ancien formulaire de compte et les nouveaux réglages. L'activation SMS reste explicitement refusée. Aucun historique de consentement n'est purgé. |
| Notifications de messages et d'échec de pièce | Lignes durables écrites dans la transaction source, planification après commit et rattrapage des lignes en attente. L'échec de pièce informe l'auteur par e-mail de service même si les alertes directes sont coupées ; le message en attente d'action reste visible à l'auteur autorisé. Rejeux sans nouvel envoi ; états d'envoi/tentatives/erreur persistés. État incertain SMTP non réexpédié aveuglément. L'interface de reprise/exploitation et l'intégration complète des notifications indispensables restent ouvertes. |
| Conservation des messages | Règles approuvées activées dans `MessageRetention` : commande 24 mois après événement terminal réel, support 12 mois après clôture explicite, sans commande 24 mois par message après création. Seuils exacts, litiges et maintien des sources testés. Un fichier physique est conservé sous litige puis réellement purgé après levée ; purge idempotente. Suppression du fil et de ses participants lorsqu'aucun message ne reste. Brouillons non envoyés et sources distinctes non purgés par extension de ces délais. |
| Interface | Parcours direct mobile 375 px automatisé, navigation messagerie, contact boutique/groupe et réglages français. L'ensemble des parcours navigateur existants reste vert ; aucune recette complète d'accessibilité, de volumétrie ou de confidentialité des journaux d'exploitation n'est déduite de ce seul parcours. |
| Non réalisés — critères maintenus au bloc 12 | Annonces/ciblages avec aperçu confirmé, intégration volontaire des offres aux conversations/préférences, inbox unifiée et non-lus, intégration complète compte/commande/application/e-mail, signalement/masquage, suspension/réactivation compte/groupe et support de révision, parcours téléphone vérifié et consentement SMS lié au numéro. Aucun de ces éléments n'est reporté au bloc 13 par ce bilan. |
| SMS réel — bloquant pour clôture | Twilio est le prestataire choisi par le client le 18/11/2026, sur la base de son expérience antérieure. Aucun compte/crédit créé, SMS émis ni dépense engagée. Les paramètres de challenge et plafonds sont préparés, mais les garde-fous par numéro/coût ne sont pas présentés comme une intégration opérationnelle. La confirmation des coûts complets, du traitement/résidence des données et du budget, puis l'autorisation séparée du compte, des dépenses et d'un essai réel contrôlé restent nécessaires. |

**Vérifications de l'incrément :**

- Suite Rails complète : **533 tests, 4 365 assertions**, zéro échec/erreur ; suite système exécutée ensuite, sans concurrence sur la base : **16 tests, 242 assertions**, zéro échec/erreur.
- Après ajout du dernier contrôle de notification sur révocation lors de la publication finale : suite ciblée des pièces **6 tests, 66 assertions**, zéro échec/erreur. Ce résultat ciblé est distinct du décompte de la suite complète précédente.
- RuboCop : **475 fichiers**, aucune infraction ; Brakeman : **0 erreur, 0 avertissement** ; Bundler Audit et Importmap Audit : aucune vulnérabilité connue ; Zeitwerk et `git diff --check` réussis.
- Cinq migrations appliquées à la **base de test uniquement**. Aucun déploiement, migration de production ou activation du checkout ; garde de production inchangée.
- Surveiller files de scan/purge, notifications `pending/failed/unknown` et délais de traitement ; aucun corps privé dans les e-mails de message. Vérifications des journaux HTTP/SQL/mailer avec marqueurs synthétiques, des proxies/APM/SMTP et de l'exploitation réelle encore à réaliser.

**Pas de clôture :** les éléments non réalisés ci-dessus restent obligatoires, notamment l'essai prestataire réel. Aucune durée nouvelle n'est activée pour consentements, téléphones, traces SMS, preuves de désignation ou propositions B2B 36/12 mois. Revues juridique/comptable maintenues en fin de projet ; bloc 13 non commencé et interdit avant clôture explicite du bloc 12.

### Poursuite du bloc 12 — annonces, notifications, modération et préparation téléphone

Ce bilan actualise la liste historique « non réalisés » du premier incrément ; il ne clôture pas le bloc. Les preuves ci-dessous identifient les tests concernés ; les résultats des exécutions finales sont consignés séparément après les dernières corrections.

| Critère | État et preuves |
|---|---|
| Annonces générales et ciblages vendeur | Implémentés : groupes autorisés ou abonnés de la boutique, aperçu signé auteur/session/révision/contenu/cibles/canaux, confirmation explicite, lot figé, rejeu idempotent et retraits revérifiés avant émission. `CommunicationWorkflowTest`, `CommunicationsControllerTest` et `CommunicationConcurrencyTest` couvrent aussi les vrais accès HTTP sans tenant ambiant, la double confirmation PostgreSQL et la course retrait/livraison. Aucun élargissement automatique du lot confirmé. |
| Consultation sans alerte et intégration du bloc 11 | Les annonces générales sont publiées dans les vrais fils de groupe même si toutes les alertes facultatives sont coupées. Le partage d'une offre publiée est une action volontaire, distincte et confirmée, sans promotion poussée automatiquement. Masquer ou purger le message canonique interdit son contournement par l'URL de communication ou l'inbox ; l'archive source auteur n'acquiert aucune purge implicite. Tests workflow/offres et parcours mobile `CommunicationsTest`. |
| Ciblage plateforme | **Implémenté** : choix explicite entre responsables de boutiques ouvertes, vendeurs, clients/utilisateurs classiques, tous les comptes actifs et vérifiés, comptes actuellement liés à une boutique choisie, ou identifiants de comptes explicitement saisis. Les filtres sont calculés côté serveur, dédupliqués, limités aux comptes actifs/vérifiés et plafonnés à 1 000 sans troncature. Le filtre boutique inclut le responsable, abonnés, commandes en cours, adhérents courants des groupes actifs et accès professionnels non révoqués ; un historique de commande terminé seul ne suffit pas. L'aperçu signé expose les décomptes/type/canaux, jamais une liste privée ; la confirmation recalcule et refuse tout changement, puis fige les comptes exacts. Aucun destinataire n'est ajouté après confirmation. Preuves : `CommunicationWorkflowTest`, `CommunicationsControllerTest`, `CommunicationsSystemTest`. |
| Notifications indispensables et non-lus | Inbox privée projetant les sources compte/sécurité, commandes/livraisons/facturation, stock, messages et modération, sans recopier les secrets ni doubler les e-mails historiques. Les anciens réglages facultatifs ne coupent plus les services indispensables. Accès personnel conservé aux commandes des acheteurs suspendus ; lecture d'un fil limitée aux avis des messages effectivement affichés et autorisés. Tests `PersonalNotificationTest`, contrôleur inbox, jobs service/stock/commande et `MessageNotificationAppTest`. Les alertes groupe supprimées par préférence ne réapparaissent pas lors d'une activation ultérieure. |
| Signalement, masquage et examen | Implémentés : signalements privés, MFA/motif et audit administrateur, masquage des messages/pièces, support de révision. Un contenu masqué en attente d'analyse ne redevient pas lisible par son auteur après réactivation. Tests services/contrôleurs de modération et jobs de notification ; les rapports ne donnent pas accès aux conversations tierces. |
| Suspension et réactivation | Compte : sessions restreintes aux propres décisions, notifications de service, révision/support et historique personnel de commande. Groupe : historique autorisé en lecture seule, nouveaux messages/annonces/invitations/commandes bloqués, commandes existantes inchangées. Notifications privées des personnes concernées, réactivation motivée sans restaurer droits/invitations révoqués. Tests modération et parcours mobile `CommunicationModerationTest`. Préverrouillage des utilisateurs par ID croissant avant session/boutique, également à la clôture d'une révision : régressions déterministes de l'ordre des verrous et du maintien du MFA. |
| Téléphone | **Préparation seulement** : numéro E.164 chiffré non déterministe, affichage masqué, clés requises avec erreur explicite sinon, révision et invalidation vérification/consentement au changement. Tests `PhoneContactsTest`, contrôleur et système mobile, y compris absence de numéro brut dans les journaux. Aucun challenge, bouton de vérification ou consentement SMS activable ; enregistrer un numéro ne prouve pas sa possession. |
| SMS réel et coûts | **Twilio choisi ; intégration réelle bloquée** : comparaison indicative avec OVHcloud et Vonage conservée comme référence, sans achat, compte, SDK ou appel réel. Numéro et consentement SMS restent désactivés tant que les coûts complets, le traitement des données, les conditions et le budget ne sont pas approuvés. Vérification fournisseur, limites effectives compte/numéro/coût, consentement distinct, événements urgents/déduplication, callbacks signés/anti-rejeu et essai réel restent obligatoires ; un paramètre YAML ou un double de test ne les valide pas. |
| Conservation et confidentialité | Messages/pièces selon les seules durées approuvées et holds ; modération selon les catégories existantes 12/36 mois. Aucune nouvelle durée/purge des consentements, téléphones, traces SMS, sources commerciales, preuves de désignation ou propositions B2B. La purge des comptes non vérifiés retient conservatoirement ceux encore référencés par ces sources, sous verrou, sans empêcher les autres purges : tests dédiés ; arbitrage explicite conservé dans la matrice. Tests de journaux applicatifs avec marqueurs synthétiques, distincts des vérifications d'exploitation. |
| Exploitation et recette non achevées | Une interface ciblée de rapprochement des e-mails de communication en état incertain est livrée : accès administrateur plateforme protégé par MFA et motif, adresse du destinataire masquée, audit d'accès et de décision. La relance exige une case d'attestation explicite « vérifié hors plateforme », validée aussi par le service métier ; sans elle aucun job n'est programmé et l'état reste `unknown`. Aucune reprise automatique d'un résultat incertain. Tests supplémentaires : récupération d'un job de relance attestée perdu sans double envoi, exclusion des états inconnus/terminés du rattrapage, retrait de préférence avant livraison et refus de relance après révocation du MFA malgré un motif préalablement accordé. Le plafond de cinq tentatives est testé avec une attestation valide. Exécution groupée rapprochement/Twilio hors réseau : **18 tests / 181 assertions**, verts ; workflow/concurrence/rapprochement : **32 / 249**, verts. Cela ne couvre ni une interface générale des autres courriels ni les résultats SMS. La procédure opérateur et les limites sont décrites dans `README.md`. Les vérifications réelles proxy/APM/SMTP/ClamD et la recette exhaustive accessibilité/volumétrie restent à réaliser ; elles ne sont pas réputées livrées par l'inbox ni reportées automatiquement au bloc 13. |

**Vérifications après les dernières corrections du 17/11/2026 :**

- `PARALLEL_WORKERS=1 bin/rails test` : **613 tests, 5 077 assertions**, zéro échec, erreur ou test ignoré.
- Tests ciblés workflow/contrôleur : **24 tests, 211 assertions** ; parcours navigateur communications : **2 tests, 28 assertions**, tous verts. Le parcours mobile couvre le filtre boutique, la validation native, l'aperçu sans liste privée, le décompte des comptes actuellement liés, la confirmation et le gel de la cible.
- Suite navigateur complète : une première exécution a réussi (**20 tests, 284 assertions**). Deux relances complètes ultérieures ont échoué sur des scénarios hors du ciblage ajouté, de façon variable : MFA administrateur mobile et panier professionnel dans une exécution (**20 tests, 272 assertions**), puis connexion au parcours groupes dans une autre (**20 tests, 274 assertions**). Leurs causes ne sont pas établies ; la suite navigateur complète n'est donc **pas considérée comme stable/validée** malgré le passage répété du ciblé communications.
- RuboCop : **546 fichiers**, aucune infraction ; Brakeman : **0 erreur, 0 avertissement** ; Bundler Audit et Importmap Audit : aucune vulnérabilité connue ; Zeitwerk réussi (avertissement connu sur les aperçus de mail de test hors eager loading) ; `git diff --check` réussi.
- La garde de `config/environments/production.rb` conserve `config.x.order_checkout_enabled = false` et refuse `ORDER_CHECKOUT_ENABLED=1` avant validation des gates. Migration appliquée à la **base de test uniquement** ; aucun déploiement, ajout de prestataire, numéro transmis, dépense ou SMS émis.

**Statut : incrément ciblage plateforme implémenté et vérifié ; bloc 12 non clôturé.** La suite Rails et les tests navigateur du périmètre modifié passent. La suite navigateur globale reste à stabiliser sur les échecs variables ci-dessus. Restent aussi l'exploitation/recette indiquées au tableau et les conditions commerciales, de traitement/résidence et de budget Twilio, puis l'intégration et l'essai SMS réels obligatoires. Aucun de ces critères SMS n'est déclaré testé, clos ou reporté au bloc 13. Aucune durée sensible supplémentaire n'est validée ; les revues juridique/comptable restent en fin de projet.

### Prestataire SMS choisi le 18/11/2026 — conditions commerciales et activation encore à approuver

**Historique Twilio : remplacé par le cadrage Brevo du 23/11/2026 ci-dessus ; ne pas appliquer ces tarifs, choix de fournisseur ou démarches au nouveau pilote.**

Le client choisit **Twilio Programmable Messaging + Verify** parce qu'il a déjà travaillé avec ce fournisseur. Ce choix n'approuve pas les tarifs, la région de traitement, les conditions contractuelles, un compte, des crédits, une dépense ou l'envoi de SMS réels. Verify évite un OTP maison, mais les prix complets pour les destinations visées, les frais annexes et le traitement/résidence des données restent à confirmer par écrit ; la disponibilité de Verify SMS en région IE1 n'est pas établie. Aucun compte ouvert, SDK ajouté, crédit acheté, numéro transmis, dépense ou SMS réel.

| Prestataire et sources officielles | Prix publics consultés le 17/11/2026 | Hébergement, vérification et configuration à confirmer |
|---|---|---|
| [Twilio SMS France](https://www.twilio.com/en-us/sms/pricing/fr) + [Verify](https://www.twilio.com/en-us/verify/pricing) | **0,0798 USD par segment sortant** en France ; **0,05 USD par vérification réussie**, plus le canal/destination. Hypothèse indicative premier essai réussi avec un segment : **0,1298 USD**. Frais d'opérateur/taxes/options possibles ; **0,001 USD** de traitement si un message finit `Failed`. Pas de conversion en EUR. Les relances peuvent coûter même si la vérification échoue. | Compte, service Verify et credentials protégés par gestionnaire de secrets ; configurer Messaging Service/expéditeur et callback HTTPS signé, limites de dépenses/volume, déduplication et collecte minimale. En France, l'expéditeur alphanumérique exige notamment une Letter of Authorization. La région Messaging Irlande est documentée, mais la disponibilité de Verify SMS en région IE1 n'est pas établie : ne pas promettre une résidence UE de bout en bout. |
| [OVHcloud SMS France](https://www.ovhcloud.com/fr/sms/prices/) | Crédits France métropolitaine : **100 = 6 EUR HT**, **500 = 29,50 EUR HT**, **1 000 = 58 EUR HT**, **10 000 = 540 EUR HT**. Un crédit = un SMS jusqu'à 160 caractères en métropole ; segmentation, encodage et autres destinations à confirmer. | API européenne `api.eu.ovhcloud.com`, avec Application Key, Application Secret et Consumer Key ; à stocker uniquement dans le gestionnaire de secrets. Les pages consultées ne précisent ni OTP géré ni rétention/résidence de bout en bout. Si choix retenu, architecture de challenge propre et revue de sécurité requises avant code ; ne pas activer un OTP maison par défaut. |
| [Vonage Verify — tarifs](https://www.vonage.com/communications-apis/verify/pricing/) + [Verify v2](https://developer.vonage.com/fr/api/verify.v2) | Modèle Conversion : **0,052 EUR par vérification réussie**, **plus les tarifs SMS/voix** des tentatives et succès ; pas de tarif France stable confirmé dans la page consultée, demander le tarif pays détaillé. Modèle Success : tarif commercial à confirmer. La séquence Verify v2 est limitée à **3 actions**. | Verify API/app et credentials gardés en secrets ; vérifier enrôlement de l'expéditeur, frais par étape, erreurs facturables et modèle de facturation dans le devis. L'isolation SMS de centre de données UE ne prouve pas la résidence complète du parcours Verify ni celle de ses opérateurs aval. |

**Comparaison indicative, conservée comme référence seulement :** au tarif public de base OVH, 1 000 SMS métropolitains courts = 58 EUR HT, hors OTP géré ; 1 000 SMS Twilio d'un segment = 79,80 USD hors Verify ; 1 000 conversions Vonage comportent au minimum 52 EUR de frais de conversion, auxquels s'ajoutent les étapes SMS/voix au tarif destination. Ces sommes ne sont **ni des devis ni une autorisation de dépense**. Pour un parcours Verify, les relances et messages multi-segments peuvent dépasser l'estimation simple ; la segmentation peut aller de 160/70 caractères à 153/67 pour les concaténés (GSM-7/UCS-2) selon la [documentation Twilio](https://www.twilio.com/docs/glossary/what-sms-character-limit).

Avant intégration réelle ou activation : obtenir par écrit auprès de Twilio les prix pour les destinations visées (métropole/outre-mer/international), TVA/devise, frais d'opérateur et d'échec, expéditeur/enregistrement, plafonds et coût maximum par challenge, résidence/transferts, sous-traitants, DPA et durées de rétention/effacement ; confirmer aussi Verify SMS en région choisie. Les seuils préparatoires de 10 centimes/message, 5 EUR/jour et 100 messages/jour ne couvrent pas les frais de vérification, segments, relances ou devise : ne les relever qu'après accord du client et réservation atomique du coût maximal.

**Réglementation et confidentialité :** confirmer les [règles SMS France Twilio](https://www.twilio.com/en-us/guidelines/fr/sms) ou les obligations équivalentes du prestataire retenu. Ces informations publiques ne remplacent ni un devis/contrat, ni la revue juridique finale. Aucune revue juridique ou comptable n'est anticipée.

**Critère toujours bloqué :** Twilio est choisi, mais les coûts complets, le traitement des données et le budget ne sont pas encore approuvés ; aucun compte/crédit, appel réel de vérification/envoi, callback prestataire ou résultat de livraison réelle n'est donc autorisé ni déclaré testé. Restent obligatoires avant clôture : limites compte/empreinte HMAC du numéro, challenge 10 min/5 essais, 3 demandes/15 min et 5/jour, consentement distinct lié au numéro vérifié courant, réservation atomique du coût, idempotence/états incertains, signatures/anti-rejeu et essai réel contrôlé après autorisation. Aucune purge des téléphones, historiques de consentement ou traces SMS n'est ajoutée.

### Préparation technique Twilio autorisée le 18/11/2026 — strictement hors réseau

Le choix **Programmable Messaging + Verify** est confirmé et la préparation technique avec tests est autorisée. Cela ne vaut toujours **ni activation, ni ouverture de compte, ni achat de crédits, ni dépense, ni essai réel**. `sms_enabled` reste `false`, la vérification du numéro et le consentement SMS restent indisponibles. L'enregistrement chiffré facultatif déjà livré reste distinct de ces opérations : il ne vérifie pas le numéro et ne permet aucun SMS.

**Incrément préparé :** `TwilioSmsGateway` décrit les requêtes Verify de création et de contrôle par référence opaque, et l'envoi transactionnel via Messaging Service avec URL de callback HTTPS. Il n'existe **aucun transport HTTP**, chargement de credentials, route, job d'envoi ou interrupteur d'activation. Chaque opération refuse tout environnement autre que `test`, et exige même en test un transport fictif explicitement injecté. Les identifiants/numéros/codes/URL sont validés ; les réponses doivent correspondre au compte/service et, pour le contrôle Verify, au challenge attendu. Seuls référence et statut sont retenus, pas le numéro/corps renvoyés. `pending` n'est pas `approved`, `queued` n'est pas `delivered`, et un 404 Verify n'est jamais une preuve de réussite. Refus et résultats incertains sont explicites, sans rejeu automatique ni erreur brute comme cause ; l'affichage du contrat de requête est filtré.

Cette préparation n'est **pas** le parcours téléphone/SMS opérationnel : aucun numéro enregistré ne devient vérifié, aucun consentement n'est créé, aucune dépense n'est réservée. Les hôtes globaux du contrat ne constituent pas une décision de résidence ; ils devront être remplacés/configurés selon la région approuvée lors de l'intégration réelle. La borne protocolaire du corps (1 600 caractères) n'est pas une autorisation de message multi-segments ni un contrôle de coût.

#### Dossier soumis à approbation avant activation ou essai réel

Sources publiques Twilio **revérifiées le 18/11/2026** : [SMS France](https://www.twilio.com/en-us/sms/pricing/fr), [Verify](https://www.twilio.com/en-us/verify/pricing), [disponibilité régionale](https://www.twilio.com/docs/global-infrastructure/regional-product-and-feature-availability), [directives France](https://www.twilio.com/en-us/guidelines/fr/sms), [DPA](https://www.twilio.com/en-us/legal/data-protection-addendum) et [conditions de service](https://www.twilio.com/en-us/legal/tos). Leur consultation n'a créé ni compte ni engagement. Les valeurs sont indicatives, en USD, sans conversion EUR ; les prix complets applicables restent à obtenir par écrit.

| Élément à approuver | Proposition et prérequis encore ouverts |
|---|---|
| Destinations et facturation | Commencer uniquement par les mobiles de France métropolitaine explicitement autorisés ; exclure outre-mer/international sans devis distinct. Prix public sortant : **0,0798 USD/segment** ; Verify : **0,05 USD/vérification réussie + canal SMS**. Un essai réussi avec un segment représente donc **0,1298 USD** ; un tel contrôle puis une alerte d'un segment **0,2096 USD**, hors suppléments. Relances et segments supplémentaires sont facturables même sans succès. Confirmer tarifs exacts par réseau/destination, frais de rejet/échec/opérateur, TVA, devise de facture, conversion et conditions de crédit/remboursement. Le traitement d'un statut `Failed` est affiché à **0,001 USD/message** ; ne pas en déduire qu'un autre échec est gratuit. |
| Frais optionnels et expéditeur | La page affiche les SMS entrants à **0,0075 USD**, un numéro international à partir de **1,15 USD/mois**, l'expéditeur alphanumérique sans location, Engagement Suite à **0,015 USD/message** après les 1 000 premiers mensuels et SMS pumping protection à **0,025 USD/message**. Ces options ne sont **ni choisies ni activées** ; confirmer leurs bases de facturation et leur articulation avec les protections Verify incluses avant tout usage. Proposer `YooMarkeet` comme expéditeur alphanumérique transactionnel, sous réserve d'éligibilité/enregistrement/LOA France et de frais éventuels confirmés ; ne pas louer de numéro par défaut. Le routage/expéditeur des OTP Verify est distinct et doit également être confirmé. |
| Traitement et résidence | La matrice officielle mentionne Messaging SMS en IE1, mais seulement Verify **Silent Network Auth**, pas Verify SMS : aucune résidence UE complète ne peut être promise. Obtenir par écrit les régions possibles **pour chacun des deux produits**, les flux opérateurs, données/metadata traitées, accès support, sous-traitants, transferts et garanties, rétentions/effacements et disponibilité de la suppression/redaction. Les hôtes des tests hors réseau ne valident aucun de ces points. Aucun numéro réel ne doit être transmis pour lever cette incertitude. |
| Conditions | Faire approuver l'offre complète, les conditions de service (page datée du 16/07/2026), le DPA (09/04/2026), les conditions produit/usage acceptable, l'enrôlement de l'organisation et de l'expéditeur, facturation, suspension/résiliation, support et engagements applicables. Les comptes d'essai exigent notamment des destinataires préalablement vérifiés ; un essai gratuit n'autorise pas davantage l'ouverture de compte ou un SMS. Cette collecte préalable ne remplace ni n'avance la revue juridique/comptable finale. |
| Budget proposé, non configuré | Proposer **2 USD au total pour l'essai**, frais/taxes compris selon l'offre à confirmer : un seul numéro volontaire en liste autorisée, un challenge avec au plus une relance, un contrôle réussi et une seule alerte de remise d'un segment. Coût de base avec relance : **0,2894 USD**, non garanti tout compris. Pour une activation ultérieure : proposition **5 USD/jour et 25 USD/mois**, sans recharge automatique ; à arbitrer selon volumes et devis. **Zéro dépense reste autorisée aujourd'hui.** Les anciens seuils préparatoires EUR ne sont ni convertis ni relevés et ne remplacent pas cette approbation. Refuser toute opération dont le coût maximal documenté dépasse le reliquat, options/segments/tentatives/taxes inclus. |
| Limites et coûts | Conserver challenge **10 min**, **5 contrôles maximum**, **3 demandes/15 min et 5/jour** ; appliquer atomiquement par compte **et empreinte HMAC du numéro**, avec limites globales et protections IP/anti-pumping, géographies restreintes et coupe-circuit. Réserver le coût maximal **avant** émission, y compris les frais Verify de succès possibles et chaque segment/tentative ; calcul décimal exact puis réservation arrondie au centime supérieur par devise, sans flottants. Pas de nouvelle tentative automatique après timeout/état incertain ; rapprochement requis. Les alertes fournisseur ne sont pas un plafond dur. Vérifier les gabarits/encodages Verify et livraison avant de garantir un segment ; refuser plutôt que sous-estimer. Toute protection fournisseur payante doit être comprise dans le budget approuvé. |
| Consentement et fiabilité à terminer | Challenge durable à usage unique et révision du numéro, invalidation immédiate au changement, consentement distinct sur le seul numéro vérifié courant, recontrôle avant envoi ; déduplication des seuls événements urgents de remise. Ajouter ensuite transport authentifié et délais bornés, stockage des secrets hors dépôt, callbacks HTTPS validés avec l'outil officiel Twilio sur l'URL publique exacte, anti-rejeu/transitions monotones et rapprochement des résultats inconnus. Aucun OTP/numéro/corps/secret dans jobs ou journaux ; audit synthétique application/proxy/APM requis. Les tests de contrat actuels ne prouvent aucun de ces parcours futurs. |
| Essai contrôlé distinct | Après approbation des lignes précédentes seulement : autorisation explicite du compte/crédits et du plafond, configuration minimale, numéro volontaire connu hors journaux, test Verify puis alerte transactionnelle, vérification callback/statut final/coût réellement facturé, retrait du consentement et refus après changement de numéro. Maintenir les SMS désactivés hors de cette liste et les couper à la fin ; rapport expurgé et nouvel accord avant activation générale. Cet essai reste un critère obligatoire de clôture du bloc 12. |

Aucune durée/purge des challenges, empreintes HMAC, numéros, consentements ou traces SMS n'est ajoutée par cette préparation. Leurs règles devront être proposées et approuvées avant toute purge ; les règles distinctes des documents sources demeurent inchangées. Les propositions B2B 36/12 mois restent non validées et désactivées. Bloc 12 **toujours ouvert**, bloc 13 non commencé, checkout de production toujours bloqué.

**Preuves de la préparation hors réseau :** `test/services/twilio_sms_gateway_test.rb` couvre les trois contrats, l'interdiction hors test/sans transport fictif, les entrées invalides sans appel, les réponses incohérentes, le 404 de contrôle, le timeout, l'absence de rejeu et les erreurs filtrées. Les tests existants de téléphone/préférences conservent les invariants de chiffrement, d'absence de vérification/consentement et d'invalidation sur changement. Aucun de ces tests n'est un essai Twilio réel. Le bilan d'exécution final ci-dessous reste distinct de la recette prestataire obligatoire.

#### Bilan de vérification du 18/11/2026 — incrément préparatoire terminé, bloc 12 ouvert

| Critère | Statut à cette date et preuves |
|---|---|
| Conversations privées, droits de groupe, pièces, préférences et conservation approuvée | Implémentés selon les bilans précédents ; suite Rails séquentielle finale (`PARALLEL_WORKERS=1 bin/rails test --seed 273`) : **631 tests / 5 259 assertions**, zéro échec/erreur/test ignoré. Aucune nouvelle durée activée. |
| Annonces/ciblages avec aperçu, confirmation et lot exact | Implémentés ; workflow/contrôleur/concurrence et parcours communications inclus dans les suites finales. Aucun élargissement ni émission automatique de promotion ajouté. |
| Notifications indispensables, inbox et modération | Implémentées dans le périmètre décrit au tableau précédent ; suite Rails finale verte. L'inbox n'est pas une interface de reprise opérateur. |
| Téléphone et contrats Twilio | Préparation hors réseau vérifiée ; aucun challenge réel, transport HTTP ou activation ajouté. Suite générale inclut les gardes de numéro, chiffrement et consentement ; aucun secret ou SMS émis. |
| Parcours navigateur globaux | **Trois suites complètes vertes**, Chrome **157.0.8103.38** / ChromeDriver **157.0.8103.78**, Selenium **4.52.0**, Capybara **3.40.0** : seeds `39918`, `18456`, puis `72831`, chacune **20 tests / 319 assertions**, zéro échec/erreur/test ignoré. Les parcours ciblés professionnels/groupes passent également avec chaque seed initiale : **3 tests / 73 assertions**. Aucun retry, clic JavaScript ou délai de stabilisation ajouté. Ces résultats ne valent ni validation client ni clôture du bloc. |
| Diagnostic navigateur confirmé et rectification | Le GET `TURBO_STREAM` précédemment attribué au clic acheteur correspondait en réalité à une navigation vendeur après génération : il ne prouvait pas l'arrivée du clic acheteur au serveur. L'instrumentation temporaire a montré l'absence de `pointerdown`/`click` après connexion, malgré une cible DOM correcte. Cause isolée dans le profil Chrome de test : interfaces du gestionnaire de mots de passe, dont détection des mots de passe compromis des fixtures, qui interceptent les interactions hors DOM. Désactiver cette détection restaure les événements natifs et les requêtes Turbo avec `Accept: text/html, application/xhtml+xml` ; le parcours créneau, isolé séparément, nécessite aussi la désactivation de l'enregistrement des mots de passe. Seules trois préférences du profil Selenium sont modifiées, pas l'authentification applicative ni Turbo. L'assertion d'URL du brouillon est conservée et celle de sa liste ajoutée. Le créneau est vérifié par les URL de choix/récapitulatif, sa date affichée, puis son ID dans la commande et son instantané enregistrés. La vérification du viewport mobile et le formulaire HTML natif d'invitation déjà livrés restent en place, mais ne sont pas la cause racine des clics ignorés. Toute instrumentation temporaire a été retirée. |
| Qualité statique et dépendances | Vérifications actuelles : suite Rails **631 / 5 259**, navigateur **3 × (20 / 319)**, rapprochement/Twilio hors réseau **18 / 181**, RuboCop **555 fichiers sans infraction**, Brakeman **0 erreur / 0 avertissement**, Bundler Audit sur la base locale sans vulnérabilité connue, Zeitwerk réussi (avertissement connu sur les aperçus d'e-mail de test), build Tailwind et `git diff --check` réussis. Une première suite Rails seed `273` avait révélé un test d'accueil non déterministe : `User.take` ne garantissait pas la fixture dont l'adresse était attendue ; remplacement par `users(:one)`, puis rejeu de la même suite/seed verte. Importmap Audit : résultat antérieur uniquement, pas de nouvel audit réseau dans cet incrément. |
| SMS réel, consentement et maîtrise des coûts | **Bloqués avant activation** par les approbations du dossier ci-dessus. Transport authentifié, challenges/états durables, réservation atomique, consentement lié au numéro vérifié, alertes urgentes dédupliquées, callbacks signés/anti-rejeu, rapprochement et essai réel toujours obligatoires. Les seuls tests hors réseau ne les livrent pas. |
| Exploitation et recette restantes | Le rapprochement manuel des e-mails de communication incertains est livré, avec attestation explicite ; l'interface générale couvrant les autres communications, les vérifications réelles proxy/APM/SMTP/ClamD et la recette exhaustive accessibilité/volumétrie **ne sont pas achevées** ; critères maintenus au bloc 12 sans report implicite. |

Les suites Rails et navigateur ont été exécutées **séparément**, sans concurrence sur la base de test. Pour reproduire, placer le driver natif 157 en tête de `PATH`, conserver le reste de `PATH`, définir `SE_CHROMEDRIVER` vers son exécutable, puis utiliser `CHROME_BIN=/opt/google/chrome/chrome CHROME_NO_SANDBOX=1 PARALLEL_WORKERS=1 bin/rails test:system --seed 39918`, `--seed 18456` et `--seed 72831`. Les trois suites et la suite Rails finale sont vertes. Aucune migration, nouvelle purge ni modification de configuration de production ; aucun déploiement, compte, crédit, appel Twilio, SMS réel ou dépense.

**Pas de clôture du bloc 12 :** le client valide le critère de stabilité navigateur le 18/11/2026 sur les seeds `39918`, `18456` et `72831`. Les réglages Chrome restent limités à Selenium et les assertions métier sont conservées. L'intégration/recette SMS et les critères d'exploitation et de recette exhaustive restent ouverts, sans report au bloc 13. Le checkout reste désactivé en production ; les revues juridique/comptable restent en fin de projet.

#### Poursuite de la recette d'exploitation — preuves locales et points ouverts

| Point | Résultat et limite |
|---|---|
| Rapprochement général | Suite ciblée des mécanismes existants, de la confidentialité et de la concurrence (`1384`) : **57 tests / 576 assertions**, sans échec, erreur ni test ignoré. Le rapprochement opérateur reste limité aux e-mails de communication ; les e-mails de commande et de groupe peuvent retenter après exception SMTP, sans état d'incertitude dédié. Aucun élargissement livré. |
| Proxy | Les marqueurs synthétiques sont vérifiés dans les journaux SQL et le filtrage des paramètres Rails, pas sur le proxy réel. Il faut une cible de préproduction confirmée et un accès aux journaux du proxy pour rechercher les marqueurs sur URL, en-têtes et corps. |
| APM | L'instrumentation locale des e-mails de message est couverte par la suite ciblée. Aucune preuve côté collecteur APM : contrôler les traces, erreurs, événements et paramètres SQL sur la cible réelle, avec marqueurs synthétiques et export expurgé. |
| SMTP | Le mailer de service a utilisé le véritable transport SMTP vers un récepteur synthétique sur `127.0.0.1` : `250` après `DATA` accepté, refus de destinataire `550` retourné comme `Net::SMTPFatalError`, coupure après réception des données et avant résultat retournée comme `EOFError`. Aucun e-mail externe. Le relais de préproduction, son TLS, la remise en boîte de recette et la preuve externe de rapprochement restent non vérifiés. |
| ClamD | Client du dépôt testé contre ClamD **1.4.6** réellement exécuté en conteneur local, réseau Docker interne sans port publié : fichier sain `clean`, EICAR `infected`, démon arrêté `scanner_unavailable`. Le workflow de quarantaine est couvert en tests Rails. En préproduction restent à vérifier accessibilité privée, mise à jour des signatures et cycle de quarantaine de bout en bout avec le véritable service. |
| Accessibilité | **5 tests système / 47 assertions** (`72831`) et sonde clavier locale **1 test / 7 assertions** : viewport réel 375 × 812, ordre de tabulation contexte → sujet → destinataire → envoi et noms accessibles du formulaire de conversation. Ne couvre pas l'ensemble des écrans, les contrastes, la restitution lecteur d'écran, les erreurs, le retour de focus et le zoom. |
| Charge | Mesure locale séquentielle sur PostgreSQL de test, deux premières pages de 20 fils, 30 requêtes par jeu de données : **40 fils : p95 46,1 ms ; 1 000 fils : p95 46,7 ms**. Sonde concurrente locale dans Rails : **4 lecteurs × 30 requêtes**, 1 000 fils synthétiques par lecteur, **p95 197,6 ms**, **23,8 requêtes/s** et aucune erreur ; pagination et isolation vérifiées. **27 requêtes SQL non mises en cache par rendu** dans la mesure séquentielle, avec un contrôle d'appartenance par fil : le critère d'absence de N+1 n'est pas satisfait. La sonde concurrente ne traverse pas le proxy ni le réseau et ne charge pas les files ; la recette de charge sur une cible dédiée reste ouverte. |

**Correction de la liste des conversations :** pour les comptes ordinaires, le périmètre Pundit sélectionne directement les conversations lisibles ; le second contrôle par fil est supprimé sur la liste uniquement. Les contrôles d'accès aux fils et pièces restent inchangés. Pour l'administration, le motif, le MFA et l'audit par conversation sont conservés. Le test HTTP échouait avant correction (**8 requêtes pour 1 fil ; 27 pour 20**). Il passe après correction : même nombre de requêtes non mises en cache pour 1 et 20 fils, un fil révoqué n'apparaît pas. Suite ciblée accès, modération et concurrence : **31 tests / 329 assertions**, sans échec, erreur ni test ignoré.

| Sonde locale identique : 4 lecteurs, 1 000 fils synthétiques chacun, 120 lectures | Avant | Après |
|---|---:|---:|
| Latence p95 | 197,6 ms | 121,7 ms |
| Débit | 23,8 req/s | 44,5 req/s |
| Erreurs ou échecs de pagination/isolation | 0 | 0 |

Cette comparaison locale ne fixe pas de budget de latence et ne constitue pas une recette de préproduction.

##### Rapprochement général des e-mails — architecture validée le 18/11/2026

| Sujet | Proposition |
|---|---|
| Périmètre | Conserver les sources métier. Registre fermé de familles : communications déjà couvertes, puis notifications de messages, avis de modération et événements de service à état durable (dont stock), puis e-mails de commande et de groupe après adaptation de leurs jobs. Une émission sans source durable n'apparaît pas artificiellement comme rapprochable. Les e-mails à lien ou secret temporaire restent dans leur parcours métier de réémission, sans rejeu de l'ancien secret. SMS hors périmètre. |
| Réutilisation | Étendre l'interface et le service existants : file paginée, motifs liés à la session pendant dix minutes, contrôle serveur de l'attestation, plafond actuel de cinq tentatives et rattrapage des lignes effectivement en attente. Conserver l'historique existant et les protections du dispatcher des communications ; appliquer le même contrat aux jobs de chaque famille, sans deuxième expéditeur. |
| États | Vue commune sur les états durables : `pending` (éligible), `sending` (prise en charge exclusive), `sent` (acceptation confirmée, sans sous-entendre une lecture en boîte), `failed` (échec certain), `unknown` (résultat ambigu), `suppressed` (envoi non autorisé ou devenu inutile). Un `sending` abandonné devient `unknown`, jamais `pending` d'office. Un refus certain permanent est terminal ; seuls les échecs transitoires prouvés sans acceptation SMTP sont automatiquement repris, dans la limite de cinq tentatives. |
| Permissions et audit | Administrateur plateforme uniquement. MFA vivant et motif vérifiés à la consultation et à la décision. Métadonnées minimales : famille, référence interne, état, dates et code d'erreur normalisé. Audit immuable des lectures et décisions : acteur, source, ancien/nouvel état, motif et date. Références de source dédiées avec clés étrangères, tenant source lorsque pertinent, index d'état et d'historique. Aucun destinataire, secret, contenu ou détail SMTP brut dans l'interface ou l'audit. Pas de nouvelle durée ni purge. |
| Décision et reprise | `unknown` n'est jamais rejoué automatiquement. L'opérateur peut confirmer l'acceptation/remise sur preuve externe (`unknown → sent`), ou demander une relance après attestation explicite de non-délivrance, uniquement pour une source éligible sous le plafond (`unknown → pending`). Sans preuve ni attestation, l'état reste inchangé. Le job revalide les droits, préférences et la pertinence métier avant l'émission. |
| Doublons et recette | Verrouiller la source ; recontrôler l'état et enregistrer transition et audit dans la même transaction. Enqueue après commit ; rattrapage si le job est perdu. Un seul job réclame la ligne avant tout appel SMTP ; une issue incertaine ne rouvre jamais la ligne par elle-même. Pour un envoi à plusieurs adresses, ne pas rejouer le lot entier sans preuve de non-acceptation pour toutes les adresses. Tester la concurrence des décisions/jobs, l'interruption après `DATA`, le job perdu, la révocation MFA, le retrait de préférence et les cloisonnements d'accès. |

| Incrément | Implémentation et vérification locale |
|---|---|
| 1 — Messages, avis de modération et service | Onglets dans la file existante ; autorisations, motif, attestation, lecture auditée et décisions réutilisés. Sont couverts les alertes et échecs de pièces de la messagerie, les avis de modération des communications, les notifications de changement de mot de passe sans secret ni lien temporaire et les alertes de stock. **29 tests / 247 assertions** réussis avant de commencer l'incrément 2. |
| 2 — Commandes et groupes | État e-mail explicite, rattrapage sous plafond et conservation des contrôles de destinataire, d'échéance et d'obsolescence. Les anciennes lignes tentées sans issue enregistrée migrent vers `unknown`, jamais vers `pending`. Le passage à `sending` et le contrôle du numéro de tentative protègent aussi les e-mails de communication déjà livrés. **73 tests / 630 assertions** après les deux incréments, sans échec, erreur ni test ignoré. |
| Interruption et concurrence | Une prise en charge est persistée avant le transport et vérifiée sous verrou avant émission. Les tests PostgreSQL font courir un opérateur et un job dupliqué pendant un envoi ; une seule émission et une seule décision sont possibles. Un arrêt simulé après dépôt réel dans le transport de test laisse `sending` ; le rattrapage le classe ensuite `unknown` sans réexpédition. Le formulaire contient le numéro de tentative pour refuser une action périmée. Seul un délai d'ouverture de connexion (`Net::OpenTimeout`) permet une reprise automatique ; toute autre anomalie de transport sans preuve reste `unknown`. |
| Exploitation encore ouverte | Avant déploiement, prévoir un arrêt coordonné des anciens workers pendant la migration et valider sur la cible que seuls les nouveaux workers reprennent la file. Le flux d'invitation à jeton temporaire, les envois historiques sans suivi durable (dont la modération catalogue distincte) et le SMS ne sont pas inclus. Aucun changement de conservation : l'audit conserve la référence interne même si un effacement déjà autorisé supprime la source. Reste à vérifier les preuves SMTP et la reprise sur la vraie infrastructure. |

**Vérifications finales locales :** les deux migrations ont été appliquées à la base de test uniquement. Rails seed `273` : **636 tests / 5 304 assertions** ; navigateur complet, exécuté ensuite avec la seed `39918` : **20 tests / 319 assertions** ; zéro échec, erreur ou test ignoré. RuboCop : **562 fichiers, aucune infraction**. Brakeman : aucun avertissement ; Bundler Audit local : aucune vulnérabilité connue ; Zeitwerk, Tailwind et `git diff --check` réussis. Ces exécutions ne valident pas la préproduction.

##### Bloc 12 — vérifications locales et recette distante sur Render

**Render est la cible privilégiée, pas un environnement provisionné ou validé.** La configuration de déploiement existante n'établit pas de cible Render opérationnelle. Prévoir, après autorisation, une URL HTTPS confirmée, une révision identifiée, des accès de lecture via un canal sécurisé et des services, bases PostgreSQL, files, stockages et secrets distincts de la production. Utiliser des comptes fictifs (acheteur, vendeur, tiers, administrateur MFA) sur deux boutiques, des fichiers de test et des marqueurs de corrélation synthétiques. Le checkout et les SMS restent désactivés.

| Critère | Testable en local | Preuve obligatoire en préproduction Render |
|---|---|---|
| Proxy et APM | Filtres Rails, journaux SQL et instrumentation applicative avec marqueurs synthétiques. | Vérifier les journaux et traces effectifs du proxy et du collecteur APM, y compris les erreurs et les éventuels intermédiaires ; aucun corps privé, secret ou paramètre sensible ne doit apparaître. |
| SMTP et rapprochement | Récepteur local : acceptation, refus et coupure après `DATA`. Tests des permissions, de la concurrence et de la reprise sans renvoi automatique d'un envoi incertain. | Vérifier TLS, remise dans des boîtes de recette, traces du relais, preuve externe de rapprochement et reprise par les workers déployés, sans destinataire réel. |
| ClamD et pièces jointes | Démon local : fichier sain, EICAR et indisponibilité ; tests du workflow de quarantaine et du contrôle d'accès. | Vérifier la connexion privée, l'état des signatures et le cycle complet de quarantaine, refus et indisponibilité sur les services réellement déployés. |
| Accessibilité | Élargir les tests clavier, focus, libellés, erreurs, contraste, zoom et lecteur d'écran sur les interfaces actuelles ; retester les parcours concernés sur mobile et ordinateur après intégration du design final. | Confirmer sur le site effectivement servi les parcours et contenus susceptibles de différer de l'environnement local ; ne pas reporter les vérifications possibles en local. |
| Charge | Pagination, isolation, N+1, concurrence applicative et scénarios de reprise avec données synthétiques. | Mesurer depuis un client distinct le débit, les latences, les erreurs, le retard des files et les ressources saturées sur la chaîne réellement déployée, selon des seuils convenus avant la recette. |

**Report approuvé le 18/11/2026.** Seules les preuves qui exigent Render (colonne de droite) sont transférées à la phase de déploiement du bloc 15, après validation de l'ensemble du site par les deux parties. Elles restent obligatoires et bloquantes avant la production. Les vérifications réalisables en local restent au bloc 12 ; leurs résultats ne valent pas recette distante. Le report ne clôture pas le bloc 12 et n'autorise pas le bloc 13.

**Vérifications locales complémentaires — 18/11/2026 :**

| Périmètre | Contrôle et résultat |
|---|---|
| Lecteur d'écran / sémantique | Sur la nouvelle conversation, les préférences, l'inbox personnelle, le brouillon d'annonce, la file de rapprochement et la file de modération, l'arbre d'accessibilité Chromium contient les repères principaux et titres attendus et les contrôles exposent un nom accessible. C'est une sonde d'arbre d'accessibilité, pas un essai avec NVDA, VoiceOver ou un autre lecteur d'écran réel ; cet essai manuel reste ouvert. |
| Contraste | Les textes visibles de ces six pages passent la sonde locale : seuil WCAG calculé de 4,5:1 pour le texte courant et 3:1 pour le texte large. La sonde utilise les couleurs CSS calculables et le fond opaque le plus proche ; elle ne remplace pas un contrôle manuel des états dynamiques ou de toute combinaison graphique. |
| Zoom et reflow | Au viewport de 375 px et 1 280 px, puis à la moitié de ces largeurs (équivalent de reflow à 200 %), aucun débordement horizontal n'est observé après correction des boutons de conversation, d'annonce, de rapprochement et de modération. La simulation réduit le viewport CSS ; elle ne prétend pas simuler le moteur de zoom natif du navigateur. |
| Focus après erreur | Une erreur d'authentification revient au message d'alerte avec le focus placé sur l'alerte. Le test a révélé que l'échappement ERB transformait `tabindex="-1"` en valeur contenant des guillemets ; le balisage conditionnel et le focus à `turbo:load`/`DOMContentLoaded` corrigent ce défaut. |
| Listes et file | Régressions sur l'inbox personnelle, les notifications de commande et la file de rapprochement : comparaison à 1 et 20 lignes, nombre de requêtes SQL identique dans chaque paire. La file conserve une trace d'accès par ligne, soit 1 et 20 traces. Suite ciblée `1384` : **14 tests / 147 assertions**, zéro échec/erreur/ignoré. |
| Accessibilité navigateur | Suite système `72831` : **2 tests / 114 assertions**, zéro échec/erreur/ignoré, incluant les six pages, l'arbre d'accessibilité, le contraste, le reflow et le focus après erreur. |

Les régressions mesurent ici la croissance des lectures SQL, pas un débit, un p95 ou une capacité de pointe ; aucun objectif de latence local n'est déclaré atteint. Ces sondes locales ne valent pas une recette Render. Restent ouverts : essai manuel avec un vrai lecteur d'écran, contrôles après réception/intégration des maquettes validées, et profils chiffrés de charge/latence à approuver avant la recette distante. Le report de ces derniers critères Render au bloc 15 reste tel qu'approuvé.

**Contrôles du 20/11/2026 sous Ruby 4.0.10 :** `Gemfile.lock` conserve les versions applicatives précédentes et ajoute les variantes génériques de `ffi` et `nokogiri`, la dépendance `mini_portile2` et Bundler 4.1.0 ; le bundle est satisfait et l'hôte comme l'image utilisent les variantes natives x86_64-linux-gnu. Le premier passage Rails a révélé une assertion `assert_equal nil` interdite par Minitest quand la commande individuelle gagne une course ; les deux issues gardent leur assertion métier avec `assert_nil` pour cette branche. Après correction : **639 tests / 5 322 assertions**, seed `273` ; navigateur complet : **22 tests / 433 assertions**, seed `39918`, sans échec, erreur ni test ignoré. RuboCop : **563 fichiers, aucune infraction** ; Brakeman : aucun avertissement ; Zeitwerk, Importmap Audit et `git diff --check` réussis. L'image Docker locale Ruby 4.0.10 est reconstruite, ses assets compilent et `bundle check` réussit ; la commande `bundle` de l'image utilise Bundler 4.1.0. Deux avertissements Ruby de `rack-test` 2.3.0 concernent un gel futur de chaînes, sans échec actuel.

**Audit historique avant correctif :** la base locale d'avis arrêtée au 16/08/2026 ne signalait rien. Une base isolée actualisée au 19/11/2026 (`49bb1fb`) signalait **sept avis Puma 8.0.2**, dont les correctifs annoncés exigent Puma 8.0.3 ou ultérieur dans la branche 8. Le verrou fourni n'avait pas été modifié lors de ce premier bilan. Références : [avis Puma](https://github.com/puma/puma/security/advisories), notamment `GHSA-86xc-wrr9-xmmq`, `GHSA-jm4r-w4xx-qxw7`, `GHSA-m5xw-3hrw-qcmf`, `GHSA-r885-m39c-939g`, `GHSA-rf6g-xhmp-gm7v`, `GHSA-x646-wp7c-h9mg` et `GHSA-xw3h-pgr9-3vg7`.

**Correctif Puma autorisé le 20/11/2026 :** cible **8.0.4**, qui inclut aussi les correctifs du 17/11/2026 `GHSA-4v6q-hvv7-49h9` (épuisement mémoire TLS) et `GHSA-rhww-p99c-hgj9` (parseur JRuby, distinct de notre exécution MRI). La contrainte `~> 8.0.4` interdit une mise à jour mineure générale ; `bundle update puma --patch --conservative` a uniquement changé la version Puma, sa contrainte et sa somme de contrôle par rapport au verrou utilisateur sauvegardé. L'ajout distinct de `twilio-ruby` 7.13.1 pour le vérificateur de signature officiel n'a changé aucune autre version existante. Audit isolé actualisé, commit `49bb1fbb35476f27f8cfbfcb943790633836dc1c` du 19/11/2026 : **aucune vulnérabilité signalée**, sans exclusion d'avis. Les suites finales et la reconstruction après les dernières modifications sont consignées ci-dessous.

**Accessibilité complémentaire :** Chrome graphique isolé, largeur de fenêtre 1 280 px, zoom natif réglé par touches OS et vérifié par `devicePixelRatio` à **200 %** : nouvelle conversation, préférences, inbox personnelle et brouillon d'annonce sans débordement horizontal (**1 test / 17 assertions**). Le même contrôle couvre désormais les files administrateur de rapprochement et de modération, après authentification MFA (**1 test / 19 assertions**, seed `14971`). Un premier lancement de cette sonde n'a pas démarré Chrome avec le ChromeDriver système incompatible ; le lancement avec le pilote 157 explicitement configuré a réussi. Les autres parcours et le zoom natif mobile restent à vérifier. Orca 42.0 a été préparé sans installation système dans une session Xvfb/D-Bus isolée ; sa connexion à la synthèse et son initialisation n'ont pas été fiables. Les traces partielles ne constituent pas une validation au lecteur d'écran réel : un essai complet avec synthèse fonctionnelle reste obligatoire en local.

**Twilio Programmable Messaging + Verify — préparation uniquement, hors report.** Aucun compte, crédit, appel, SMS ou coût réel. La configuration `sms_enabled` reste `false`, et téléphone/consentement ne peuvent pas être activés par ces tests.

| Arbitrage à approuver | État, estimation publique et point à confirmer |
|---|---|
| Tarifs France | Au 18/11/2026, la page officielle affiche un tarif SMS France de **0,0798 USD par SMS** et un composant tarifaire affiché à **0,0075 USD** ; elle précise que des frais opérateur supplémentaires peuvent s'appliquer et que **0,001 USD** est facturé pour un message terminé au statut `Failed`. Confirmer le détail du composant 0,0075 par opérateur/direction, les segments et la tarification de chaque renvoi. Verify affiche **0,05 USD par vérification réussie, plus les frais SMS du canal** : le plancher indicatif avec un SMS est donc autour de **0,1298 USD** avant surcharges variables, taxes, change ou renvois, et n'est pas un devis. Les prix peuvent changer. Sources : [SMS France](https://www.twilio.com/en-us/sms/pricing/fr), [Verify](https://www.twilio.com/en-us/verify/pricing). |
| Expéditeur et formalités | Twilio indique que le trafic A2P en France ne peut pas utiliser un numéro mobile français ; les voies citées sont Sender ID alphanumérique, short code ou numéro de plateforme technique. Pour le Sender ID français, la procédure Twilio exige une lettre d'autorisation (LOA) signée et les documents d'enregistrement ; la page d'aide annonce le Sender ID sans frais, hors trafic. Confirmer l'éligibilité de YooMarkeet et la compatibilité effective du Sender ID avec **Verify**, les éventuels frais/délais et le contenu du message avant tout compte. Sources : [Restrictions France](https://help.twilio.com/articles/223133827-Limitations-on-sending-SMS-to-French-mobile-numbers-), [enregistrement Sender ID](https://help.twilio.com/articles/36973882933787-How-to-Register-an-Alphanumeric-Sender-ID-in-France). |
| Données et conditions | Le mode Messaging IE1 annonce un traitement/stockage du corps SMS et du numéro dans la région UE jusqu'au raccordement opérateur ; routage de secours, opérateurs télécoms et support « follow-the-sun » peuvent impliquer d'autres régions. Le DPA public s'applique selon le contrat et renvoie aux politiques de conservation du service ; la résidence et la rétention **spécifiques à Verify**, la liste des sous-traitants, transferts, journaux et procédure d'effacement doivent être confirmés par écrit pour les deux produits. Aucun choix de durée ni purge n'est fait ici. Sources : [résidence SMS UE](https://www.twilio.com/docs/global-infrastructure/sms-eu-data-residency), [DPA Twilio](https://www.twilio.com/en-us/legal/data-protection-addendum), [Verify](https://www.twilio.com/docs/verify). |
| Budget et plafonds | La configuration locale actuelle propose 100 SMS/jour, 500 unités de « cents »/jour et 10 cents par message ; aucune devise fournisseur n'est associée à ces valeurs. Le plafond de 10 cents ne couvre déjà pas le plancher indicatif d'une vérification réussie (~0,1298 USD, avant frais/taxes) : ne pas le reprendre comme budget réel. **Proposition non approuvée pour un essai contrôlé :** plafond de pilote de 15 USD au total, 5 USD/jour, au plus 20 démarrages Verify vers des téléphones de test consentis, en maintenant les limites validées de 3 demandes/15 minutes, 5/jour et 5 essais de code. Exiger un plafond fournisseur ou une protection de dépense équivalente, une réserve par opération couvrant le coût Verify + chaque SMS/renvoi et un arrêt ferme ; confirmer devise, taxes et frais avant approbation. Cette proposition n'est pas configurée ni activée. |

**Garde-fous du premier périmètre hors réseau :** `TwilioSmsGatewayTest` rejette toute opération sans transport de test et bloque aussi l'environnement production malgré un transport injecté ; les rejets/temps morts sont explicites, expurgés et sans renvoi ; numéros/SID/codes, corps et URL de callback invalides n'atteignent pas le transport ; les contrats d'URL, paramètres français SMS, références de réponse et absence de PII dans les traces sont testés. Les tests téléphone/préférences couvrent la vérification requise, le consentement SMS distinct et l'impossibilité de consentir sans numéro vérifié. Les signatures, reçus de callback et réservations atomiques sont désormais implémentés pour les tests hors réseau décrits ci-dessous ; aucun résultat ne concerne un callback réel. Un accord explicite distinct sur tarifs complets, traitement des données, expéditeur et budget reste obligatoire avant compte, crédit, appel ou SMS.

#### Préparation technique Twilio — architecture validée le 20/11/2026, hors réseau uniquement

| Brique | Proposition et tests hors réseau |
|---|---|
| Signature et origine | Un point d'entrée désactivé par défaut vérifierait `X-Twilio-Signature` avec le validateur officiel Twilio et le secret hors journaux ; URL publique exacte issue d'une configuration de confiance, jamais reconstruite à partir d'un en-tête client non fiable. Pour les formulaires, inclure tous les paramètres ; pour JSON, contrôler le corps brut et `bodySHA256` selon le contrat Twilio. Tester vecteurs officiels, paramètres ajoutés ou répétés, encodage, URL/proxy, secret absent ou tourné, signature absente/falsifiée et corps altéré. Une signature seule ne garantit pas la fraîcheur. Source : [sécurité des webhooks Twilio](https://www.twilio.com/docs/usage/webhooks/webhooks-security). |
| Rejeu et ordre | Prévoir une table de reçus de callback à clé étrangère vers une tentative, empreinte HMAC des données nécessaires et contrainte d'unicité ; mise à jour d'état sous verrou, doublons idempotents, états terminaux non rétrogradés et callbacks contradictoires signalés. Si un callback arrive avant la réponse associant le `MessageSid`, le conserver en attente authentifiée avec métadonnées minimales, sans attribuer arbitrairement l'envoi ni lever la réserve de coût ; rapprochement ultérieur. Tester doublons simultanés, ordre inversé, identifiants inconnus, arrivée avant réponse et absence de contenu/numéro/secret dans les logs. Aucune nouvelle durée de conservation ni purge. |
| Réservation atomique | Proposer `sms_budget_periods` avec période, devise, plafonds en unités entières, total réservé et engagé ; unicité période/devise et contraintes de valeurs non négatives. Une table `sms_attempts` référencerait la période et le compte, l'opération, une clé d'idempotence unique, le coût maximum réservé, l'état et la référence fournisseur facultative unique ; rattachement explicite à la source métier et à la révision du contact. Verrouiller les compteurs dans un ordre constant en transaction avant toute émission ; distinguer plafonds global, compte et numéro pseudonymisé. Devise, période, coût maximal incluant Verify, segments et frais restent à arbitrer. |
| Incertitude et contrôle | Une panne après émission conserve la réservation et passe la tentative en état incertain ; ni reprise ni libération automatique sans preuve. Une émission doit revalider numéro vérifié, révision, consentement et limites. Tester concurrence PostgreSQL au dernier crédit, répétition d'idempotence, rollback, changement de numéro/consentement, dépassement du plafond, limite de période, interruption avant/après émission et callback concurrent. Le plafond applicatif ne garantit pas à lui seul un plafond de facturation fournisseur ; en prévoir un indépendamment. |

Validation explicite du 20/11/2026 : implémentation et tests hors réseau autorisés, sans activation, compte, crédit, appel ni SMS réel. Clarifications approuvées : l'association d'un reçu de callback à une tentative est nullable tant que le rapprochement n'est pas sûr ; une tentative est créée avant émission et une référence opaque dans l'URL signée aide à la corrélation, sans jamais rapprocher sur le seul numéro. Conserver un reçu authentifié avant acquittement ; les contradictions doivent rester visibles. Une signature ne prouve pas la fraîcheur.

Verify prouve la possession d'un numéro sur demande explicite : son démarrage ne peut pas exiger que ce numéro soit déjà vérifié ni le consentement aux alertes de livraison. Il reste soumis aux limites anti-abus et au budget. À l'inverse, les SMS de livraison exigent un numéro vérifié, la révision courante du contact et un consentement distinct actif. Une vérification réussie ne crée pas ce consentement ; un accusé de livraison ne vérifie pas le numéro.

Les résultats de transport et de facturation sont distincts : `sent`, `failed` et `undelivered` ne suffisent pas à établir le coût final. Après une émission possible sans résultat certain, garder la réserve et l'état incertain, sans renvoi ni libération automatique. Toute reprise opérateur doit conserver rôle plateforme, MFA, motif, attestation explicite et audit. Les plafonds réels, la devise et les conditions fournisseur restent soumis à une autorisation distincte ; aucune nouvelle purge n'est autorisée.

**Implémentation locale du 20/11/2026 :** tentatives persistantes avant émission, boîte de réception authentifiée à association nullable et registre budgétaire PostgreSQL ; route callback uniquement dans l'environnement de test. Le SDK officiel 7.13.1 sert au validateur local de signature, sans transport HTTP fourni. Les reçus conservent une empreinte HMAC de l'origine compte/service ; les alias `SmsSid`/`SmsStatus` sont normalisés avant stockage. L'authentification précède la persistance, les doublons sont idempotents, les états terminaux ne régressent pas et les contradictions restent visibles. Le filtrage Rails couvre aussi les paramètres fournisseur et les jetons de corrélation, sans exposer numéros, SID ni secrets.

Le registre réserve sous verrou les enveloppes globales, compte et numéro pseudonymisé. Pour Verify, **une seule enveloppe par challenge**, partagée par les essais de code, doit couvrir explicitement le maximum autorisé (SMS et réussite compris) ; elle n'est pas un devis ni un estimateur tarifaire réel. Les limites centralisées de 10 minutes, 5 essais, 3 demandes/15 minutes et 5/jour sont contrôlées sous verrou, avec révision du contact et refus de réutilisation d'un succès. Le montant engagé consomme prudemment le maximum réservé, pas une facture définitive. Une interruption après émission possible conserve l'incertitude et interdit renvoi/libération automatiques. Le rapprochement conserve rôle plateforme, MFA, motifs, preuve attestée et audit, sans émettre de SMS. La migration d'origine refuse d'inventer une provenance pour une ancienne inbox sans preuve ; intervention explicite requise si de telles lignes existent. Aucun historique n'est purgé.

#### Vérifications finales locales du 20/11/2026 après correctifs

| Contrôle | Preuve et résultat |
|---|---|
| Rails complet, Ruby 4.0.10 / Puma 8.0.4 | `PARALLEL_WORKERS=1 bin/rails test --seed 273` : **682 tests / 5 574 assertions**, aucun échec, erreur ni test ignoré. Inclut les tests de signatures, callbacks orphelins/dupliqués/contradictoires, limites Verify, enveloppe unique, concurrence budgétaire et rapprochement protégé. |
| Navigateur complet | Trois exécutions séparées et séquentielles, seeds **39918, 18456, 72831** : chacune **22 tests / 436 assertions**, aucun échec, erreur ni test ignoré. Chrome 157 et pilote 157 explicitement sélectionnés ; aucun retry automatique, clic JavaScript ou délai arbitraire. |
| Régression mobile du contexte professionnel | Un premier passage 39918 a échoué avant le choix du créneau : le GET HTML du checkout avait bien reçu 200, mais le rendu issu du formulaire précédent pouvait encore remplacer la page. Le test avançait sans vérifier le retour serveur de l'enregistrement. Il attend désormais les trois valeurs persistées dans les champs cachés rendus par le serveur, et non les radios déjà cochées côté navigateur. Assertions d'URL, de créneau et de commande conservées. Scénario ciblé : **1 test / 25 assertions**, puis les trois suites complètes ci-dessus. Ce résultat ne suffit pas à attribuer l'incident à Ruby ou Puma. |
| Qualité et sécurité | RuboCop : **587 fichiers, aucune infraction** ; Brakeman : **0 erreur, 0 avertissement** ; Zeitwerk, Importmap Audit, Bundler Audit et `git diff --check` réussis. L'alerte initiale Brakeman sur l'interpolation du verrou consultatif PostgreSQL a été corrigée par un paramètre `bigint` lié, sans exclusion ; son résultat `void` est explicitement converti en texte pour éviter un avertissement OID du pilote. |
| Image Docker locale | Reconstruction réussie après le dernier code ; Ruby **4.0.10**, Puma **8.0.4**, SDK **7.13.1**, commande `bundle` et runtime `bundle exec` **4.1.0**, `bundle check` réussi. Conteneur exécuté avec **réseau désactivé**, sans préparation de base : démarrage Puma production, `/up`, deux lectures keep-alive, redirection HTTPS et arrêt après TERM vérifiés. Checkout/SMS désactivés et route callback absente. La sonde a d'abord considéré à tort le statut SIGTERM attendu comme un échec ; son contrôle accepte désormais uniquement le succès ou ce signal demandé, avec borne d'arrêt conservée. |
| Limites non masquées | Deux avertissements de gel futur de chaînes de `rack-test` 2.3.0 subsistent. Zeitwerk rappelle que les previews de mailer de test ne font pas partie des répertoires eager-loadés. Les avertissements RubyGems/URI et RDoc de l'outillage LSP restent consignés. Aucune incompatibilité bloquante observée dans ces vérifications ; elles ne certifient pas un environnement distant. |

**Critères encore ouverts :** écoute humaine NVDA des parcours YooMarkeet, reportée le 20/11/2026 après intégration des maquettes client validées et bloquante avant production ; approbation distincte des coûts/données/expéditeur/plafonds Twilio, estimateur réel revu et essai réel contrôlé (statuts suivis par API/console) ; recettes Render reportées au bloc 15 selon l'arbitrage précédent, y compris, depuis le 20/11/2026, le seul essai des callbacks Twilio réels, bloquant avant production. Le bloc 12 reste ouvert, le bloc 13 non démarré ; interfaces provisoires, aucune ressource Render, dépense, nouvelle purge ni activation du checkout de production. **Mise à jour du 20/11/2026 (13 h 47) :** bloc 12 en pause sans clôture ; essai Twilio réel reporté à la recette de fin de projet, NVDA après intégration du design final ; cadrage du bloc 13 autorisé (voir « Pause du bloc 12 »).

#### Environnement de développement et recette NVDA — autorisation du 20/11/2026

Workspace approuvé : application Rails `YooMarkeet`, cahiers des charges et maquettes en trois racines séparées. L'ancienne configuration Serena du parent est conservée ; le nouveau projet `YooMarkeet-Rails` utilise la racine Rails. La commande MCP utilisateur ne doit plus passer `serena@latest` comme nom de projet ; la configuration du dossier Rails fournit `--project` explicitement. Les deux serveurs Ruby LSP (extension VS Code et backend Serena) doivent être vérifiés séparément après activation.

**Preuves locales du 20/11/2026 :** workspace créé et ouvert dans une nouvelle fenêtre WSL, extension Shopify Ruby LSP 0.10.8 installée côté WSL. Les journaux VS Code et Serena et les processus de chaque serveur confirment séparément la racine Rails, l'exécutable Ruby 4.0.10 et `BUNDLE_GEMFILE` vers le bundle composé de l'application ; ce dernier évalue le Gemfile Rails. VS Code utilise `rvm-auto-ruby`, Ruby LSP 0.26.11 et les extensions Rails 0.4.8/RuboCop 1.92.2. Une sonde temporaire a réellement interrogé les fournisseurs VS Code : trois racines attendues, diagnostics Prism sur un document volontairement invalide, navigation depuis le contrôleur vers `GroupDelivery` à la ligne 30 du modèle ; sonde et extension temporaire retirées ensuite. Serena retrouve la même déclaration, ses références et les erreurs Prism sur une sonde invalide distincte, retirée ensuite. Les fichiers de configuration Serena parent sont identiques à leur sauvegarde préalable et ses mémoires étaient vides ; aucun ancien projet, cache ou mémoire n'a été supprimé. Les journaux signalent encore des avertissements de constantes RubyGems/URI et RDoc réinitialisées lors de la composition ; ils ne sont pas masqués et n'empêchent pas l'initialisation des deux serveurs.

**Installation NVDA Windows :** télécharger uniquement depuis [NV Access](https://www.nvaccess.org/download/), sélectionner l'option sans don si souhaité (aucun achat requis), vérifier la signature numérique « NV Access Limited », puis lancer l'installateur, accepter la licence et choisir « Installer NVDA sur cet ordinateur ». Confirmer les éventuelles demandes Windows soi-même ; le démarrage automatique à l'ouverture de session n'est pas requis pour la recette. Le téléchargement officiel 2026.3.1 a été préparé dans le dossier Téléchargements Windows, sa signature Authenticode est valide et son lancement interactif a été demandé. Cela ne vaut pas confirmation de l'installation ni validation de la synthèse.

**Limite de cet environnement :** PowerShell Windows est accessible depuis WSL ; les processus et contrôles UI Automation peuvent être inspectés. L'assistant n'écoute pas la sortie sonore de la session Windows et ne peut pas attester seul l'intelligibilité des annonces. Le test doit utiliser Chrome/Firefox **Windows** avec NVDA Windows, pas le Chrome Linux/Xvfb de Selenium. Le compte rendu final exige l'écoute et la confirmation de l'utilisateur.

Le lanceur NVDA démarre effectivement sa copie temporaire Windows : son journal annonce NVDA 2026.3.1 AMD64 et le chargement de la synthèse OneCore. La présence d'une installation permanente n'est pas encore confirmée ; il reste à terminer l'assistant Windows et à vérifier la voix à l'oreille. Ces preuves ne constituent pas une recette des parcours ni une validation humaine.

**Mise à jour du 20/11/2026 — recette manuelle en pause :** l'utilisateur confirme que NVDA fonctionne bien dans le Bloc-notes. Ce retour confirme le fonctionnement rapporté dans cette application, sans attester une installation permanente ni une annonce sur YooMarkeet. L'écoute des parcours YooMarkeet n'a pas été réalisée et n'est pas validée ; elle reprendra avec l'utilisateur lorsqu'il sera disponible. Aucune annonce entendue sur le site ni aucun résultat de parcours ne sont inventés.

**Report validé par l'utilisateur le 20/11/2026 :** la recette manuelle NVDA de YooMarkeet est reportée **après intégration des maquettes validées par le client**. L'essai dans le Bloc-notes prouve seulement que NVDA et sa synthèse fonctionnent sur le poste Windows ; il **ne prouve pas que YooMarkeet est accessible**. Ce report ne vaut ni validation ni dispense : la recette NVDA finale, sur l'interface définitive et selon la procédure ci-dessous, reste **obligatoire et bloquante avant la production**. Les contrôles automatisés ou clavier réalisés d'ici là sont des préparations ; ils ne remplacent pas l'écoute humaine.

**Procédure de recette accompagnée :**

1. Relever versions Windows, NVDA et navigateur. Démarrer NVDA, choisir une voix française audible, identifier la touche NVDA (Insertion ou Verr. maj.) et vérifier une annonce simple. Ouvrir si utile le visualiseur de parole via NVDA+N → Outils ; ne pas y exposer de secrets ni de données réelles.
2. Utiliser uniquement des données synthétiques et un serveur Rails local lié à l'interface de boucle locale. Ouvrir son URL localhost dans le navigateur Windows ; ne pas exposer un port publiquement. Prévoir des comptes acheteur, vendeur et plateforme avec MFA de test, sans désactiver les permissions.
3. Tester au clavier : connexion et erreur volontaire (annonce de l'alerte et focus après erreur), nouvelle conversation et ses champs, préférences (catégories/canaux et SMS toujours indisponibles), inbox personnelle et ouverture d'une notification, brouillon d'annonce sans diffusion, puis files administrateur de rapprochement et de modération après MFA. Ne lancer aucun envoi réel ni reprise d'envoi.
4. Pour chaque tâche, vérifier titres/repères, ordre de lecture, noms et états des contrôles, liens compréhensibles, absence de piège clavier, erreurs annoncées et retour du focus. Utiliser Tab/Maj+Tab, les commandes de lecture NVDA, H pour les titres et NVDA+Tab pour le focus selon le mode de navigation.
5. Régler le zoom natif du navigateur à 200 %, puis vérifier reflow, accès aux commandes et focus visible à la largeur mobile et ordinateur prévue. Revenir à 100 % après recette. Distinguer ce contrôle du redimensionnement CSS automatisé.
6. Consigner, par parcours, annonce effectivement entendue, résultat métier, anomalie/reproduction et validation humaine. Aucun succès global tant qu'un parcours requis est bloqué. Refaire obligatoirement la recette après intégration du design client validé, avant production ; elle ne remplace pas les critères distants Render reportés au bloc 15.

#### Contrôles autonomes pendant la pause NVDA — 20/11/2026

Sondes navigateur ponctuelles exécutées via Ruby sur l'entrée standard, sans ajout de fichier de test ni changement du code applicatif. Elles complètent les preuves locales précédentes, sans relancer les suites complètes déjà vertes. Environnement Rails `test`, comptes synthétiques `example.test`, transport e-mail `:test` vérifié avant les scénarios, serveur Capybara limité à `127.0.0.1:39071`, Chrome et pilote 157 explicitement sélectionnés ; résolution Selenium hors ligne.

| Périmètre | Contrôle et résultat |
|---|---|
| Conversation au clavier | À deux largeurs de fenêtre, 375 et 1 280 px : accès au sélecteur par Tab, parcours sélecteur → objet → destinataire → bouton, soumission par Entrée vers un destinataire synthétique inexistant. Le refus serveur revient sur la nouvelle conversation, place le focus sur l'alerte traduite et permet de rejoindre à nouveau le formulaire par Tab puis de le quitter par Maj+Tab. Aucune conversation créée ni e-mail ajouté au transport de test. |
| Préférences au clavier | Aux mêmes largeurs : retrait des e-mails de messages directs par Espace, puis réactivation par Entrée. Confirmation serveur, état persistant et deux événements d'historique vérifiés. Les SMS restent indisponibles, sans bouton d'activation ; aucun e-mail ajouté au transport de test. |
| Exécution et limite | Seed `273` : **4 tests / 52 assertions**, aucun échec, erreur ni test ignoré après correction d'un sélecteur de la sonde. Le premier passage avait deux échecs : `assert_button` ne trouvait pas le libellé ARIA attendu ; le contrôle a été remplacé par un sélecteur explicite de l'attribut `aria-label`, sans modification de l'application. Aucun défaut applicatif établi par ces sondes. Elles ne prouvent ni les annonces NVDA, ni le focus visuel dans tous les états, ni une recette exhaustive clavier ou zoom natif. |
| Inbox, brouillon d'annonce et files administrateur au clavier (complément du même jour) | Sonde temporaire conservée hors dépôt (dossier de session Copilot), mêmes conditions, fenêtres de 375 et 1 280 px. Sur chaque page : **tous les éléments focalisables visibles atteints par Tab** dans l'ordre du document (inbox 22/22, brouillon 22/22, rapprochement et modération 26/26 chacune), **indicateur de focus calculé présent** (contour ou ombre) et élément focalisé dans la zone visible, retour Maj+Tab sur le dernier puis l'avant-dernier contrôle, donc aucun piège. Inbox, avec un événement de sécurité synthétique rattaché à l'acheteur de test : « Marquer comme lue » par Entrée (compteur non lu 3 → 2), puis lien « Ouvrir » atteint par Tab et activé par Entrée vers la page compte, qui expose un titre de niveau 1. Brouillon : objet et message saisis au clavier, envoi sans groupe refusé par le serveur avec **focus placé sur l'alerte**, case de groupe cochée par Espace, puis brouillon enregistré au statut `draft`, sans e-mail ni diffusion. Files administrateur après MFA de test. Seed `273` : **6 tests / 112 assertions**, aucun échec ni erreur. Les échecs des premiers passages venaient de la sonde (Tab envoyé à l'élément, identifiants tronqués identiques, contrôle Maj+Tab après sortie de page, validation native du navigateur sur message vide, élément périmé pendant un rendu Turbo) et ont été corrigés dans la sonde seule. |
| Observations à reprendre en recette NVDA | Après enregistrement réussi du brouillon ou ouverture d'une notification, la nouvelle page place le focus au début du document ; le message « Brouillon enregistré. » est rendu en `role=status`. Vérifier à l'écoute qu'il est bien annoncé et que le titre de la page d'arrivée est perceptible. Le zoom natif mobile n'est pas couvert. Aucun défaut applicatif établi ; aucun code modifié. |

**Périmètre inchangé :** recette humaine NVDA en pause et toujours obligatoire ; Twilio strictement hors ligne, essai réel toujours requis au bloc 12 après autorisations distinctes ; preuves Render au bloc 15 et bloquantes avant production. Aucun changement de schéma, migration, nouvelle purge, migration Serena, déploiement ou activation du checkout de production. Le bloc 12 reste ouvert et le bloc 13 n'est pas commencé.

#### Migration de l'outillage Serena demandée le 20/11/2026 — préparation conservée, validation native bloquée

Cette intervention ultérieure autorise uniquement la migration de configuration Serena ; elle ne change pas les fonctionnalités ni les gates du bloc 12.

| Point | État et preuve |
|---|---|
| Sauvegarde et ancienne configuration | Sauvegarde préalable vérifiée par comparaison binaire dans le dossier de session Copilot. L'ancien `.vscode/mcp.json` est conservé intégralement sous `.vscode/mcp.legacy.json`, nom non chargé automatiquement ; aucun contenu de cette configuration n'est supprimé. SHA-256 de l'original, de la sauvegarde et de l'archive : `d3dceed3fefd3292891578a54a28da55b66f76e6a00f28f23e7a9211f3a64787`. Ne pas rétablir simultanément le fichier ancien et le fichier natif. |
| Configuration native préparée | `.mcp.json` à la racine Rails, enveloppe `mcpServers`, serveur `oraios/serena`, transport `stdio`, commande `uvx` et arguments existants conservés, `--project` et `cwd` fixés explicitement à `/home/remy/Pro/Yoo-Markeet/YooMarkeet`. JSON et chemins vérifiés ; aucun nouvel outil installé. |
| Contrôle dans un nouveau chat Copilot | Découverte puis appels réels de `oraios-serena-initial_instructions` et `oraios-serena-serena_repl`. `s.cfg.get_current_config()` indique le projet `YooMarkeet-Rails` et un backend LSP prêt ; `s.lsp.find_symbol('/GroupDelivery', relative_path='app/models/group_delivery.rb', include_body=False)` retrouve la classe à la ligne 30. Aucune modification par le chat de contrôle. |
| Source native non validée | Le REPL identifie son processus `151548` et son répertoire courant Rails. La lecture de sa commande réelle montre cependant `start-mcp-server --context ide-assistant --project-from-cwd`, correspondant à la définition MCP utilisateur héritée, pas au `--project` explicite du nouveau fichier. La recherche de symbole réussie ne valide donc pas la bascule native. Serena rapporte aussi le contexte effectif `claude-code` malgré l'argument `ide-assistant` ; la cause de cet écart n'est pas établie. Les processus préexistants d'autres sessions n'ont pas été arrêtés. |
| Préservation et suite nécessaire | Configurations Serena du projet Rails et du parent, configuration Serena globale, configuration MCP utilisateur et inventaires de mémoires conservés. Une intervention sur l'activation de l'entrée utilisateur héritée reste à arbitrer avant un nouveau contrôle de provenance ; aucune modification globale n'est autorisée par défaut en l'absence de réponse de l'utilisateur. Ne pas lancer un second serveur pour contourner ce blocage. |
| Désactivation locale étudiée (même journée) | VS Code propose `Disable (Workspace)` sur un serveur MCP d'une session d'agent : l'état est enregistré par dossier de travail dans `~/.vscode-server/data/User/globalStorage/agent-host-storage.json` (WSL), sans modifier le `mcp.json` du profil Windows. Cette action ne peut être déclenchée que par l'utilisateur depuis l'interface ; aucun réglage n'y figure à ce jour. Prérequis constaté : l'hôte transmet les désactivations au moteur Copilot par nom exact (`disabledMcpServers`). Comme `.mcp.json` réutilise le nom `oraios/serena`, désactiver l'entrée héritée couperait aussi la nouvelle. Ordre retenu si la migration est reprise : 1) désactivation workspace de l'entrée héritée par l'utilisateur, 2) renommage de l'entrée de `.mcp.json` sous un nom distinct, 3) contrôle de provenance dans une nouvelle session. |
| Décision utilisateur du 20/11/2026 | Conserver la configuration actuelle : Serena fonctionne depuis la racine Rails. Aucune désactivation, aucun renommage et aucune modification du profil VS Code. Migration native **en attente**, à reprendre seulement si elle devient nécessaire ; elle **ne bloque pas le bloc 12**. |
| `@ruby` et `@supabase` | Les manifestes installés les déclarent comme participants de chat d'extensions, distincts de cette configuration MCP. Aucune migration automatique. Conserver Ruby LSP ; aucune action Supabase nécessaire au périmètre Rails/PostgreSQL local actuel. |

**Statut :** préparation et sauvegarde terminées, recherche sémantique fonctionnelle depuis la bonne racine, mais **migration native non déclarée validée** et mise en attente par décision utilisateur, sans effet bloquant sur le bloc 12. Aucun code Rails, schéma ou donnée métier modifié ; NVDA en pause, Twilio hors ligne, bloc 13 non commencé.

#### Fiche de décision — essai Twilio réel du bloc 12 (préparée le 20/11/2026, non approuvée)

**Fiche historique Twilio uniquement : remplacée par le cadrage Brevo du 23/11/2026 ; aucun des achats ou essais ci-dessous n'est autorisé.**

Cette fiche prépare la décision de l'utilisateur. Elle **n'autorise rien** : aucun compte, crédit, appel, SMS réel ni dépense sans accord distinct et explicite. Légende : **Écrit public** = page Twilio publique datée, consultée sans compte (ni devis, ni contrat, ni engagement de Twilio envers YooMarkeet) ; **À confirmer** = à obtenir par écrit (devis, console, support ou commercial) ou à décider par l'utilisateur. **Aucun élément n'est à ce jour confirmé par un écrit contractuel ou un devis Twilio adressé à YooMarkeet.**

**1. Coûts unitaires** — pages revérifiées le 20/11/2026 ([SMS France](https://www.twilio.com/en-us/sms/pricing/fr), « Pricing current as of November 2026 » ; [Verify](https://www.twilio.com/en-us/verify/pricing), « as of October 2026 ») ; valeurs identiques aux relevés des 17 et 18/11.

| Poste | Écrit public (USD, hors taxes) | À confirmer |
|---|---|---|
| SMS sortant France, Sender ID alphanumérique ou numéro international | 0,0798 par **segment** ; « additional carrier fees may apply » | Frais opérateur réels pour la France, devise de facture, TVA/autoliquidation |
| Verify (OTP par SMS) | 0,05 par vérification **réussie** + frais du canal SMS ; pas de frais de base si échec/expiration, mais chaque SMS envoyé (y compris relance) reste facturable | Tarif du canal SMS Verify vers la France (le tableau Verify ne cite que les États-Unis et renvoie aux prix SMS) ; expéditeur utilisé par Verify |
| Message terminé en `Failed` | 0,001 par message | Autres frais d'échec ou de rejet opérateur |
| Sender ID alphanumérique | Location gratuite ; SMS uniquement, sens unique | Frais ou délais d'enregistrement France |
| Options non retenues pour l'essai | SMS entrant 0,0075 ; numéro international dès 1,15/mois ; Engagement Suite 0,015 (1 000 gratuits/mois) ; protection SMS pumping 0,025/message | Ne pas activer ; confirmer si une protection anti-fraude Verify est incluse sans surcoût |

**2. Coût de l'essai et plafond proposé** — remplace, pour l'essai seul, les propositions antérieures non approuvées (2 USD d'essai, pilote 15 USD, 5 USD/jour, 25 USD/mois). Ces dernières restent des pistes pour une activation générale, qui exigera un nouvel accord.

| Scénario (France métropolitaine, 1 segment) | Calcul public | Total HT | Avec 20 % de TVA éventuelle |
|---|---|---|---|
| Nominal : 1 OTP réussi + 1 alerte | 2 × 0,0798 + 0,05 | **0,2096 USD** | 0,2515 USD |
| Avec 1 relance OTP | 3 × 0,0798 + 0,05 | **0,2894 USD** | 0,3473 USD |
| Maximum autorisé par le protocole d'essai (révisé le 20/11/2026) : 3 envois de code au total (relance ou second challenge compris), 1 seul succès, 1 alerte, 4 échecs `Failed` | 4 × 0,0798 + 0,05 + 4 × 0,001 | **0,3732 USD** | 0,4478 USD |

**Plafond proposé : 2 USD tout compris pour l'essai**, afin d'absorber des frais opérateur inconnus. Le seuil d'arrêt strict de 1 USD, appliqué **avant** chaque appel sur les montants réservés, est défini à la section 11 ; il remplace la formule antérieure « arrêt au-delà de 1 USD réellement constaté ». Plafond appliqué à trois niveaux : réservation applicative atomique (devise USD, période limitée à l'essai), alerte d'usage côté Twilio et absence de recharge automatique. **À confirmer :** montant minimal de crédit éventuellement exigé à l'ouverture d'un compte payant (non publié sur les pages consultées : il s'agit d'une avance, pas de la dépense autorisée), sort du solde non utilisé, possibilité d'un plafond dur côté Twilio (les alertes d'usage ne coupent pas la dépense) et différences d'un compte d'essai gratuit (destinataires vérifiés uniquement, mention ajoutée au message susceptible de changer la segmentation, Sender ID possiblement indisponible).

**3. Expéditeurs et formalités**

| Point | Écrit public | À confirmer ou décider |
|---|---|---|
| Alerte transactionnelle | Trafic A2P France : pas de numéro mobile français ; Sender ID alphanumérique, short code ou numéro de plateforme technique ([restrictions France](https://help.twilio.com/articles/223133827-Limitations-on-sending-SMS-to-French-mobile-numbers-)) | Proposition : Sender ID `YooMarkeet` ; éligibilité, délai d'enregistrement et comportement en l'absence d'enregistrement |
| Formalités Sender ID France | LOA signée et documents d'enregistrement ([procédure](https://help.twilio.com/articles/36973882933787-How-to-Register-an-Alphanumeric-Sender-ID-in-France)) | Signataire de la LOA (exploitant de la plateforme ou client GAEC), pièces à fournir, délai |
| OTP Verify | « Managed number pool », « Regulations Compliance », messages modèles approuvés | Expéditeur effectivement affiché en France, possibilité d'utiliser `YooMarkeet`, texte et langue du message |
| Organisation | Création de compte et acceptation des [conditions](https://www.twilio.com/en-us/legal/tos) (16/07/2026) | Titulaire du compte et de la facturation, moyen de paiement, personne habilitée |

**4. Traitement des données**

| Donnée ou point | Écrit public | À confirmer ou décider |
|---|---|---|
| Données transmises | Numéro E.164 du volontaire, OTP généré par Twilio, texte d'alerte synthétique, métadonnées (SID, statuts, horodatages, frais) | Texte exact sans donnée personnelle ni commerciale réelle |
| Région | Messaging disponible en IE1 ; Verify SMS non listé en IE1 ([disponibilité régionale](https://www.twilio.com/docs/global-infrastructure/regional-product-and-feature-availability), [résidence SMS UE](https://www.twilio.com/docs/global-infrastructure/sms-eu-data-residency)) ; secours, opérateurs et support peuvent impliquer d'autres régions | Région de chaque produit, transferts hors UE et garanties ; aucune résidence UE de bout en bout n'est promise |
| Cadre contractuel | [DPA](https://www.twilio.com/en-us/legal/data-protection-addendum) daté du 09/04/2026, rattaché au contrat | Acceptation du DPA, liste des sous-traitants, rétention des journaux de messages et de Verify, possibilité de suppression ou d'anonymisation après l'essai |
| Côté YooMarkeet | Numéro chiffré, empreinte HMAC, SID et statuts seulement ; filtrage des journaux testé hors réseau | Consentement écrit du volontaire pour l'essai ; aucun OTP, numéro, corps ou secret dans les journaux, tickets ou rapport ; aucune nouvelle purge sans accord |

**5. Prérequis techniques non encore réalisés** — à valider avant tout essai, par une proposition d'architecture distincte.
- Le gateway refuse tout environnement autre que `test` et ne dispose d'aucun transport HTTP : il faut un transport réel, des credentials hors dépôt et une autorisation limitée à l'essai (environnement dédié, liste d'autorisation d'un seul numéro, coupe-circuit, `sms_enabled` réservé au volontaire).
- **Callback de statut :** Twilio doit joindre une URL HTTPS publique. Sans Render (bloc 15), deux options sont possibles :
  - **A** — tunnel HTTPS temporaire vers un serveur local : expose un port et ajoute un tiers qui voit les callbacks, numéro compris ;
  - **B** — lire le statut final et le prix par l'API REST et la console, puis reporter le callback réel signé à la recette Render du bloc 15, ce qui modifie le périmètre de l'essai.
- **Choix à faire par l'utilisateur. Recommandation : B**, qui n'expose rien et n'ajoute aucun tiers, à condition d'accepter que le callback réel bascule au bloc 15. **Option B retenue par l'utilisateur le 20/11/2026** (voir la section suivante).

**6. Déroulé proposé** (une seule session, journal expurgé)

1. Accords écrits : coûts et plafond, expéditeur, données, option callback, volontaire et numéro, compte.
2. Création du compte par l'utilisateur, sans recharge automatique, avec alerte d'usage ; credentials dans le gestionnaire de secrets, jamais dans le dépôt ni dans le chat.
3. Activation limitée au seul numéro autorisé ; tout autre numéro est refusé.
4. Verify : démarrage, au plus 3 envois de code au total sur la séance (relances et second challenge compris), saisie d'un code faux puis du bon ; le numéro devient vérifié.
5. Consentement distinct aux alertes, puis une alerte transactionnelle d'un segment.
6. Contrôle du statut final par l'API REST ou la console Twilio (option B retenue, aucun callback réel), du rapprochement de la tentative et du coût facturé dans la console, comparé à la réservation.
7. Retrait du consentement : la nouvelle alerte est refusée sans SMS. Changement de numéro : vérification invalidée et alerte refusée sans SMS.
8. Coupure : SMS désactivés, credentials révoqués ou désactivés, solde et dépense relevés ; rapport expurgé consigné dans ce plan.

**7. Critères de réussite**
- Un seul numéro joint.
- Réservé + engagé ≤ 1 USD à tout instant (toute opération qui le dépasserait est refusée avant l'appel) ; dépense facturée ≤ montant réservé, et en tout état de cause ≤ 2 USD.
- Code faux refusé et bon code approuvé.
- Alerte reçue avec l'expéditeur convenu et un seul segment.
- Statut terminal cohérent et rattaché à la bonne tentative, sans doublon ni rétrogradation.
- Coût réservé ≥ coût facturé.
- Retrait du consentement et changement de numéro bloquants sans émission.
- Aucun OTP, numéro complet, corps de message ou secret dans les journaux.
- SMS de nouveau désactivés en fin d'essai.

Tout écart (expéditeur réécrit, segment supplémentaire, frais imprévu, statut incohérent) fait échouer l'essai et ouvre un correctif avant nouvel accord.

**8. Déjà vérifié en local, hors réseau — non relancé pour cette fiche :**
- `TwilioSmsGateway` et ses contrats : refus hors test et sans transport, entrées invalides, 404, timeout, absence de rejeu, filtrage ;
- signatures des callbacks avec le validateur officiel `twilio-ruby` 7.13.1, reçus idempotents, contradictions visibles et ordre inversé ;
- registre budgétaire atomique avec enveloppe Verify unique par challenge et limites 10 min, 5 essais, 3/15 min, 5/jour ;
- états incertains sans renvoi ni libération, rapprochement sous MFA, invalidation au changement de numéro, consentement distinct, `sms_enabled` à `false` ;
- preuves de référence : suite Rails 682 tests / 5 574 assertions (seed 273), navigateur 3 × 22 tests, RuboCop, Brakeman, Bundler Audit et image Docker hors réseau.

**Aucun de ces tests ne remplace l'essai réel**, qui reste un critère obligatoire de clôture du bloc 12.

**9. Décision du 20/11/2026 — option B et report des callbacks réels**
- **Option B retenue** : pendant l'essai du bloc 12, statut final, prix et nombre de segments sont lus par l'API REST ou la console Twilio. Aucun tunnel, aucune URL publique, aucune route de callback exposée.
- **Seul l'essai des callbacks Twilio réels signés est reporté au bloc 15** (recette Render). Il reste **obligatoire et bloquant avant la production**.
- Signature (validateur `twilio-ruby` 7.13.1) et idempotence des reçus : **acquises hors réseau uniquement**. Elles ne valent pas preuve de bout en bout.

**10. Réponses préalables à l'autorisation** (pages publiques consultées le 20/11/2026, sans compte)

| Question | Écrit public | À confirmer ou décider |
|---|---|---|
| Le compte gratuit suffit-il ? | **Non.** [Limites d'essai](https://help.twilio.com/articles/360036052753) : Sender ID alphanumérique interdit en projet d'essai ; envois uniquement vers des numéros vérifiés (le même numéro volontaire servirait aux deux produits) ; préfixe « Sent from a Twilio trial account » ; Verify limité à 35 SMS/jour avec nom verrouillé « SAMPLE TEST ». En France, l'expéditeur numérique international n'est ni supporté ni préservé ([guidelines France](https://www.twilio.com/en-us/guidelines/fr/sms)). | — L'essai gratuit ne remplit ni le critère d'expéditeur ni celui du texte ; il est écarté. |
| Coût minimal du compte payant | Passage en payant par un solde prépayé : montants proposés 20, 50 ou 100 USD, ou « Custom amount » ([mise à niveau](https://help.twilio.com/articles/55716209928475)) ; solde d'essai perdu ; recharge automatique optionnelle ; nom légal, téléphone, éventuellement pièce d'identité. TVA : autoliquidation avec un numéro de TVA UE valide, sinon TVA française de 20 % ([TVA](https://help.twilio.com/articles/360037869013)). | **Minimum du montant personnalisé non publié.** Hypothèse prudente : avance de **20 USD HT**, soit **24 USD avec TVA** sans numéro de TVA, dont au plus 2 USD consommés. Remboursement du solde inutilisé non trouvé : à considérer **non remboursable** jusqu'à écrit contraire. Entité contractante Twilio (US ou Irlande) et devise de facture à confirmer. **L'avance de trésorerie dépasse le plafond de 2 USD : elle exige un accord distinct de celui sur la dépense.** |
| Signataire de la LOA (Sender ID France) | « Authorized signatory of the Sender », sur papier à en-tête avec tampon, envoi à senderid@twilio.com ([procédure](https://help.twilio.com/articles/36973882933787)). | Représentant légal ou mandataire habilité **de l'entité qui exploite YooMarkeet et détient la marque**, logiquement aussi titulaire du compte Twilio. Le GAEC ne signe que s'il est l'émetteur. Délai non officiel : 5 à 10 jours ouvrés. Contradiction publique à lever : la page guidelines indique « Pre-registration: Not Required », la procédure d'aide exige la LOA. |
| Expéditeur affiché — Messaging (alerte) | Sender ID alphanumérique préservé en France ; noms génériques à éviter ; sur NRJ Mobile et Truphone, réécriture en short code aléatoire. | Proposé : **`YooMarkeet`** après enregistrement. Comportement avant enregistrement (blocage ou réécriture) à confirmer. Le volontaire doit être hors NRJ Mobile/Truphone, sinon l'essai d'expéditeur échoue par construction. |
| Expéditeur affiché — Verify (OTP) | Expéditeurs génériques AUTHMSG, TWVerify ou VerifyTWL par défaut dans 79 pays ; Sender ID propre possible en cochant l'usage Verify dans le formulaire d'enregistrement ([Verify](https://help.twilio.com/articles/19753651809947)). | Demander **`YooMarkeet` pour Messaging et Verify dans la même demande**. Présence de la France dans les 79 pays et expéditeur réel sans enregistrement : à confirmer par écrit. Texte et langue de l'OTP à confirmer. |
| Données — Messaging | Disponible en région IE1 ; Message Redaction masque le corps et/ou les 4 derniers chiffres dans la console, l'API et le support ; données non masquées accessibles 24 h, puis stockage restreint « for compliance ». | Durée de ce stockage restreint non publiée. Activer la rédaction (compatible avec l'option B : on lit statut, prix, segments et SID, pas le corps). IE1 implique des identifiants propres à la région : à confirmer. |
| Données — Verify | Verify SMS non listé en IE1 ([disponibilité régionale](https://www.twilio.com/docs/global-infrastructure/regional-product-and-feature-availability)) : traitement hors région UE. | Rétention et rédaction propres à Verify non trouvées. Garanties de transfert hors UE (DPA du 09/04/2026, clauses types) et liste des sous-traitants à confirmer. |
| Cadre commun | [Conditions](https://www.twilio.com/en-us/legal/tos) du 16/07/2026 et [DPA](https://www.twilio.com/en-us/legal/data-protection-addendum) du 09/04/2026 pour les deux produits. | Acceptation par l'entité titulaire ; consentement écrit du volontaire ; mention dans le registre des traitements. |

**11. Garde-fou de réservation du coût maximal** (proposition, non implémentée)

Principe : **aucune émission sans réservation préalable de son coût maximal**. La facture Twilio, éventuellement tardive, n'est jamais la base de l'arrêt ; elle sert seulement au rapprochement.

- **Unités :** `unit_exponent = 3` (millième d'USD), arrondi **au supérieur** ; le tarif 0,0798 est réservé à 80.
- **Coût maximal par opération** = (SMS 1 segment + frais `Failed` + frais Verify si applicable) × 1,5 de marge pour frais opérateur inconnus × 1,2 de TVA éventuelle :
  - `verification_start` (envoi ou relance) : (80 + 1 + 50) × 1,5 × 1,2 = **236** ; les 50 du succès Verify sont réservés à **chaque** envoi, par prudence ;
  - `delivery` (alerte) : (80 + 1) × 1,5 × 1,2 = **146** ;
  - `verification_check` : aucune nouvelle réservation, déjà couvert par l'enveloppe du challenge (comportement actuel).
- **Trois montants distincts (corrigé le 20/11/2026)** :

| Montant | Nature | Où il s'applique | Statut |
|---|---|---|---|
| **1 USD — seuil d'arrêt strict** | Limite technique de la séance, sur les montants **réservés** (majorés de la marge et de la TVA) | `global_limit_units = user_limit_units = number_limit_units = 1000` dans la période `approved` du pilote. Toute opération dont `réservé + engagé + coût maximal > 1000` est **refusée avant l'appel**, même si le scénario reste inachevé. | Proposé, non autorisé |
| **2 USD — plafond de dépense de l'essai** | Dépense réellement facturée, tout compris, que l'utilisateur accepterait au pire | Aucune règle de code : c'est la tolérance si la facture dépasse la réservation (frais au-delà de la marge, opération incertaine). Un dépassement de la réservation arrête le pilote (voir « Rapprochement ») ; un dépassement de 2 USD serait un incident à consigner. | Proposé, non autorisé |
| **≥ 20 USD (24 avec TVA) — avance prépayée** | Trésorerie exigée par Twilio pour ouvrir le compte payant, non dépensée | Solde Twilio, hors application ; minimum et remboursement à confirmer (section 13) | **Accord séparé requis** |

- **Conséquence sur le protocole :** l'ancien maximum à 1 090 unités dépasse le seuil strict et est abandonné. Nouveau maximum : **3 envois de code au total + 1 alerte = 3 × 236 + 146 = 854 unités**. Comme un 4ᵉ envoi (944) passerait encore sous 1 000 mais empêcherait l'alerte, la porte du pilote refuse aussi tout 4ᵉ `verification_start` sur la période (compteur sous verrou). Séquence type : envoi (236), relance éventuelle (472), alerte (618 ou 382), un second challenge au plus si le premier a expiré (854).
- **Ordre et atomicité** (déjà en place dans `SmsBudgetLedger.reserve!`) : verrou de la période puis des compartiments global, utilisateur et numéro. Refus si `réservé + engagé + coût maximal > limite`. Réservation créée avant tout appel réseau.
- **Pas de libération sur incertitude :** un délai, une erreur réseau ou une réponse ambiguë passe en `uncertain` et reste comptée. La libération exige une attestation sous MFA (existant).
- **Rapprochement (option B) :** lecture par l'API de `price` (valeur absolue, hors taxes), `price_unit` et `num_segments` pour l'alerte. Un segment supplémentaire ou un prix réel supérieur à la part hors taxes réservée déclenche une contradiction et **arrête le pilote**. Tant que le prix d'une alerte est encore vide, aucune nouvelle opération n'est autorisée. Pour Verify, le prix par SMS n'apparaît pas dans la ressource Verification : il n'est lisible que dans la console ou les relevés d'usage, possiblement en différé ; c'est pourquoi la borne Verify doit être documentée avant l'essai (ci-dessous). L'engagement conserve le montant réservé ; il n'est jamais réduit avant la facture.
- **Bornes côté Twilio** (complémentaires, non suffisantes seules) : recharge automatique désactivée ; autorisations géographiques limitées à la France pour Messaging et Verify ; alerte d'usage. Le solde prépayé ne fait pas office de plafond (avance ≥ 20 USD probable).

**Confirmation ou remplacement de la marge × 1,5**

1. **Avant l'essai — borne documentée :** la demande écrite (section 13) réclame le prix maximal par segment vers la France, frais opérateur compris, pour Messaging (Sender ID alphanumérique) et pour le canal SMS de Verify, ainsi que tout autre frais par message ou par vérification. Si Twilio répond par écrit, la réservation devient : `arrondi_supérieur((prix documenté + frais documentés) × 1,2 si TVA facturée)`, sans marge arbitraire. La source et la date sont inscrites dans `approval_reference` de la période.
2. **Sans réponse écrite :** la marge × 1,5 reste une **hypothèse** (couvre environ 0,04 USD de frais par SMS). Elle n'est utilisable que si l'utilisateur l'accepte explicitement dans l'autorisation de l'essai ; sinon l'essai attend la réponse.
3. **Pendant l'essai — contrôle empirique seulement :** le prix observé peut **arrêter** le pilote s'il dépasse la réservation ; il ne peut jamais **réduire** la marge. Seul un document Twilio peut la remplacer.
4. **TVA :** retirer le facteur 1,2 seulement si l'autoliquidation est confirmée (numéro de TVA intracommunautaire valide enregistré sur le compte).

**12. Plan du pilote mono-numéro avec coupe-circuit** (architecture proposée ; aucun code avant validation, transport réel ajouté en dernier)

| Brique | Proposition | Fichiers pressentis |
|---|---|---|
| Porte d'émission unique | Nouvel objet `SmsEmissionGate`, appelé sous verrou juste avant chaque appel au gateway. Il autorise soit le mode `test` hors réseau (existant), soit le pilote si **toutes** les conditions sont réunies : environnement autre que `production` ; variable `SMS_PILOT_ENABLED=1` dans le processus ; période `approved` en cours et non close ; empreinte HMAC du numéro égale à l'**unique** empreinte autorisée ; seuil strict de 1 000 unités respecté ; au plus 3 `verification_start` sur la période ; aucun prix d'alerte encore inconnu ou en contradiction. Production refusée jusqu'au bloc 15. | `app/services/sms_emission_gate.rb`, `twilio_sms_gateway.rb` (`ensure_offline!` remplacé par la porte) |
| Liste d'autorisation | Une seule empreinte HMAC (`SmsSecurity.digest`) stockée dans les credentials chiffrés locaux. Le numéro en clair n'apparaît ni dans le dépôt, ni dans le chat, ni dans les journaux ; il est saisi par le volontaire dans l'interface existante `/phone_contact`. | credentials (hors dépôt en clair) |
| Coupe-circuit | Trois interrupteurs indépendants, chacun suffisant : (1) retirer `SMS_PILOT_ENABLED` ; (2) clore la période (`ends_at` à maintenant), par une action administrateur sous MFA ou à son expiration automatique ; (3) révoquer la clé API Twilio. Arrêt automatique en cas de contradiction de rapprochement, de dépassement du seuil de 1 USD ou de numéro non autorisé. | `SmsEmissionGate`, période budgétaire existante |
| `sms_enabled` | Reste `false` dans `config/communications.yml` ; la porte crée une exception pour le seul pilote, sans activer les SMS pour les autres utilisateurs. | inchangé |
| Lecture des statuts (option B) | Service `SmsPilotStatusReader`, déclenché à la main par l'administrateur sous MFA : lecture du Message (`status`, `price`, `num_segments`) et de la Verification (`status`), mise à jour via `SmsDeliveryReconciliation` existant. Aucune route de callback activée. | `app/services/sms_pilot_status_reader.rb` |
| Transport réel (dernière étape) | Transport HTTPS fondé sur `twilio-ruby` 7.13.1 (déjà présent) : délais courts, **aucune relance automatique**, clé API restreinte, journaux filtrés ; injecté seulement si la porte l'autorise. | `twilio_sms_gateway.rb` |
| Rapport | Rapport expurgé : SID tronqués, statuts, prix, réservé/engagé ; ni numéro, ni OTP, ni corps. | ce plan |

**Ordre de livraison proposé :**
1. Porte et liste d'autorisation, avec transport factice.
2. Rapprochement des prix et seuil d'arrêt.
3. Lecture des statuts.
4. Revue et audits.
5. Seulement ensuite, transport réel, inactif tant que la variable et la période ne sont pas posées.

**Tests hors réseau associés :**
- refus si l'une des conditions de la porte manque ;
- refus de tout numéro autre que l'empreinte autorisée, **avant** réservation ;
- refus en `production` ;
- refus après clôture ou expiration de la période ;
- refus **avant l'appel** de toute opération qui porterait réservé + engagé au-delà de 1 000 unités, y compris quand le scénario reste inachevé ;
- refus du 4ᵉ envoi de code de la période, et alerte toujours possible après 3 envois (854 ≤ 1 000) ;
- refus d'une nouvelle opération tant que le prix de l'alerte précédente est inconnu ;
- une incertitude n'est pas libérée ;
- prix réel supérieur au montant réservé ou segment en plus : contradiction et arrêt ;
- aucune relance automatique du transport ;
- journaux sans numéro, OTP, corps ni secret ;
- `sms_enabled` inchangé pour les autres utilisateurs.

**13. Projet de demande écrite à Twilio** (préparé le 20/11/2026 ; **non envoyé**, à relire et envoyer par l'utilisateur s'il le souhaite)

Canal : formulaire commercial public ou adresse indiquée par Twilio. Un ticket au support exige un compte, non autorisé à ce stade. Les champs entre crochets sont à compléter par l'utilisateur ; ne joindre ni numéro de téléphone, ni identifiant, ni document d'identité à ce stade.

> **Subject:** Pre-sales questions — SMS (France) with Messaging and Verify, alphanumeric Sender ID, minimum top-up and EU data processing
>
> Hello,
>
> We are [legal entity name], operator of the YooMarkeet e-commerce platform in France. Before creating a paid account, we would like written answers to the following questions for a small one-recipient pilot (one OTP via Verify and one transactional SMS via Messaging, both to a French mobile number).
>
> **Billing**
> 1. What is the minimum initial payment required to upgrade to a paid account (minimum "custom amount")? Which currency and which Twilio entity would invoice a French company?
> 2. Is any unused prepaid balance refundable, at account closure or otherwise? Under which conditions?
> 3. Can auto-recharge be fully disabled, and is there any hard spending limit that blocks traffic (not only usage alerts)?
> 4. With a valid EU VAT number, is the reverse-charge mechanism applied (no VAT added)? Without it, is 20% French VAT added?
>
> **Pricing to France**
> 5. What is the maximum all-inclusive price per SMS segment to French mobile networks with an alphanumeric Sender ID, including any carrier or regulatory fees?
> 6. For Verify SMS to France: what is the SMS channel price per message, the fee per successful verification, and any other per-attempt fee? Are re-sends billed as separate SMS?
> 7. Where can the actual price of Verify SMS be read per message (API resource, usage records, console), and with what delay?
>
> **Sender ID — Messaging and Verify**
> 8. We would like to use the alphanumeric Sender ID "YooMarkeet" for both Messaging and Verify in France. Is it eligible, and can a single registration cover both products?
> 9. Your France guidelines page states "Pre-registration: Not Required", while your help article requires a signed Letter of Authorization. Which applies today? Who must sign it (legal representative of the sending entity?), which documents are required, and what is the usual processing time?
> 10. Before registration is approved, what happens to SMS sent to France with this Sender ID (blocked, or replaced by a generic or numeric sender)?
> 11. Without a custom Sender ID, which sender is displayed for Verify SMS in France?
> 12. Is the sender still rewritten for subscribers of NRJ Mobile or Truphone?
>
> **Data processing**
> 13. Verify SMS does not appear to be available in the IE1 region. In which countries are Verify data (phone number, OTP, logs) processed and stored, and which transfer safeguards (e.g. Standard Contractual Clauses in the DPA dated 9 April 2026) apply?
> 14. What is the retention period of Verify logs (phone numbers, codes, attempts), and can they be redacted or deleted on request after the pilot?
> 15. For Messaging with Message Redaction enabled, how long is the restricted "for compliance" copy retained?
> 16. Where is the current list of sub-processors for Messaging and Verify?
>
> Thank you for confirming these points in writing.
>
> Kind regards,
> [Name, role, legal entity, contact e-mail]

Les réponses seront reportées dans les sections 1, 3, 4, 10 et 11, en distinguant « confirmé par écrit Twilio » des autres sources. L'entité titulaire et le signataire seront validés ensuite par l'utilisateur.

**Décision du 20/11/2026 (13 h 41) :**
- Le protocole des sections 11 à 13 est validé **comme base de discussion uniquement**. Il n'autorise ni code, ni paiement, ni essai.
- La marge × 1,5 **n'est pas acceptée comme garantie de coût**. Le cas 2 de la section 11 (essai sans réponse écrite) est donc exclu : l'essai attend une borne documentée par Twilio.
- L'utilisateur envoie lui-même la demande de la section 13 via le formulaire commercial Twilio.
- En attente de la réponse écrite de Twilio sur : versement minimum et remboursement, tarifs maximaux, expéditeurs Messaging et Verify, traitement des données Verify hors UE.
- L'entité titulaire et le signataire seront validés après cette réponse.

**Statut :** en attente de la réponse écrite de Twilio ; zéro dépense autorisée ; aucun compte, crédit, appel API ni SMS réel. Bloc 12 ouvert, bloc 13 non commencé, checkout de production bloqué, aucune ressource Render.

### Pause du bloc 12 — décision de l'utilisateur du 20/11/2026 (13 h 47)

**Le bloc 12 est mis en pause, sans être clôturé.** Aucune vérification ci-dessous n'est considérée comme validée ; toutes restent **obligatoires et bloquantes avant la production**.

| Vérification | Nouveau moment | Conditions préalables |
|---|---|---|
| Essai réel Twilio (Verify + alerte, statuts suivis par API/console, option B) | **Recette de fin de projet** | Réponse écrite de Twilio (section 13 de la fiche) puis **autorisation distincte** de l'utilisateur sur avance, dépense, expéditeur, données, entité et signataire |
| Essai des callbacks Twilio réels signés | Bloc 15 (recette Render), inchangé | Ressources Render autorisées après validation du site |
| Recette d'écoute NVDA des parcours YooMarkeet | **Après intégration du design final** validé par le client | Maquettes validées et intégrées |
| Autres preuves Render du bloc 12 | Bloc 15, inchangé | Idem |

- Ces reports remplacent la mention « essai réel obligatoire au bloc 12 » : l'essai reste obligatoire, mais n'est plus attendu pour poursuivre le développement.
- **Exception à la règle « bloc 13 interdit avant clôture du bloc 12 »** : l'utilisateur autorise le **cadrage** du bloc 13 malgré la pause. Aucun code ni migration du bloc 13 avant validation explicite de son architecture.
- Twilio reste désactivé (`sms_enabled: false`, gateway limité aux tests hors réseau) : aucun compte, crédit, appel ni SMS réel. Aucun déploiement ; checkout de production bloqué.

### Dépendances validées depuis les blocs 8 et 10

- Critère obligatoire : notifications SMS de remise uniquement avec numéro vérifié, consentement et intégration du prestataire. Report approuvé le 16/11/2026 ; non implémenté au bloc 8.
- Critère obligatoire reporté du bloc 10 : tester sur de vrais messages qu'après départ volontaire ou exclusion l'ancien membre ne peut accéder ni aux anciens ni aux nouveaux messages du groupe, tout en conservant ses commandes personnelles ; vérifier aussi l'isolation des conversations des différents groupes et l'accès conservé aux autres groupes. Aucun socle de messagerie minimale n'est implémenté au bloc 10.
- Critère obligatoire issu de l'articulation validée du bloc 11 : intégrer les annonces consultables aux conversations réelles et aux préférences facultatives par catégorie/canal, sans promotion poussée automatiquement ni requalification en message indispensable. Les acheteurs sortis restent destinataires des notifications de service de leur commande.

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

### Cadrage d'architecture historique — version corrigée du 20/11/2026

Les limites d'autorisation initiales et les états de réalisation indiqués dans ce cadrage sont historiques ; les bilans ultérieurs et l'état courant du 26/11/2026 décrivent les autorisations et travaux intervenus ensuite.

Cadrage autorisé malgré la pause du bloc 12. Il s'appuie sur l'existant inspecté le 20/11/2026 :
- `shops.user_id` est unique, donc un seul responsable par boutique.
- Les comptes portent `users.seller` et `users.platform_admin`, avec un index unique sur ce dernier : un seul administrateur plateforme.
- `group_memberships` connaît les rôles `primary`, `deputy` et `member`.
- Les contrôleurs `Seller::*` résolvent la boutique par `Current.user.shop`, puis appellent `ActsAsTenant.with_tenant` sous `with_lock`.
- 21 policies testent `user.shop` ou `shop.user_id == user.id`.
- L'accès administrateur motivé dure 10 minutes et reste lié à la session MFA (`ModerationAccess`, `PlatformAdminAccessLog`).
- Les alertes de stock sont créées pour le seul responsable (`ServiceNotificationEvent.record_stock!`).
- `config/retention.yml` contient déjà les règles différées `invitations` (ligne 14 de la matrice, `deferred_to_block: 13`) et `collaborator_permission_history` (ligne 11, 36 mois). Le `deferred_to_block: 10` de cette dernière est obsolète : il sera corrigé à 13.
- Aucune diffusion Turbo Stream ni Action Cable n'existe aujourd'hui.
- Aucune matrice des droits n'existe en fichier séparé. La matrice ci-dessous deviendra la référence après validation.

#### Décisions validées par l'utilisateur le 20/11/2026 (13 h 53)
- Les principes ci-dessous sont validés : refus par défaut, isolation entre boutiques, révocation immédiate et séparation des rôles.
- Une même personne peut être responsable d'une boutique et collaboratrice d'une autre. **Ses droits ne se cumulent jamais entre les deux** : chaque requête est évaluée pour la seule boutique active, avec le rôle et les permissions qu'elle y détient.
- Les décisions sur les demandes de création ou de rattachement de groupe restent **réservées au responsable de la boutique**. Elles ne sont pas délégables, même à un collaborateur `staff`.
- Restent à valider : le schéma, la matrice, la délégation, la conservation, le périmètre plateforme et le détail de l'incrément 1. Aucune migration ni ligne de code n'est écrite avant cette validation.

#### 1. Principes non négociables (validés)
1. **Refus par défaut**
   - Tout accès vendeur passe par un objet unique `ShopAccess` : utilisateur, boutique, rôle `owner` ou `staff`, permissions.
   - Une permission absente vaut refus. Une route vendeur sans règle déclarée est elle aussi refusée (section 6).
2. **Isolation entre boutiques**
   - La boutique active est résolue côté serveur à chaque requête.
   - Toutes les lectures passent par `ActsAsTenant.with_tenant` et `policy_scope`.
   - Clés `shop_id` en `null: false` et clés étrangères composites `(id, shop_id)`.
   - Aucune union de droits entre boutiques (voir la décision ci-dessus).
3. **Révocation immédiate**
   - Aucune permission n'est mise en cache dans la session ou un cookie.
   - Les droits sont relus en base à chaque requête et, pour les écritures, sous verrou de l'adhésion.
   - Les jobs revérifient la permission au moment de l'envoi.
4. **Séparation des rôles, sans élévation**
   - Collaborateur, responsable, administrateur de groupe et administrateur plateforme sont des rôles distincts, sans héritage entre eux.
   - Un délégataire ne transmet jamais plus que son propre périmètre (section 3 bis).
5. **Traçabilité**
   - Chaque invitation, acceptation, attribution, retrait et révocation est journalisé : auteur, date, action et objet.
   - Le journal ne contient ni adresse IP, ni jeton, ni contenu consulté.

#### 2. Schéma proposé (à valider) — invitation temporaire distincte de l'adhésion durable

| Table | Nature | Colonnes principales | Contraintes, index et conservation |
|---|---|---|---|
| `shop_staff_invitations` | **Temporaire** : une invitation en attente, nominative, à usage unique | `shop_id`, `invited_by_id`, `recipient_email` (normalisé), `token_digest`, `permissions` (liste fermée figée à l'émission), `expires_at` (émission + 7 jours), `accepted_at`, `revoked_at` | Même modèle que `group_invitations` : `acts_as_tenant :shop`, `token_digest` unique, `(id, shop_id)` unique, index `(shop_id, created_at)` et `(shop_id, recipient_email, expires_at)`, `CHECK` excluant `accepted_at` et `revoked_at` à la fois. Une seule invitation en attente par boutique et par adresse. **Seul le condensé SHA-256 du jeton est stocké** ; le jeton clair n'existe que dans l'e-mail. Matrice, ligne 14 : invalide à 7 jours, puis **supprimée sous 30 jours** après l'expiration. Une invitation acceptée ou révoquée est supprimée sous la même échéance. |
| `shop_staff_memberships` | **Durable** : le lien entre un compte vérifié et une boutique, créé seulement à l'acceptation | `shop_id`, `user_id`, `status` (`active`/`revoked`), `accepted_at`, `revoked_at`, `revoked_by_id`, `lock_version` | `acts_as_tenant :shop` ; unique `(shop_id, user_id)` et `(id, shop_id)` ; index `(user_id, status)` ; `CHECK` de cohérence entre statut et dates. Le responsable ne peut pas être collaborateur de sa propre boutique (contrôle sous verrou et test). **Aucune colonne de jeton ni d'e-mail d'invitation.** Ré-inviter une personne révoquée réactive la même ligne après une nouvelle acceptation. |
| `shop_staff_permissions` | État courant des droits | `shop_id`, `shop_staff_membership_id`, `permission`, `granted_by_id`, `granted_at` | Une ligne par permission accordée ; **l'absence de ligne vaut refus**. Unique `(membership_id, permission)`, `CHECK` sur la liste fermée de la section 3, FK composite vers `(id, shop_id)`. Les lignes sont supprimées au retrait ou à la révocation : l'historique vit dans le journal. |
| `shop_staff_events` | **Historique des changements de droits** (matrice, ligne 11) | `shop_id`, `actor_id`, `subject_user_id` (null tant que l'invitation n'est pas acceptée), `shop_staff_membership_id` (nullable), `invitation_reference` (UUID aléatoire propre à l'invitation, sans lien avec le jeton), `action` (`invited`, `invitation_revoked`, `invitation_expired`, `accepted`, `granted`, `withdrawn`, `revoked`), `permission`, `occurred_at` | Ajout seul, jamais modifié. Index `(shop_id, occurred_at)` et `(invitation_reference)`. **Conservé 3 ans à compter de la date du changement, puis supprimé** (ligne 11). Visible par le responsable de la boutique et l'administrateur global, comme le prévoit la matrice. |

**Garder l'audit sans garder le jeton**
- Le journal référence l'invitation par `invitation_reference`, un UUID tiré au hasard. Ce n'est ni le jeton, ni son condensé, ni une empreinte de l'e-mail.
- À la suppression de l'invitation, au plus tard 30 jours après l'échéance, le journal conserve uniquement :
  - qui a invité, quand, et quelles permissions étaient proposées ;
  - le devenir de l'invitation : acceptée, révoquée ou expirée ;
  - après acceptation, le compte concerné (`subject_user_id`).
- Une invitation jamais acceptée ne laisse dans le journal aucune adresse e-mail ni aucun identifiant de compte. C'est le minimum de données qui permet encore de répondre à « qui a proposé quels droits, et quand ».
- L'événement `invitation_expired` est écrit par le job de purge. Il ne garde aucune donnée de l'invitation au-delà de sa référence.

**Mise en œuvre de la conservation**
- Activer dans `config/retention.yml` les deux règles déjà validées : `staff_invitations` (7 jours puis 30 jours) et `collaborator_permission_history` (36 mois).
- Les exécuter par `RetentionPurge` avec `RetentionPurgeLog`, sur le modèle de `group_invitations` : verrou par ligne et journal de purge sans contenu.
- Ces règles appliquent la matrice existante et n'introduisent aucune nouvelle durée.
- L'activation reste toutefois incluse dans la validation de l'incrément 2. Les tests portent uniquement sur des données de test à horloge figée ; aucune purge n'est lancée sur des données réelles.

Aucun champ `role`, `shop_id`, `user_id`, `status` ou `permission` n'est accepté depuis les strong parameters. Les permissions sont choisies dans une liste fermée et converties côté serveur.

#### 3. Matrice des permissions collaborateurs (refus par défaut)

| Permission (clé) | Autorise | N'autorise jamais |
|---|---|---|
| `catalog` | Produits, médias, prix, publication, réponses de modération produit ; import catalogue (bloc 14) | Stock ; offres envoyées aux groupes sans `group_offers` |
| `stock` | Stocks, mouvements, seuils ; **réception des alertes de stock faible ou épuisé** (report du bloc 6) | Modifier les prix ou les fiches |
| `orders` | Commandes particulières et de groupe : acceptation, refus, préparation, propositions de prix ou de remise, annulations | Règlements, documents |
| `deliveries` | Points de retrait, créneaux, livraisons groupées, bons de livraison | Commandes au-delà de la remise |
| `payments` | Suivi `pending`/`paid` et corrections motivées | Encaissement (inexistant en V1) |
| `messaging` | Conversations de la boutique (lecture, réponse) ; messages signés « Boutique — prénom du collaborateur » | Annonces groupées |
| `communications` | Annonces, actualités et envois ciblés de la boutique, avec aperçu et confirmation | Promotions sans consentement (règle inchangée) |
| `group_offers` | Offres hebdomadaires : préparation, aperçu, publication, clôture | **Décisions sur les demandes de groupe** (réservées au responsable) |
| `professional_customers` | Fiches professionnelles, adresses, contacts et accès des contacts (report du bloc 9) | Brouillons de facturation |
| `invoice_drafts` | Brouillons, versions et PDF (report du bloc 9) ; exige `professional_customers` | Émission fiscale (hors V1) |
| `exports` | Exports du bloc 14, **limités aux domaines où le collaborateur détient aussi la permission métier** | Exports d'autres boutiques ou de données non autorisées |
| `staff` | Inviter, modifier et révoquer des collaborateurs selon les règles de la section 3 bis | Voir la section 3 bis |

**Réservé au responsable, jamais délégable :**
- le profil et la fermeture de la boutique ;
- le transfert de responsabilité ;
- l'attribution ou le retrait de `staff` ;
- toute action sur un collaborateur qui détient `staff` ;
- les décisions sur les demandes de création ou de rattachement de groupe.

**Lecture minimale implicite :** le tableau de bord n'affiche que les blocs correspondant aux permissions détenues. Un collaborateur sans permission voit un espace vide, pas une erreur.

#### 3 bis. Délégation : ce que peut faire un collaborateur `staff` (« gestionnaire »)

On note `P(g)` les permissions du gestionnaire et `P(c)` celles du collaborateur visé. Un gestionnaire peut **inviter, modifier ou révoquer** un collaborateur `c` de la même boutique seulement si **toutes** les conditions suivantes sont réunies :
1. `c` n'est ni le responsable de la boutique, ni le gestionnaire lui-même.
2. `c` ne détient pas `staff`. **Seul le responsable intervient sur un autre gestionnaire.**
3. `P(c) ⊆ P(g)`, en excluant `staff`. Si `c` détient une seule permission hors du périmètre du gestionnaire, **seul le responsable peut le modifier ou le révoquer**, même pour lui retirer un droit.
4. Après la modification, `P(c)` reste incluse dans `P(g)` et ne contient pas `staff`. Le gestionnaire ne peut accorder ni `staff`, ni une permission qu'il ne détient pas.
5. Pour une invitation, les permissions proposées respectent la règle 4. L'invitation est figée à l'émission. Si le gestionnaire perd ensuite une permission, l'acceptation est refusée et doit être réémise.
6. La vérification a lieu **dans une transaction, sous verrou des deux adhésions**, prises dans l'ordre croissant des identifiants pour éviter les interblocages. Les permissions sont relues après la prise du verrou. Une révocation concurrente du gestionnaire l'emporte : son action est refusée.
7. Chaque refus renvoie une erreur 403 sans fuite d'information. Il ne révèle pas les permissions de `c` au-delà de ce que le gestionnaire voit déjà ; aucune action n'est journalisée comme réussie.

Visibilité : un gestionnaire voit la liste des collaborateurs de la boutique avec leurs permissions. Les actions qui lui sont interdites ne sont pas proposées, et le serveur refuse quand même toute tentative.

#### 4. Espaces

| Espace | Accès | Contenu | Garde-fous |
|---|---|---|---|
| **Vendeur** `/seller` | Responsable ou collaborateur actif | Tableau de bord par bloc de permission : commandes, livraisons, stocks, groupes (lecture), clients pro, brouillons, messages en attente ; page « Collaborateurs » pour le responsable ou `staff` ; demandes de groupe visibles et traitées par le responsable seul | Sélecteur de boutique quand l'utilisateur en a plusieurs. La boutique choisie est conservée en session et **revalidée à chaque requête** ; le changement de boutique vide le contexte (aucun cumul). Boutique fermée ou accès révoqué : retour à l'accueil vendeur. |
| **Groupe** `/groups/:id/admin` | `primary` ou `deputy` actifs du groupe | Membres, invitations, lieu et planning commun, demandes, conversation du groupe | Ni détail, ni montant, ni règlement des commandes des membres. Aucun droit vendeur ou plateforme. Un collaborateur d'une boutique n'obtient rien sur ses groupes par ce rôle. |
| **Plateforme** `/admin` | Administrateur plateforme unique, session MFA | Voir la section 4 bis | Données détaillées et conversations accessibles seulement après motif et journal (`ModerationAccess` étendu). Actions sensibles motivées et auditées. Aucun export général. **Aucune gestion des collaborateurs d'une boutique.** |

#### 4 bis. Plateforme : périmètre V1 rapproché du cahier des charges administrateur

Sources :
- le cahier administrateur (§1 à §3 et §6) ;
- les décisions du bloc 0 : administrateur unique, collaborateurs invités par le responsable, frais fixés par la boutique, publication sans validation préalable, import par nom exact de catégorie, sans création automatique.

Tous les besoins du §3 sont repris. Ceux dont le cahier ne précise pas les règles sont marqués **à confirmer**, sans comportement inventé.

| Besoin du cahier (§3) | Existant | Périmètre V1 proposé | À confirmer |
|---|---|---|---|
| Tableau de bord (§2) | Files de demandes, modération, rapprochements, communications | V1 livrée en lecture seule : demandes vendeur à examiner ou en attente d'informations, boutiques ouvertes ou fermées, comptes actifs/suspendus/fermés, signalements produit et message ouverts, examens de modération à traiter ou en attente d'informations, liens vers les files existantes | Conversations non lues/en attente et alertes de commandes exclues faute de définition métier validée ; rapprochement des envois sans compteur |
| Comptes : consulter, créer, modifier, suspendre, désactiver | `moderation_suspended_at`, `account_closed_at`, fermeture ordinaire | Consulter avec motif ; suspendre et réactiver avec motif, notification et historique (existant étendu) ; désactiver par le parcours de fermeture existant, en appliquant ses règles de conservation | **Création** d'un compte par l'administrateur, et ce que peut **modifier** l'administrateur (nom, e-mail ?). Proposition : la création envoie un lien personnel de 24 h, sans mot de passe défini par l'administrateur ; e-mail modifié uniquement par la récupération assistée déjà validée. |
| Attribuer ou modifier un profil | Profil vendeur par demande acceptée ; administrateur unique (index) ; collaborateur par le responsable ; administrateur de groupe par invitation | Profil vendeur : attribué par l'acceptation de la demande (existant) ; retrait par suspension ou fermeture de la boutique, avec motif. Aucune attribution manuelle de `platform_admin`, de collaborateur ou d'administrateur de groupe : ces droits suivent leurs parcours validés au bloc 0. | Autres profils attribuables manuellement : aucun n'est prévu à ce jour. |
| Boutiques : consulter et gérer | `shops.closed_at`, demandes vendeur, pièces configurables | Consulter avec motif ; fermer ou suspendre une boutique avec motif, notification au responsable et historique ; demandes et pièces (existant) | La suspension temporaire d'une boutique (distincte de la fermeture) est-elle voulue ? Aucune colonne n'est ajoutée avant cette réponse. |
| **Catégories** : consulter et gérer | **Aucune table** : `products.category` est une chaîne libre (200 caractères), utilisée par le filtre public (`Catalog::CategoriesController`, valeurs distinctes de toutes les boutiques). Le bloc 14 exige le nom exact d'une catégorie existante, sans création automatique. | Référentiel **global de la plateforme** `product_categories` : `name` unique sans tenir compte de la casse, `archived_at`. Pas de `shop_id` : c'est une donnée plateforme, comme les comptes. L'administrateur crée, renomme et archive. **Une catégorie utilisée ne peut pas être supprimée**, seulement archivée : elle n'est plus proposée pour de nouvelles fiches, mais les fiches existantes la conservent et restent filtrables. Le vendeur choisit dans la liste et ne crée pas de catégorie. Le filtre public et l'import du bloc 14 s'appuient sur ce référentiel. | Sous-catégories (non prévues par les cahiers, donc hors V1 sauf demande) ; possibilité pour un vendeur de **demander** une nouvelle catégorie ; fusion de catégories. |
| Traitement des catégories déjà utilisées | Chaînes libres saisies par chaque boutique | 1. **Inventaire en lecture seule** : valeurs distinctes, nombre de fiches et boutiques concernées, avec rapport à l'administrateur, sans modification. 2. **Rapprochement validé par l'administrateur** : chaque valeur est rattachée à une catégorie du référentiel, créée à partir de cette valeur ou choisie parmi les existantes. Aucun regroupement automatique, y compris sur la casse ou les accents. 3. **Bascule** : ajout de `products.product_category_id` (nullable, indexé, avec clé étrangère) renseigné en transaction. **La colonne texte `category` est conservée intacte** : aucune perte. 4. Une fiche dont la valeur n'est pas rattachée reste visible avec sa valeur d'origine, est signalée au vendeur comme « catégorie à rattacher » et ne bloque pas la vente. 5. Suppression éventuelle de la colonne texte seulement quand tout est rattaché, après validation séparée. | Validation de la liste initiale par le client. |
| Produits et contenus publiés | Modération des fiches (masquer ou suspendre avec motif, révision) ; actualités de boutique | Existant conservé ; modération des actualités de boutique selon les mêmes règles (motif, notification, historique) | — |
| Commandes « selon les règles de la plateforme » | Accès motivé aux données | Consultation en lecture seule avec motif et journal ; **aucune modification des modalités commerciales** par l'administrateur en V1 | Interventions éventuelles de l'administrateur sur une commande (annulation pour litige ?) : aucune règle validée à ce jour. |
| Points de retrait, zones de livraison et paramètres associés | `fulfillment_points` par boutique (`pickup`/`delivery`, frais, consignes, `active`) ; frais fixés par la boutique (bloc 0) | Consulter tous les points avec motif ; **désactiver** un point avec motif, notification et historique, sans modifier les frais ni les consignes de la boutique | **Sens de « zone de livraison »** : point `delivery` existant ou périmètre géographique (aucune table aujourd'hui) ? Paramètres attendus à ce niveau. |
| Informations générales et contenus du site | Aucune page de contenu éditable | Pages de contenu en liste fermée (à fournir), éditées par l'administrateur avec historique des versions ; textes juridiques soumis au contrôle de fin de projet | Liste des pages et des informations générales (coordonnées, présentation, mentions) ; maquettes. |
| Paramètres de la plateforme | Durées de conservation et canaux dans `config/*.yml` (paramètres centraux de la matrice) ; pièces exigées configurables (`seller_document_requirements`) | Pièces exigées (existant). Durées et canaux **restent en configuration versionnée**, non modifiables depuis l'interface, pour préserver la traçabilité. | **Liste exacte des paramètres attendus par le client** : aucun réglage n'est créé avant cette liste. |
| Indicateurs d'activité | — | Compteurs du tableau de bord, sans données personnelles | Indicateurs supplémentaires souhaités |
| Messagerie et envois groupés (§5) | Livrés au bloc 12 | Inchangés | — |

#### 5. Résolution d'accès et révocation
- **Concern `SellerContext`**
  - Résout `Current.shop_access` à chaque requête : `owner` si `shops.user_id` correspond, sinon adhésion `active`.
  - Remplace `Current.user.shop` dans les contrôleurs `Seller::*`, toujours sous `with_lock` et `with_tenant`.
- **Policies**
  - Elles interrogent `ShopAccess#allows?(:permission)`.
  - Les scopes filtrent sur le `shop_id` de l'accès courant uniquement.
- **Révocation**
  - Transaction qui verrouille l'adhésion, passe le statut à `revoked`, supprime les permissions et écrit l'événement.
  - Aucune session n'est supprimée, car le compte reste personnel, mais la requête suivante est refusée.
  - Un formulaire ouvert avant la révocation est refusé à la soumission.
- **Alertes et notifications** : les destinataires sont calculés au moment de la livraison (responsable et collaborateurs `stock` actifs).
- **Invitation**
  - Envoi par e-mail, avec un jeton haché à usage unique, valable 7 jours.
  - L'acceptation exige un compte personnel dont l'e-mail est vérifié et identique à l'adresse invitée. Ajouter `accept_invitation` à `may_perform?` (action déjà existante).
  - L'acceptation est refusée si l'invitation a expiré ou a été révoquée, si la boutique est fermée, si l'émetteur n'est plus habilité à accorder les permissions proposées ou si la personne est responsable de cette boutique.
- **Diffusion** : toute future diffusion Turbo Stream devra réautoriser l'abonnement et couper les connexions à la révocation. Il n'en existe aucune aujourd'hui.

#### 6. Tests prévus

| Critère | Tests |
|---|---|
| **Couverture des routes : registre explicite** | Un registre unique `AccessRegistry` associe **chaque** `contrôleur#action` de l'application à une règle : `public`, `account`, `seller: <permission>`, `seller_owner_only`, `group_admin` ou `platform_admin`. Le test parcourt `Rails.application.routes.routes`, en excluant seulement les routes internes de Rails : Active Storage, health check et routes du moteur Turbo. **Il échoue si une route n'a pas d'entrée, même si elle renvoie déjà 403**, ou si le registre contient une entrée sans route. Ainsi, une nouvelle route ne peut pas « passer » grâce au refus par défaut : elle reste rouge tant que quelqu'un n'a pas décidé explicitement sa règle. À l'exécution, `SellerContext` consulte le même registre et refuse toute action non répertoriée, mais **le test ne s'appuie pas sur ce refus** : il compare la liste des routes au registre. |
| Refus par défaut (bloc 13) | Pour chaque route `seller:*`, un collaborateur sans permission reçoit 403 ou une redirection, sans aucune écriture (comptage des lignes avant et après) |
| Chaque permission isolée | Pour chaque permission, seules ses actions passent ; toutes les autres restent refusées (tests générés à partir du registre) |
| **Délégation (section 3 bis)** | Refus pour un gestionnaire qui : modifie ou révoque un **autre gestionnaire** ; modifie ou révoque un collaborateur détenant **une permission qu'il n'a pas**, y compris pour la retirer ; accorde `staff` ; accorde une permission qu'il ne détient pas ; se modifie ou se révoque lui-même ; agit sur le responsable ; invite avec des permissions hors de son périmètre ; voit son invitation acceptée après avoir perdu la permission proposée ; agit sur un collaborateur d'une autre boutique (404). Concurrence : gestionnaire révoqué pendant son action, refusée après verrou. Succès de contrôle : le gestionnaire modifie un collaborateur sans `staff` dont les droits sont inclus dans les siens ; le responsable peut tout faire, y compris sur un gestionnaire. |
| Demandes de groupe | Un collaborateur, même `staff` avec toutes les permissions, est refusé sur l'acceptation et le refus des demandes ; le responsable est autorisé |
| Double rôle sans cumul | Responsable de A et collaborateur `catalog` de B : sur B, refus des commandes, des collaborateurs et des demandes de groupe ; sur A, droits complets ; requête vers B avec la boutique A en session et inversement ; boutique en session falsifiée vers une boutique sans adhésion → refus |
| Isolation entre boutiques | Un collaborateur de A sur les identifiants de B (produits, commandes, fiches, brouillons, PDF, conversations) reçoit 404 |
| Révocation immédiate | Requête suivante refusée ; formulaire ouvert puis soumis après révocation, refusé ; job d'alerte programmé avant la révocation, sans envoi ; concurrence entre révocation et écriture sous verrou |
| **Conservation** | Horloge figée : invitation acceptable à J+7 moins 1 seconde, refusée à J+7 ; supprimée par `RetentionPurge` au plus tard à expiration + 30 jours, avec `RetentionPurgeLog` sans contenu ; aucune colonne de jeton ni d'e-mail dans `shop_staff_memberships` ni dans `shop_staff_events` ; après suppression, le journal garde l'action, l'auteur, la date, les permissions et `invitation_reference` ; événement supprimé à 3 ans + 1 jour et conservé à 3 ans moins 1 jour ; deuxième exécution sans effet (idempotence) |
| Absence d'élévation | Un collaborateur, même `staff`, est refusé sur `/admin` et sur l'administration de groupe |
| Journal | Chaque invitation, attribution, retrait et révocation crée un événement sans IP ; journal en lecture seule ; visible par le responsable et l'administrateur global, refusé aux collaborateurs non `staff` |
| **Report du bloc 6** | Alerte de stock faible ou épuisé reçue par le responsable et les seuls collaborateurs `stock` actifs de la boutique ; refus après révocation ; aucune alerte vers une autre boutique |
| **Report du bloc 9** | Fiches pro, contacts, accès des contacts, brouillons, versions et PDF : refus par défaut, `professional_customers` et `invoice_drafts` séparés, isolation, révocation immédiate |
| **Reports des blocs 11 et 12** | Conversation de boutique accessible avec `messaging` seulement ; message signé par le collaborateur ; refus après révocation pour les anciens et nouveaux messages ; aucun accès aux conversations de groupe par le rôle collaborateur ; offres hebdomadaires avec `group_offers` uniquement |
| Catégories | Inventaire sans écriture ; rapprochement sans perte de la valeur texte ; catégorie utilisée impossible à supprimer ; catégorie archivée absente des choix mais conservée sur les fiches ; vendeur incapable de créer une catégorie ; accès administrateur avec MFA seulement |
| Espace groupe | `primary` et `deputy` voient le planning et les membres, jamais les montants, détails ou règlements ; un ancien administrateur sorti perd l'accès |
| Espace plateforme | MFA exigée, motif obligatoire, journal d'accès ; refus pour tout autre rôle |
| Données sensibles | Pas d'e-mail ni de téléphone complet hors besoin ; aucun secret ni paiement en clair |
| Mobile | Tests système à 375 px et 1 280 px par rôle, clavier compris, avec la sonde du bloc 12 réutilisée |

#### 7. Incréments proposés (chacun validé avant le suivant)

**Incrément 1 — socle d'accès, sans changement visible** (détail ; aucune migration écrite avant validation)
1. **Migrations proposées**, réversibles :
   - création de `shop_staff_memberships`, `shop_staff_permissions` et `shop_staff_events` (section 2) ;
   - `shop_staff_invitations` reste dans l'incrément 2, avec son parcours.
2. **Modèles** :
   - `ShopStaffMembership`, `ShopStaffPermission` et `ShopStaffEvent` (en ajout seul) ;
   - `acts_as_tenant :shop` et constante `ShopStaffPermission::KEYS`, liste fermée des 12 clés ;
   - dépendance `invoice_drafts` → `professional_customers` validée dans le modèle.
3. **`ShopAccess`** (objet valeur immuable, construit par requête) :
   - `ShopAccess.for(user:, shop:)` renvoie `owner` si `shop.user_id == user.id`, sinon `staff` si une adhésion `active` existe, sinon `nil` ;
   - `allows?(permission)`, `owner?`, `can_manage_staff_member?(membership)` (section 3 bis) ;
   - aucune union entre boutiques.
4. **`SellerContext`** (concern) :
   - remplace `with_shop` dans les contrôleurs `Seller::*` ;
   - résout la boutique, que l'utilisateur ait une boutique propre ou une seule adhésion ;
   - le sélecteur de boutique arrive à l'incrément 4 ;
   - garde `with_lock`, `authorize` et `ActsAsTenant.with_tenant` ; consulte `AccessRegistry` ; expose `Current.shop_access`.
5. **`AccessRegistry`** :
   - registre des 275 routes applicatives actuelles, dont les 72 du namespace `seller` ;
   - à cet incrément, toutes les routes vendeur sont classées `seller_owner_only`, sauf celles que la matrice associe déjà à une permission. Le comportement reste identique pour le responsable, et aucun collaborateur n'existe encore.
6. **Policies** : `ApplicationPolicy` reçoit `shop_access` par `pundit_user` (contexte `Current.user` + `Current.shop_access`). Les 21 policies ne sont pas encore basculées : elles le seront domaine par domaine à l'incrément 3.
7. **Tests de l'incrément** :
   - couverture des routes (route sans entrée ou entrée sans route → échec) ;
   - `ShopAccess` : responsable, collaborateur actif, révoqué, autre boutique, double rôle sans cumul, règles de délégation en test unitaire ;
   - contraintes de base de données (`CHECK`, unicités, FK composites) ;
   - non-régression : toute la suite Rails et les tests navigateur existants doivent rester verts sans modification.
8. **Hors incrément** : aucune interface, aucun e-mail, aucune activation de purge, aucune donnée réelle.

**Incréments suivants**

2. Invitations (`shop_staff_invitations`), acceptation, attribution, délégation, révocation, journal, et activation des deux règles de conservation existantes.
3. Bascule des policies par domaine :
   - catalogue et stock, avec les alertes du bloc 6 ;
   - commandes, livraisons et règlements ;
   - clients pro et brouillons (bloc 9) ;
   - messagerie, communications et offres (blocs 11 et 12) ;
   - demandes de groupe verrouillées sur `seller_owner_only`.
4. Tableaux de bord vendeur (avec sélecteur), groupe et plateforme. Interfaces provisoires jusqu'aux maquettes.
5. Référentiel des catégories : inventaire, rapprochement validé, bascule sans perte ; puis éléments plateforme confirmés par le client (section 4 bis).
6. Bilan : suite Rails, tests navigateur, `bin/rubocop -a`, `bin/brakeman`, `bin/bundler-audit`, Importmap Audit, Zeitwerk.

**Validation du 20/11/2026 à 13 h 59 :**
- validés : schéma de l'incrément 1, matrice de la section 3 **comme cible**, règles de délégation de la section 3 bis ;
- autorisé : **incrément 1 uniquement**, sans changement visible. Toutes les routes vendeur restent réservées au responsable, même si leur permission future figure déjà dans le registre ; les règles d'accès existantes restent en place ;
- conservation : `MATRICE_CONSERVATION.md` reste la référence ; l'activation des règles de purge attend la validation de l'incrément 2 ;
- catégories : le référentiel est retenu **comme principe**, sans regroupement automatique ni retrait des produits existants ; les autres décisions plateforme (section 4 bis) restent ouvertes ;
- migrations sur la base de **test uniquement**.

**Validation du 20/11/2026 à 14 h 22 :** incrément 1 validé sur la base du bilan de la section 8 ; **incrément 2 uniquement** autorisé (invitations nominatives, acceptation, attribution et retrait des droits, révocation, délégation, journal). Aucune route métier vendeur n'est ouverte aux collaborateurs ; seules les actions d'invitation et de gestion deviennent accessibles, selon la section 3 bis. Conservation (expiration à 7 jours, suppression des invitations sous 30 jours, historique 3 ans) implémentée et vérifiée sur la base de test uniquement ; aucune purge sur données réelles ni aucun e-mail réel.

**Validation du 20/11/2026 à 14 h 48 :**
- incrément 2 validé sur la base du bilan de la section 9 ;
- la durée de conservation des **adhésions révoquées** reste à arbitrer : leur conservation sans limite **n'est pas validée**, et aucune purge n'est ajoutée sans accord ;
- autorisé : **volet catalogue et stocks de l'incrément 3 uniquement**. Les deux permissions sont testées séparément, avec refus par défaut, isolation entre boutiques et révocation immédiate. Les alertes de stock faible ou épuisé ne vont qu'au responsable et aux collaborateurs actifs autorisés, et une alerte déjà programmée ne part pas si le droit a été retiré avant l'envoi. Les autres domaines restent fermés aux collaborateurs ;
- aucun envoi réel, aucune migration hors base de test, aucun commit ni push.

**Décisions encore attendues :**
- accord pour le domaine suivant de l'incrément 3 après le volet clients professionnels et brouillons (section 12) ;
- conservation des **adhésions révoquées** : la matrice ne fixe aucune durée (seul l'historique des droits a 3 ans). Elles restent en base faute de règle, **sans que cela vaille décision** (voir section 9) ;
- permissions futures marquées `undecided` dans le registre : `shops#show`, `seller/shop_media` (média de produit ou profil de boutique), `groups#new`/`create` et actions d'administration de groupe ; les événements de commande sont désormais décidés action par action (section 11) ;
- périmètre plateforme de la section 4 bis et ses points « à confirmer ».

#### 8. Bilan de l'incrément 1 — réalisé le 20/11/2026, en attente d'accord avant l'incrément 2

**Livré (aucune interface, aucun e-mail, aucune donnée réelle, aucune purge activée) :**
- migration `db/migrate/20261120130000_create_shop_staff_access.rb`, exécutée **uniquement** sur la base de test. La base de développement n'est pas migrée (une migration reste en attente) ; `db/schema.rb` ne reçoit que les 3 tables et leurs clés étrangères ;
  - `shop_staff_memberships` : unicité `(shop_id, user_id)`, `CHECK` statut/dates de révocation, `lock_version` ;
  - `shop_staff_permissions` : liste fermée des 12 clés en `CHECK`, unicité par adhésion, clé étrangère composite `(membership, shop)` qui interdit une permission rattachée à l'adhésion d'une autre boutique ;
  - `shop_staff_events` : journal en ajout seul, `invitation_reference` UUID sans lien avec un jeton, aucune adresse e-mail ni IP ;
- modèles `ShopStaffMembership`, `ShopStaffPermission` (prérequis `invoice_drafts` → `professional_customers`), `ShopStaffEvent` (lecture seule une fois enregistré) ;
- `ShopAccess` : objet figé, recalculé à chaque requête, jamais mis en session. Responsable = toutes les clés de **sa** boutique ; collaborateur = clés de son adhésion active ; boutique fermée → aucun accès collaborateur ; aucune union entre boutiques. `may_change_staff?` et `may_invite?` appliquent la section 3 bis (testées en unitaire, sans interface) ;
- `AccessRegistry` + `config/access_registry.yml` : **278 routes**, clé = **méthode HTTP + motif de chemin** (`PATCH` et `PUT` distincts, `HEAD` traité comme `GET`), cible `contrôleur#action`, règle, permission future. Répartition : 84 `seller_owner_only` (72 du namespace `seller` + profil/fermeture de boutique, création de groupe, livraisons groupées), 79 `account`, 45 `platform_admin`, 33 `shared`, 24 `authentication`, 11 `public`, 1 `webhook` (route Twilio de test uniquement), 1 `internal` (`/cable`). Seules les demandes de groupe et le profil/la fermeture de boutique portent `owner` ;
- `SellerContext` (concern) via `Seller::BaseController`, hérité par les 23 contrôleurs `Seller::*` (seule la superclasse change). À chaque requête : refus 403 si la route n'a pas d'entrée, si l'entrée cible une autre action ou n'est pas `seller_owner_only` ; puis `Current.shop_access` ; puis 404 si l'accès n'est pas celui du responsable (même réponse qu'aujourd'hui pour un non-responsable).

**Écarts assumés par rapport au détail initial (pour ne rien changer de visible) :**
- `SellerContext` **s'ajoute** aux `with_shop`, `with_lock`, `authorize` et `ActsAsTenant.with_tenant` existants au lieu de les remplacer ; le remplacement viendra domaine par domaine à l'incrément 3 ;
- `pundit_user` reste `Current.user` : le passage de `shop_access` aux policies est reporté à l'incrément 3 ;
- les routes hors namespace `seller` classées `seller_owner_only` restent protégées par leurs règles actuelles (non modifiées) ; le registre documente leur décision.

**Tests ajoutés (22) :**
- `test/models/shop_access_test.rb` (10) : responsable, collaborateur actif puis révoqué, autre boutique, boutique fermée, double rôle sans cumul, résolution ambiguë, délégation (autre gestionnaire, droits plus larges même pour un retrait, `staff`, permission non détenue, soi-même, prérequis, invitation hors périmètre, autre boutique), contraintes SQL (statut, permission inconnue, doublon, FK composite inter-boutiques, journal incohérent) et journal non modifiable ;
- `test/integration/access_registry_test.rb` (6) : toute route a une décision, aucune entrée orpheline ni redirigée ; une **nouvelle route vers une action déjà connue** (`GET /seller/products/export` → `products#index`, `POST …/quick_update` → `products#update`) est signalée ; un couple méthode + chemin connu pointant vers une autre action est signalé ; tous les contrôleurs `Seller::*` héritent du contexte ;
- `test/integration/seller_context_test.rb` (6) : le responsable garde ses pages ; un collaborateur actif détenant **les 12 permissions** reçoit 404 sur **les 72 routes vendeur** (toutes méthodes) sans aucune écriture en base ; il n'obtient ni l'édition ni la fermeture de la boutique ni la création de groupe ; la révocation s'applique à la requête suivante ; panier et groupes restent accessibles et les contrôleurs hors vendeur n'incluent pas le contexte ; une route vendeur non enregistrée (ou redirigée) est refusée en 403 même au responsable, alors que l'action existe.

**Résultats :** tests ciblés 22/22 ; suite Rails **704 tests, 5 740 assertions, 0 échec** ; tests navigateur **22 tests, 436 assertions, 0 échec** ; `bin/rubocop` 598 fichiers sans infraction ; `bin/brakeman` 0 alerte ; `bin/bundler-audit` et Importmap Audit sans vulnérabilité ; `zeitwerk:check` OK.

**Toujours en vigueur :** bloc 12 en pause et non clôturé ; Twilio désactivé (aucun compte, crédit, appel ni SMS réel) ; recette NVDA après le design final ; aucun déploiement ni ressource Render ; checkout de production bloqué. **Incrément 2 : autorisé le 20/11/2026 à 14 h 22, voir section 9.**

#### 9. Bilan de l'incrément 2 — réalisé le 20/11/2026, validé le 20/11/2026 à 14 h 48

**Livré (interfaces provisoires, aucun e-mail réel, aucune purge sur données réelles) :**
- migration `db/migrate/20261120143000_create_shop_staff_invitations.rb`, exécutée **uniquement** sur la base de test (la base de développement a désormais 2 migrations en attente) ; `db/schema.rb` ne reçoit que ces changements :
  - `shop_staff_invitations` : adresse du destinataire normalisée (≤ 254), **condensé SHA-256 du jeton seulement**, permissions proposées (liste fermée en `CHECK`), `invitation_reference` UUID aléatoire, `expires_at`, `accepted_at`/`revoked_at` exclusifs (`CHECK`), `expires_at > created_at` ; index sur la boutique, l'expiration et le couple (boutique, destinataire, expiration) ;
  - `shop_staff_events.actor_id` devient facultatif **uniquement** pour l'action `invitation_expired` (`CHECK`) ;
- modèle `ShopStaffInvitation` : transitions limitées à « acceptée » ou « révoquée », aucune autre colonne modifiable ;
- service `ShopStaffWorkflow` : `invite!`, `accept!`, `update_permissions!`, `revoke!`, `revoke_invitation!`, `revoke_for_closed_account!`. Chaque opération verrouille dans l'ordre le compte de l'acteur, la boutique, puis les adhésions concernées par identifiant croissant, et **recalcule les droits après verrouillage**. La session courante doit appartenir à l'acteur et le compte doit être vérifié (`:manage_staff` ajouté aux actions soumises à vérification) ;
- acceptation : jeton inconnu, invitation acceptée, révoquée ou expirée (`expires_at` ≤ maintenant), boutique fermée, adresse différente du compte vérifié, responsable lui-même, adhésion déjà active → refus. L'émetteur doit être **encore actif et encore autorisé à déléguer exactement ces permissions** au moment de l'acceptation. Une adhésion révoquée est réactivée sur la même ligne ;
- délégation (section 3 bis) appliquée côté serveur : un gestionnaire n'invite et ne modifie que dans son périmètre hors `staff` ; il ne touche ni à un autre gestionnaire, ni à un collaborateur ayant un droit hors de son périmètre, ni à lui-même, ni aux invitations hors de son périmètre ; une clé inconnue est refusée, jamais ignorée ;
- révocation : retrait de toutes les permissions et statut `revoked` dans la même transaction ; effet dès la requête suivante. La clôture d'un compte révoque ses adhésions (`AccountClosure`) ;
- journal `shop_staff_events` : `invited` (une ligne par permission proposée), `invitation_revoked`, `invitation_expired`, `accepted`, `granted`, `withdrawn`, `revoked` ; référence d'invitation sans lien avec le jeton, aucune adresse invitée ;
- e-mail `ShopStaffMailer#invitation` en texte brut, envoyé **hors transaction et sans tâche** (`deliver_now`) : le jeton n'existe qu'en mémoire et dans le message ; si l'envoi échoue, l'invitation est révoquée et journalisée. Charge utile de l'e-mail filtrée dans les journaux, `filter_redirect` étendu à `/staff-invitations`, page d'acceptation en `Cache-Control: no-store` et `Referrer-Policy: no-referrer`, limitation de débit sur l'envoi (20/h) et l'acceptation (10/15 min) ;
- routes et registre (**288 routes**) : nouvelle règle `seller_permission` (champ `permission`), appliquée par `SellerContext`. Seules 7 routes l'utilisent, toutes avec `permission: staff` : `seller/staff_members` (`index`, `edit`, `PATCH`/`PUT update`, `destroy`) et `seller/staff_invitations` (`create`, `destroy`). Le journal `GET /seller/staff_events` reste `seller_owner_only` (`owner`, ligne 11 de la matrice). Les 2 routes d'acceptation (`GET /staff-invitations`, `POST /staff-invitations/accept`) sont `account`. Les **73 autres routes vendeur restent réservées au responsable** ;
- policies `ShopStaffMembershipPolicy`, `ShopStaffInvitationPolicy`, `ShopStaffEventPolicy` ; refus de délégation → 403 ; enregistrement d'une autre boutique → 404 ; refus d'acceptation → message générique sans détail ;
- vues provisoires (mobile d'abord) : liste des collaborateurs et invitations en attente (paginées), formulaire d'invitation, modification des droits, historique (responsable seul), page d'acceptation ; lien « Collaborateurs » sur la page de la boutique du responsable ; libellés dans `config/locales/shop_staff.fr.yml` ;
- conservation (`config/retention.yml`, `RetentionPurge`), **vérifiée sur la base de test uniquement** :
  - `shop_staff_invitations` (ligne 14) : inutilisable à J+7 exactement, supprimée 30 jours après l'expiration, quel que soit son sort ; une invitation jamais utilisée laisse un événement `invitation_expired` daté de son expiration, sans acteur ni jeton ;
  - `collaborator_permission_history` (ligne 11) : événements supprimés 3 ans après leur date ; suppression SQL, le journal n'étant jamais modifié ;
  - la catégorie générique `invitations` passe à `handled_elsewhere` (groupes et collaborateurs).

**Tests ajoutés (24) :**
- `test/services/shop_staff_workflow_test.rb` (13) : condensé seul et aucune tâche en file ; acceptation unique avec permissions et émetteur tracés ; autre compte et compte non vérifié refusés ; acceptée à J+7 − 1 s, refusée à J+7 ; invitation révoquée ; émetteur ayant perdu la permission puis révoqué ; responsable, membre actif, doublon, clé inconnue, boutique fermée ; délégation complète (autre gestionnaire, droits plus larges, ajout hors périmètre, soi-même, invitation du responsable) ; révocation et réactivation ; isolation entre boutiques ; session d'un autre compte ; échec d'envoi ; clôture de compte ;
- `test/integration/shop_staff_invitations_test.rb` (7) : parcours HTTP complet, **jeton absent du journal Rails** (capture vérifiée non vide, paramètres `[FILTERED]`) ; page d'invitation refusée à un autre compte ; gestionnaire : pages collaborateurs accessibles, routes métier et historique en 404, refus de délégation en 403 ; collaborateur sans `staff` : 404 ; révocation effective à la requête suivante ; enregistrements d'une autre boutique en 404 sans effet ; historique lisible par le responsable ;
- `test/services/shop_staff_concurrency_test.rb` (2, vraies transactions parallèles) : acceptation contre révocation de l'invitation (5 tours, jamais les deux) ; acceptation contre révocation de l'émetteur (jamais de droit accordé par un émetteur déjà révoqué) ;
- `test/jobs/retention_purge_job_test.rb` (+2) : invitations à expiration + 30 jours (idempotence et `RetentionPurgeLog`) ; historique supprimé à 3 ans, conservé à 3 ans − 1 s ;
- tests de l'incrément 1 adaptés : un collaborateur détenant les 12 permissions reçoit toujours 404 sur **toutes les routes métier vendeur** ; seules `seller/staff_members` et `seller/staff_invitations` portent `seller_permission`.

**Résultats :** tests ciblés verts ; suite Rails **728 tests, 5 878 assertions, 0 échec** ; tests navigateur **22 tests, 436 assertions, 0 échec** ; `bin/rubocop` 612 fichiers sans infraction ; `bin/brakeman` 0 alerte ; `bin/bundler-audit` et Importmap Audit sans vulnérabilité ; `zeitwerk:check` OK. Les tests en transactions réelles ne laissent aucune donnée en base de test (vérifié).

**Limites et points ouverts :**
- pas de sélecteur de boutique : un compte responsable d'une boutique et collaborateur d'une autre ne gère que la sienne ; un compte ayant deux adhésions n'obtient aucun contexte vendeur (incrément 4) ;
- la vue de l'historique par l'administrateur global (ligne 11 de la matrice) est reportée à l'incrément 4 ;
- les adhésions révoquées sont conservées sans durée (aucune règle dans la matrice) : **décision à prendre** ;
- l'événement `invitation_expired` est écrit au moment de la suppression (expiration + 30 jours), daté de l'expiration ;
- un collaborateur gestionnaire ne peut toujours ouvrir aucune page métier : la bascule des policies par domaine reste l'incrément 3.

**Toujours en vigueur :** bloc 12 en pause et non clôturé ; Twilio désactivé (aucun compte, crédit, appel ni SMS réel) ; recette NVDA après le design final ; aucun déploiement ni ressource Render ; checkout de production bloqué. **Incrément 3 : seul le volet catalogue et stocks est autorisé (20/11/2026, 14 h 48), voir section 10.**

#### 10. Bilan de l'incrément 3, volet catalogue et stocks — réalisé le 20/11/2026, en attente d'accord avant le domaine suivant

**Livré (aucune migration, aucun e-mail réel, interfaces provisoires) :**
- registre (**290 routes**, dont 82 vendeur) :
  - les 14 routes vendeur du catalogue passent en `seller_permission` avec `permission: catalog` : produits (`index`, `new`, `create`, `edit`, `PATCH`/`PUT update`, `publish`, `unpublish`), import CSV, revues de modération (`index`, `show`, `provide_information`, demande depuis le produit) et leurs pièces jointes ;
  - les 3 routes de stock existantes passent en `permission: stock` (`PATCH`/`PUT …/inventory`, `POST …/stock_movements`) ;
  - 2 nouvelles routes de stock, chacune avec sa propre décision dans le registre : `GET /seller/stock` (liste) et `GET /seller/products/:product_id/inventory` (fiche stock). Un collaborateur qui n'a que `stock` dispose ainsi d'écrans à lui, sans accès à la fiche produit ;
  - la route partagée de téléchargement d'une pièce jointe de revue (`shared`) est ouverte à `catalog` par sa policy ;
  - **56 routes vendeur restent réservées au responsable** : commandes, livraisons, règlements, clients pro, brouillons, messagerie, communications, offres, médias (`undecided`), journal des droits, demandes de groupe ;
- `SellerContext` : une route `seller_permission` est ouverte au responsable ou au collaborateur qui détient la permission ; toute autre route vendeur reste réservée au responsable. Le nouvel `around_action :with_locked_seller_shop` verrouille la boutique active, **reconstruit les droits depuis la base après le verrou**, refuse en 404 si la permission a disparu, puis applique le tenant. Il remplace les 6 `with_shop` propres au responsable (produits, inventaires, mouvements, import, revues, pièces jointes). Comme `ShopStaffWorkflow` verrouille la boutique avant toute révocation, une révocation validée pendant l'attente est vue par la requête ;
- policies : `ProductPolicy` (`create`, `update`, `publish`, `unpublish` → `catalog` ; nouvelle règle `manage_stock?` → `stock` ; médias → responsable seul), `ProductModerationReviewPolicy`, `ProductReviewAttachmentPolicy`. Scopes : responsable inchangé ; collaborateur limité à **la boutique de son accès** ;
- contrôles internes des services étendus au collaborateur autorisé, sans changer les conditions du responsable : `ProductInventory` (stock), `ProductPricing` (catalogue, les prix font partie de la fiche), `ProductCsvImporter` (catalogue), `ProductModerationReviewWorkflow`. Une revue de modération reste **adressée au responsable** ; son journal enregistre le collaborateur comme auteur ;
- vues : sur la fiche produit, la section stock n'apparaît qu'avec `stock` et la section médias qu'au responsable ; la section stock devient un partiel commun à la fiche produit et à la nouvelle page stock. Pages « Stocks » (liste paginée) et « Gérer le stock de … » ; lien « Gérer le stock » sur la liste des produits si l'accès le permet ; après une action de stock, retour à la fiche produit si l'accès couvre le catalogue, sinon à la page stock. Libellés dans `config/locales/fr.yml` ;
- alertes de stock :
  - au franchissement du seuil, un événement est créé par destinataire : le responsable (clé inchangée) et chaque collaborateur **actif** qui détient `stock` à ce moment. Le collaborateur `catalog` seul, le collaborateur révoqué et ceux des autres boutiques n'en reçoivent pas ;
  - avant l'envoi, la tâche verrouille le compte destinataire, l'événement, puis l'adhésion du collaborateur (`FOR SHARE`, sérialisé avec les retraits de droits de `ShopStaffWorkflow`) et **revérifie le droit** : sans `stock` actif, l'e-mail est `suppressed` ;
  - l'e-mail est adressé au destinataire de l'événement ; les tâches mises en file avant ce changement continuent d'écrire au responsable ;
  - la notification interne déjà créée reste dans l'historique du collaborateur même si son droit est retiré ensuite. Elle ne contient qu'un titre générique, sans nom de produit ni quantité.

**Tests (12 ajoutés, 3 adaptés) :**
- `test/integration/seller_catalog_stock_access_test.rb` (8) :
  - `catalog` seul : fiches, prix et publication accessibles ; aucun formulaire de stock ni de médias ; les 4 routes de stock en 404 sans écriture ; commandes, publications, offres, collaborateurs et profil de boutique refusés ;
  - `stock` seul : liste et fiche stock, mouvement (auteur tracé) et seuil ; les 8 routes catalogue testées en 404 sans écriture ; autres domaines refusés ;
  - permission sans rapport (`orders`) : catalogue et stock refusés sans écriture ;
  - isolation : produits d'une autre boutique absents des listes et en 404 (lecture, modification, publication, stock), sans effet ;
  - révocation par `ShopStaffWorkflow` avec un formulaire déjà ouvert : la requête suivante est en 404, sans effet ;
  - retrait du seul droit `stock` : le stock est refusé et le catalogue reste ouvert, sans section stock ;
  - modération par un collaborateur `catalog` : revue adressée au responsable, auteur tracé ; un collaborateur `stock` seul reçoit 404 ;
  - non-régression du responsable : fiche complète (stock et médias), page stock, commandes ;
- `test/jobs/stock_low_notification_job_test.rb` (+2) :
  - destinataires : responsable et collaborateur `stock` actif seulement, deux e-mails ;
  - alerte programmée puis droit retiré, ou adhésion révoquée, avant l'envoi : `suppressed` sans e-mail, le responsable reçoit le sien ;
- `test/integration/seller_catalog_stock_concurrency_test.rb` (2, vraies transactions parallèles) : une révocation validée pendant qu'une requête de stock attend le verrou de la boutique donne 404 sans mouvement ; un retrait de `stock` validé pendant qu'une alerte attend le verrou de l'adhésion supprime l'e-mail. **Ces deux tests échouent si l'on retire la reconstruction des droits après verrou ou le verrou `FOR SHARE`** (contre-épreuve faite puis annulée) ;
- adaptés :
  - registre : seuls `staff`, `catalog` et `stock` sont ouverts, contrôleur par contrôleur, et aucune route vendeur réservée ne porte encore `catalog` ou `stock` comme permission future ;
  - gestionnaire de l'incrément 2 (détenteur de `catalog`) : refus vérifié sur les commandes au lieu des produits ;
  - bouchon du mailer de stock : il accepte le nouveau paramètre destinataire.
- inchangé et toujours vert : le test de l'incrément 1 qui exige 404 sans écriture, pour un collaborateur détenant les 12 permissions, sur **toutes les routes vendeur restées réservées** au responsable.

**Résultats :** tests ciblés verts ; suite Rails **740 tests, 6 004 assertions, 0 échec** ; tests navigateur **22 tests, 436 assertions, 0 échec** ; `bin/rubocop` 615 fichiers sans infraction ; `bin/brakeman` 0 alerte ; `bin/bundler-audit` et Importmap Audit sans vulnérabilité ; `zeitwerk:check` OK ; `git diff --check` propre.

**Limites et points ouverts :**
- aucun lien de navigation vers les pages vendeur pour un collaborateur : la page de la boutique reste réservée au responsable et le tableau de bord arrive à l'incrément 4. Le collaborateur passe aujourd'hui par l'adresse directe (`/seller/products` ou `/seller/stock`) ;
- les médias de produit restent réservés au responsable tant que leur permission (`undecided`) n'est pas décidée ;
- un compte qui est responsable d'une boutique n'agit que sur celle-ci, et un compte ayant deux adhésions n'a aucun contexte vendeur (sélecteur à l'incrément 4) ;
- la conservation des adhésions révoquées reste à arbitrer (voir section 7).

**Toujours en vigueur :** bloc 12 en pause et non clôturé ; Twilio désactivé (aucun compte, crédit, appel ni SMS réel) ; recette NVDA après le design final ; aucun déploiement ni ressource Render ; checkout de production bloqué ; aucun commit ni push. **Volet commandes, livraisons et règlements autorisé le 20/11/2026 à 15 h 16, voir section 11.**

#### 11. Incrément 3 — commandes, livraisons et règlements : périmètre validé avant implémentation (20/11/2026, 15 h 16)

Le registre et les contrôles métier décident selon **l'action effective**, pas selon la seule route `POST /seller/orders/:order_id/events`. Pour cette route, une permission unique et explicite est requise par action ; le responsable conserve toutes les actions existantes. Une action inconnue ou absente de la liste reste réservée au responsable. Le contrôleur et `OrderWorkflow` doivent appliquer la même décision, et le workflow doit relire le droit après ses verrous avant toute écriture.

| Permission | Routes/actions ouvertes au collaborateur |
|---|---|
| `orders` | `GET /seller/orders` et `GET /seller/orders/:id` ; événements `accept`, `refuse`, `prepare`, `mark_ready`, `accept_cancellation`, `deny_cancellation`, `propose_price_change`. Cela suit la matrice (« acceptation, refus, préparation, propositions de prix, annulations »). |
| `deliveries` | Configuration des points et créneaux vendeur ; événements `dispatch` et `deliver` ; création, consultation et proposition/retrait des changements de livraison groupée ; consultation des bons de livraison. L'accès collaborateur aux livraisons groupées ne doit pas révéler la liste ni le contenu des commandes privées du groupe. |
| `payments` | Événements `mark_paid` et `correct_payment` uniquement. La correction exige toujours un motif et conserve l'audit existant (auteur, date, ancien/nouveau statut et motif), avec notification prévue ; elle ne déclenche aucun encaissement ni mouvement financier. |

`propose_fulfillment_change`, `accept_fulfillment_change`, `deny_fulfillment_change` et `withdraw_fulfillment_change` restent réservés au responsable : leur parcours associe une décision de commande à la sélection ou à l'application de créneaux de livraison et nécessiterait de cumuler `orders` et `deliveries`. `report_fulfillment_incident` reste aussi réservé au responsable : le rapport d'incident figure comme option à étudier au cahier vendeur, pas comme action explicitement attribuée dans la matrice. Tout autre événement qui demanderait plusieurs permissions, toute action non tranchée par la matrice et toute valeur inconnue restent également réservés au responsable et seront soumis avant ouverture. Les pages génériques de commande restent réservées à `orders` parce qu'elles exposent ensemble l'identité de l'acheteur, les lignes et les montants ; les permissions livraison et règlement ne donnent pas accès à ces détails. Aucun droit de collaborateur n'est ajouté aux décisions d'administration de groupe.

Tests d'acceptation prévus : chaque permission exercée seule et refus des deux autres domaines ; action `mark_paid` refusée à `orders` même sur la route commune ; action de commande refusée à `payments` ; action de livraison refusée à `orders` ; refus par défaut ; isolation stricte entre boutiques ; formulaire ouvert puis droit révoqué avant soumission, sans écriture ; non-régression des accès du responsable. Les corrections de règlement seront vérifiées pour leur motif et leur journal d'audit. Les changements de livraison groupée préserveront le consentement individuel existant.

#### Bilan de l'incrément 3 — commandes, livraisons et règlements — réalisé le 20/11/2026, en attente d'accord avant le domaine suivant

**Livré (aucune migration, aucun envoi réel, aucun mouvement financier) :**
- registre des accès et `SellerContext` : les pages de commande sont ouvertes uniquement à `orders` ; la route commune des événements exige la permission propre à l'action envoyée. `OrderWorkflow` refait le contrôle après verrouillage avant toute écriture ; action inconnue ou non mappée reste réservée au responsable ;
- `orders` seul : lecture des commandes et actions de commande prévues dans le cadrage ; les événements et boutons de règlement restent masqués sans `payments` ;
- `deliveries` seul : points et créneaux, transitions `dispatch`/`deliver`, livraisons groupées et consultation des bons de livraison. Les propositions de livraison groupée sont désormais séparées de la liste des commandes privées dans la vue : un collaborateur autorisé peut gérer les changements sans voir les commandes ni leurs détails. Le bon de livraison ne lui montre pas de lien vers une commande qu'il ne peut pas consulter ;
- `payments` seul : `mark_paid` et `correct_payment`. La correction exige un motif et l'historique immuable conserve l'auteur, les statuts avant/après, la date et le motif. Ces actions modifient uniquement le statut interne, sans encaissement ;
- les parcours cumulant plusieurs permissions et les actions non attribuées par la matrice restent réservés au responsable, comme décidé avant implémentation.

**Tests ajoutés :**
- `test/integration/seller_order_delivery_payment_access_test.rb` (7) : chaque permission testée seule, refus des autres domaines et des actions inconnues, isolation inter-boutiques, permission retirée après ouverture de la page mais avant soumission, audit des corrections, lien de bon de livraison absent sans droit `orders` et non-régression du responsable ;
- `test/controllers/group_deliveries_controller_test.rb` : parcours `deliveries` sans exposition des commandes privées, avec consultation et proposition d'un changement groupé ;
- les tests existants de lecture de l'historique après fermeture de boutique ont aussi été conservés : le responsable peut consulter ses anciennes commandes même si son rôle vendeur a été clôturé.

**Résultats :** tests ciblés **24 tests, 314 assertions, 0 échec** ; suite Rails **748 tests, 6 108 assertions, 0 échec** ; tests navigateur **22 tests, 436 assertions, 0 échec** ; `bin/rubocop` (**617 fichiers**) sans infraction ; `bin/brakeman` **0 alerte** ; `bin/bundler-audit` et Importmap Audit sans vulnérabilité ; `zeitwerk:check` OK ; `git diff --check` propre.

**Note d'environnement navigateur :** le ChromeDriver présent (149) ne correspond pas à Chrome (157). La suite navigateur a réussi avec un ChromeDriver 157 temporaire ajouté au `PATH` pour cette exécution ; aucune configuration du dépôt n'a été modifiée pour cela.

**Toujours en vigueur :** aucun envoi réel, aucune migration hors base de test, aucun commit ni push. Le bloc 12 reste en pause, Twilio désactivé et le checkout de production bloqué ; NVDA reste prévu après le design final. Aucun autre domaine de l'incrément 3 n'est autorisé avant l'accord explicite.

#### 12. Bilan de l'incrément 3 — clients professionnels et brouillons de facturation — 23/11/2026

**Validation :** le volet commandes, livraisons et règlements (section 11) est validé. Le volet clients professionnels et brouillons est autorisé, sans migration : `professional_customers` pour les fiches et contacts, et les deux permissions `professional_customers` et `invoice_drafts` dans la même boutique pour les brouillons, leurs versions et PDF. L'accord pour le domaine suivant reste nécessaire.

**Réalisé :**
- les routes de fiches, contacts, adresses et habilitations professionnelles exigent `professional_customers` ; les routes vendeur de préparation, génération et abandon exigent `invoice_drafts` avec son prérequis `professional_customers`. Le registre conserve une décision explicite pour chaque méthode et chemin ;
- `ShopAccess` vérifie les prérequis lors de l'évaluation du droit, même si les données présentent un état incomplet. Les scopes et policies des brouillons et versions contrôlent aussi les accès directs HTML et PDF ; les droits existants du responsable et des clients professionnels restent indépendants et inchangés ;
- les écritures des fiches et contacts reconstruisent les droits sous verrou de boutique. Pour les brouillons, `InvoiceDraftWorkflow` verrouille d'abord l'utilisateur et la session, puis la boutique, et reconstruit les droits avant toute écriture ; cet ordre évite d'inverser les verrous entre contrôleur et workflow ;
- la fiche professionnelle masque la liste des commandes sans `orders` et les brouillons et leur lien de préparation sans les deux droits. Les événements existants conservent l'identité du collaborateur.

**Tests :** permissions séparées et ensemble, état incomplet forcé, refus par défaut, boutique étrangère, accès directs aux PDF, retrait avant téléchargement ou soumission, audit et non-régression responsable/client. Un test utilise de vraies transactions et attend que PostgreSQL confirme le blocage de la génération sur le verrou de boutique ; après retrait du droit et validation de la transaction, aucune version ni aucun événement de génération n'est créé.

**Résultats :** tests ciblés **48 tests, 442 assertions, 0 échec** ; suite Rails **755 tests, 6 152 assertions, 0 échec** ; navigateur **22 tests, 436 assertions, 0 échec** ; RuboCop **617 fichiers, 0 infraction** ; Bundler Audit et Importmap Audit sans vulnérabilité ; Zeitwerk et `git diff --check` OK.

**Brakeman — bilan initial :** `bin/brakeman -q` s'est arrêté avec le code 5 avant l'analyse, car le contrôle `--ensure-latest` du lanceur détectait la version verrouillée 8.1.0, alors que 8.1.1 était disponible. L'analyse de la version verrouillée, lancée séparément avec `bundle exec brakeman --no-pager`, a abouti avec **0 erreur et 0 alerte**. La mise à jour des dépendances n'avait pas été effectuée dans ce volet.

**Contrôle complémentaire du 23/11/2026 :** après accord, Brakeman seul a été mis à jour de 8.1.0 à 8.1.1 ; le verrou ne change que sa version et son empreinte, sans dépendance indirecte modifiée. `bin/brakeman` réussit avec `--ensure-latest`, **0 erreur et 0 alerte** ; `bin/bundler-audit` ne signale aucune vulnérabilité. Le lancement affiche néanmoins des avertissements Ruby `already initialized constant Gem::URI::…` entre les copies URI de RubyGems et Bundler 4.1.0. Ils ne font pas échouer les contrôles observés ; aucune correction urgente n'est démontrée. À surveiller et à investiguer séparément si les avertissements persistent ou si le comportement change, sans les masquer ni modifier les dépendances sans validation.

**Conditions :** aucun envoi réel, aucune migration, aucun commit ni push ; bloc 12 en pause, Twilio désactivé, checkout de production bloqué et recette NVDA après le design final.

#### 13. Bilan de l'incrément 3 — messagerie, communications et offres de groupe — 23/11/2026

**Réalisé :**
- `messaging` ouvre les conversations de boutique, sans ouvrir les conversations de groupe ; `communications` ouvre les actualités et communications de boutique ; `group_offers` ouvre la gestion des offres. Le partage d'offres dans les fils de groupe et les décisions sur les demandes de groupe restent réservés au responsable. Les droits personnels et ceux du responsable restent distincts ;
- pour les nouveaux messages envoyés au nom de la boutique par un collaborateur, y compris les messages créés par une annonce de groupe, un prénom est demandé à chaque envoi, validé côté serveur et figé avec le message. Les anciens messages ne sont pas modifiés. Le prénom suit les règles de conservation du message ; après fermeture du compte, l'affichage ne révèle plus cette signature ;
- le retrait de `communications`, la suspension ou la fermeture du compte de l'auteur mettent durablement en pause les envois non partis. Le responsable voit les pauses et peut reprendre explicitement après rétablissement des droits de l'auteur ; les droits et préférences sont revérifiés avant chaque envoi, sans modifier les destinataires figés. Une réattribution ne reprend rien automatiquement. Les envois déjà partis restent inchangés et les résultats incertains suivent le rapprochement existant ;
- deux migrations ont été appliquées **à la seule base de test** : signature nullable des messages et historique des pauses avec unicité d'une pause ouverte. Aucune durée ni purge supplémentaire n'est décidée pour cet historique.

**Tests :** permissions exercées séparément, refus par défaut, isolation entre boutiques, révocation, accès directs aux pièces jointes, non-régression des rôles existants et absence d'accès aux fils de groupe par les annonces. Signature obligatoire, idempotence, affichage après fermeture et conservation des messages vérifiés. Les tests PostgreSQL concurrents couvrent une livraison déjà engagée face au retrait du droit ou à la fermeture du compte, une livraison bloquée derrière une révocation, et une reprise bloquée puis refusée après révocation. Les préférences retirées, la non-reprise automatique et les résultats incertains sont aussi couverts.

**Résultats :** suite Rails finale **792 tests, 6 392 assertions, 0 échec, 0 erreur, 0 ignoré** ; navigateur **23 tests, 442 assertions, 0 échec, 0 erreur, 0 ignoré** ; RuboCop **630 fichiers, 0 infraction**, puis nouveaux tests revérifiés ; Brakeman **0 alerte** avec `--ensure-latest` ; Bundler Audit et Importmap Audit sans vulnérabilité ; Zeitwerk et `git diff --check` OK.

**Environnement :** la première suite navigateur a échoué avant toute assertion, Selenium ayant choisi Chrome 157 alors que le pilote installé est en version 149. La suite a réussi en précisant `CHROME_BIN=/usr/bin/chromium-browser` (Chromium et pilote 149), sans changement de configuration ; Selenium continue d'afficher son avertissement de détection. Les avertissements URI RubyGems/Bundler déjà signalés persistent sans échec ; aucun changement de dépendance supplémentaire. Zeitwerk signale que les aperçus de mail de test ne font pas partie des chemins chargés avec impatience.

**Conditions :** aucun envoi réel, migration hors test, commit ou push ; bloc 12 en pause, Twilio désactivé, checkout de production bloqué et recette NVDA après le design final. Accord explicite requis avant le domaine suivant.

#### 14. Incrément 4 — contexte vendeur et sélecteur : ordre des verrous avant implémentation

**Validation du 23/11/2026 :** les principes de l'incrément 4 sont validés ; seul le contexte vendeur et le sélecteur sont autorisés. Les trois tableaux de bord attendent un accord ultérieur. Brevo est le fournisseur SMS choisi, sans intégration ni activation réelle ; le bloc 12 reste en pause.

**Vérification de l'existant :**
- `ShopStaffWorkflow` verrouille l'acteur, puis la boutique et les adhésions concernées par identifiant croissant ; le retrait d'un droit et la révocation prennent le verrou de la boutique avant de modifier les adhésions.
- Les écritures sous `with_locked_seller_shop` verrouillent la boutique avant de reconstruire les permissions. D'autres services, notamment les offres et les communications, prennent acteur, session, puis boutique. La fermeture d'un compte verrouille le compte, puis des boutiques et adhésions avant de supprimer ses sessions ; elle peut donc attendre une session alors qu'elle détient une boutique.
- Il serait dangereux de prendre une session, puis d'attendre l'acteur : une fermeture pourrait détenir ce dernier et attendre cette même session. Les clés étrangères et callbacks peuvent aussi prendre des verrous implicites ; la cohérence ne se déduit pas de l'ordre des seuls contrôleurs.

**Ordre retenu pour la sélection et les écritures concernées :** dans une transaction, verrouiller d'abord le **compte acteur**, puis sa **session**, puis la **boutique concernée**, puis, si nécessaire, les **adhésions par identifiant croissant**, avant les autres objets métier. Recharger la session et les droits après verrouillage ; comparer la version de contexte soumise avant toute écriture. Une révocation qui a obtenu la boutique avant l'écriture est observée et refusée ; une écriture déjà engagée sous verrou peut se terminer avant la révocation. Les flux qui commencent actuellement par la boutique doivent être harmonisés avant d'ajouter un verrou d'acteur ou de session à leur transaction ; ne jamais acquérir ces derniers après la boutique. La fermeture d'un même compte prend d'abord ce compte, ce qui sérialise ses accès avant l'attente de session ou de boutique. Cet ordre et les verrous implicites seront vérifiés par des tests PostgreSQL concurrents, et non réputés sûrs par simple déclaration.

**Précision avant implémentation :** englober toutes les actions vendeur dans une nouvelle transaction changerait les rollbacks existants et pourrait placer les invitations envoyées immédiatement ou les fichiers téléversés avant le commit. Cette solution est écartée. La sérialisation du changement de contexte avec une action concernée utilisera un verrou consultatif PostgreSQL par session, pris sans attente avant l'action, puis libéré sur la même connexion ; une contention est signalée explicitement. Il ne remplace pas les transactions métier et les verrous de boutique/adhésion. Lorsqu'une transaction de sélection prend des verrous de lignes, l'ordre reste compte → session → boutique ; les transactions métier conservent leurs frontières et réévaluent les droits selon leurs règles existantes. L'absence de verrou consultatif après une perte de connexion doit empêcher toute poursuite non contrôlée ; les effets externes déjà engagés ne peuvent pas être annulés rétroactivement.

**Comportement :** la session garde l'identifiant de boutique et une version, jamais les permissions. Une sélection invalide ne choisit pas silencieusement une autre boutique ; les anciens formulaires sont refusés après A → B ou A → B → A. La boutique fermée conserve les parcours historiques autorisés au responsable ; les rôles personnels restent indépendants. Les accès directs et les restaurations Turbo sont inclus dans la vérification. Migrations sur la base de test uniquement ; aucun envoi réel, commit ni push.

**Protection complémentaire :** les transactions métier associées à un contexte vendeur comparent la session verrouillée à l'instantané de la requête, après verrouillage de l'acteur et avant la boutique. La version `1` est réservée à l'initialisation automatique d'une boutique unique ; toute sélection explicite passe à une version d'au moins `2`, qui exige la version du formulaire. Ainsi, l'effacement de la clé de boutique par la base ne remet pas la session à l'état initial et ne déclenche pas une sélection automatique d'une autre boutique. Les transferts de médias conservent leurs frontières transactionnelles et revérifient avant l'enregistrement définitif.

**Incident de verrou corrigé :** le cache de requêtes Rails a d'abord réutilisé à tort le résultat d'une prise de verrou ; les requêtes de prise et de libération sont désormais exécutées sans ce cache. Une sonde avait montré qu'après interruption de sa propre connexion PostgreSQL, une seconde connexion pouvait prendre le verrou puis la première se reconnecter et écrire dans une table temporaire avant la détection finale. La comparaison transactionnelle ci-dessus ne repose donc pas sur le seul verrou consultatif. Le test d'interruption utilise deux connexions réelles : après une nouvelle sélection, la transaction issue de l'ancien contexte est refusée sans écriture ; la fermeture concurrente du compte refuse aussi une action en attente. En cas de perte du verrou, l'interface demande de vérifier le résultat avant de réessayer.

**Bilan du 23/11/2026 :** suite Rails **824 tests / 6 632 assertions**, puis test ciblé complémentaire des rôles personnels de groupe **7 tests / 81 assertions** ; suite navigateur **24 tests / 450 assertions**, sans échec. RuboCop, Brakeman, audits Bundler et Importmap, Zeitwerk et `git diff --check` réussis. Les tests couvrent notamment A → B → A, la suppression d'une boutique de test avec nullification de la clé, les anciens formulaires, les PDF directs, les droits personnels, les révocations, la fermeture concurrente, la perte de connexion et le nettoyage d'un média dont le contexte a changé. Le test navigateur couvre un changement dans un autre onglet et un retour arrière à 375 px, ainsi que l'activation d'un choix au clavier ; il ne remplace ni la recette clavier exhaustive ni NVDA. Les effets externes déjà engagés ne peuvent pas être annulés rétroactivement ; la réponse en cas de perte de verrou ne promet pas que l'action n'a pas déjà été exécutée. Brakeman émet les avertissements URI déjà connus ; Selenium signale un décalage entre ChromeDriver et Chromium malgré les tests réussis, à surveiller. Zeitwerk indique que les aperçus de mailers ne sont pas inclus dans l'eager loading.

#### 15. Tableau de bord vendeur — première brique du 24/11/2026

**Périmètre autorisé :** tableau vendeur provisoire en lecture seule uniquement ; à cette étape, les tableaux groupe et plateforme n'étaient pas commencés. Le bloc 12 et Brevo restent en pause. Aucun envoi réel, migration hors test, commit ou push.

- `/seller` accepte le responsable ou un collaborateur actif, sans créer de permission métier implicite. Chaque bloc et chaque compteur restent soumis à leur permission et à la boutique sélectionnée ; un collaborateur sans rubrique autorisée voit un état vide. Les demandes de groupe restent réservées au responsable.
- Compteurs calculés à la demande : commandes `submitted`, stocks suivis en rupture ou sous seuil hors rupture, brouillons `preparing`, demandes de groupe `pending`, notifications personnelles de message non lues et encore accessibles dans les conversations de la boutique. Un stock non suivi n'est pas assimilé à une rupture ; aucun montant, facture émise ou indicateur de livraison à venir n'est inventé.
- Le contexte et les droits sont relus sous verrou de session et de boutique ; la page est privée, sans cache. La boutique fermée conserve les rubriques d'historique disponibles. Aucune modification du schéma ni nouvelle durée de conservation.
- **Vérifications :** suite Rails 835 tests, 6 758 assertions ; suite navigateur 25 tests, 462 assertions ; aucune erreur ni échec. Tests ciblés sur permissions séparées et retrait, isolation A → B → A, révocation concurrente, compteurs et absence de N+1 sur les stocks, notifications masquées, verrou de contexte et retour arrière mobile. RuboCop 644 fichiers sans infraction ; Brakeman 0 alerte ; Bundler Audit sans vulnérabilité ; Zeitwerk et `git diff --check` réussis. Les avertissements URI et Selenium déjà connus restent à surveiller. Le parcours mobile automatisé ne remplace pas une recette d'accessibilité exhaustive ni NVDA.

#### 16. Tableau de bord groupe — deuxième brique du 24/11/2026

**Périmètre autorisé :** tableau groupe provisoire en lecture seule ; le tableau plateforme attend une validation distincte. Le bloc 12 et Brevo restent en pause. Aucun envoi réel, migration hors test, commit ou push.

- `/groups/:group_id/admin` est réservé aux adhésions `primary` ou `deputy` actives du groupe précis, indépendamment de la boutique vendeur sélectionnée. L'accès et les compteurs restent scindés par boutique et groupe ; le simple rôle vendeur ou collaborateur n'accorde aucun accès.
- La page présente le nombre de membres actifs, les invitations en attente non expirées pour un groupe en constitution ou actif, le lieu commun et la prochaine livraison commune confirmée à venir. Les liens vers la gestion, les livraisons et la conversation respectent les policies et l'état du groupe. Aucun détail, montant ou règlement des commandes individuelles ; aucune nouvelle table, colonne ou durée de conservation.
- Les droits sont relus sous verrous acteur → session → boutique → groupe. La réponse est privée sans cache et la restauration navigateur recharge la page. Une suspension déjà engagée sous verrou est observée avant l'affichage.
- **Vérifications :** suite Rails 844 tests, 6 844 assertions ; suite navigateur 26 tests, 469 assertions ; aucune erreur ni échec. Tests ciblés sur rôles, isolation intergroupes, commandes privées, états du groupe, invitations, planning, absence de N+1, suspension concurrente et retour arrière mobile. RuboCop 649 fichiers sans infraction ; Brakeman 0 alerte ; Bundler Audit sans vulnérabilité ; Zeitwerk et `git diff --check` réussis. Les avertissements URI et Selenium restent à surveiller ; les tests mobiles ne remplacent pas une recette d'accessibilité exhaustive ni NVDA.

#### 17. Tableau de bord plateforme — troisième brique du 25/11/2026

**Périmètre validé :** tableau plateforme V1 en lecture seule, accessible à `/admin`. Aucun changement de schéma, migration, cache partagé, envoi réel, commit ou push.

- Les compteurs sont agrégés sans identité ni contenu : demandes vendeur `under_review` et `changes_requested` séparées ; boutiques ouvertes/fermées ; comptes actifs/suspendus/fermés selon les champs existants ; signalements produit ouverts ; examens de modération `received`/`in_review` et `waiting_for_information` séparés ; signalements de messages `open`.
- Les liens mènent aux files existantes et ne confèrent aucun accès supplémentaire. Les dossiers détaillés conservent leurs motifs d’accès, journaux et policies. Le rapprochement des envois est accessible par lien, sans compteur non défini.
- L’accès est autorisé par Pundit via `RetentionHold.authorize!`, avec compte plateforme actif et session MFA valide. La route est déclarée dans `config/access_registry.yml`. Les compteurs globaux sont exécutés sans contexte de tenant ; la réponse est privée sans cache et la page n’est pas conservée dans le cache Turbo.
- Conversations non lues/en attente et alertes de commandes restent exclues jusqu’à validation de règles métier précises. Aucun index ni autre évolution du schéma n’a été nécessaire.
- **Vérifications ciblées :** 34 tests, 435 assertions, aucun échec ni erreur, incluant le registre des routes et les parcours d’accès motivé liés. RuboCop ciblé sans infraction ; Zeitwerk valide ; Brakeman : 0 erreur et 0 alerte.
- **Vérifications globales du 25/11/2026 :** 847 tests Rails, 6 958 assertions, aucun échec ni erreur ; RuboCop 652 fichiers sans infraction ; Bundler Audit sans vulnérabilité. Ces résultats ne remplacent pas la recette navigateur et clavier par rôle encore attendue.

#### 18. État historique des critères avant clôture — 26/11/2026

Cet état précède la décision de clôture de la section 19 ; ses points alors ouverts y sont rapprochés des reports et réserves acceptés.

**Preuves existantes :**
- Le report du bloc 6 sur les alertes stock est implémenté et testé : destinataires autorisés, autre boutique exclue, suppression après retrait ou révocation et concurrence (`test/jobs/stock_low_notification_job_test.rb`, `test/integration/seller_catalog_stock_concurrency_test.rb`).
- Le report du bloc 9 sur les fiches professionnelles, contacts, brouillons, versions et PDF est implémenté et testé : permissions distinctes et prérequis, isolation, retrait et concurrence (`test/controllers/professional_customers_controller_test.rb`, `test/controllers/invoice_drafts_controller_test.rb`, `test/services/invoice_draft_concurrency_test.rb`). Il n'était pas livré au bloc 9, mais l'a été depuis au bloc 13.
- Messagerie, communications et offres disposent de tests de permissions, signature, isolation et révocation, dont des tests concurrents (`test/services/shop_staff_messaging_test.rb`, `test/controllers/shop_staff_messaging_controller_test.rb`, `test/controllers/weekly_offers_controller_test.rb`, `test/services/communication_delivery_pause_concurrency_test.rb`). Ces preuves ne clôturent pas le bloc 12.
- Le registre explicite, l'isolation, la délégation, la conservation des invitations et la révocation sont couverts par des tests ciblés. Les bilans des sections 8 à 17 donnent leurs résultats à leur date ; ces exemples ne démontrent pas à eux seuls toutes les combinaisons de la matrice cible.
- Les trois tableaux de bord sont livrés en lecture seule. La page plateforme affiche des agrégats sans motif ; les files et dossiers détaillés conservent leurs contrôles de motif et de journalisation propres.

**Points encore ouverts avant clôture :**
- Rapprocher chaque report des blocs 11 et 12, chaque permission ouverte et les refus sans écriture de leurs preuves effectives ; documenter les lacunes éventuelles sans présumer que des tests existent.
- Arbitrer la lecture du journal des droits par l'administrateur plateforme : la policy actuelle la réserve au responsable. Arbitrer séparément la durée de conservation des adhésions révoquées, qui reste non fixée ; aucune nouvelle purge n'est approuvée.
- Le référentiel des catégories et les autres opérations plateforme de l'incrément 5 ne sont pas livrés ; leur cadrage et leur autorisation restent distincts. L'export est prévu au bloc 14 et ne constitue pas un droit effectif d'export par anticipation.
- Compléter la preuve mobile et clavier à 375 et 1 280 px par rôle, notamment pour le tableau plateforme ; les tests existants à 375 px et l'activation partielle au clavier ne prouvent pas la recette complète. L'écoute NVDA reste prévue après le design final.
- Après traitement autorisé des points ouverts, rejouer les contrôles de clôture et documenter les résultats avant validation explicite du bloc.

#### 19. Clôture du bloc 13 avec réserves — 26/11/2026

Le client valide la clôture du bloc 13 avec les reports et limites ci-dessous. Elle ne clôture pas le bloc 12, ne valide pas les critères non démontrés et n'autorise aucune nouvelle fonctionnalité. La matrice des permissions et des preuves disponibles figure dans [le README](README.md#block-13-permission-evidence-2026-11-26).

**Reports et décisions :**
- Catégories : cadrage avant l'import du bloc 14 ; toute implémentation nécessite une validation distincte. Le rapprochement des valeurs existantes et l'absence de perte restent à cadrer et vérifier.
- Exports : bloc 14, avec autorisation explicite, périmètre des données et tests propres ; la présence de la clé `exports` ne constitue pas un export livré.
- Autres opérations plateforme non livrées : inventaire et cadrage après le bloc 14, avant la recette globale ; chaque implémentation nécessite une validation distincte.
- Journal des droits : lecture limitée au responsable de la boutique. Le critère historique de lecture par l'administrateur plateforme n'est pas satisfait ; toute évolution exige une décision et une validation distinctes avant mise en production.
- Adhésions révoquées : analyse des obligations applicables et décision explicite avant mise en production et avant toute modification de conservation ou purge. Les 36 mois de `collaborator_permission_history` concernent les événements du journal, pas les adhésions.
- Recette globale, parcours par rôle et écoute NVDA : bloc 15, après le design final pour NVDA. Les tests locaux ne constituent pas cette recette.

**Preuves et réserves acceptées pour la clôture :**
- Les tests ciblés couvrent notamment délégation, absence d'élévation, isolation, révocation, commandes, livraisons, stock, documents professionnels et aspects de la messagerie et des offres. Le registre rapproche routes et décisions déclarées ; il ne prouve pas tous les comportements. Les combinaisons route/permission et les refus sans modification métier ne sont pas tous démontrés.
- Les tests de messagerie établissent plusieurs refus après retrait, sans preuve de bout en bout distincte couvrant tous les anciens et nouveaux messages après révocation.
- Les tests navigateur couvrent un parcours clavier par rôle à 375 et 1 280 px, pas toutes les actions ni toute l'accessibilité.
- Suite Rails : 856 tests, 7 157 assertions, sans échec ni erreur. Suite navigateur : 29 tests, 549 assertions, puis rejeu ciblé de 3 tests, 81 assertions après la dernière assertion. RuboCop : 653 fichiers sans infraction ni autocorrection ; Brakeman sans alerte ; Bundler Audit sans vulnérabilité.
- Importmap Audit ne signale aucune vulnérabilité, mais aucun paquet npm versionné n'est présent à auditer et les JavaScript fournis par les gems ne sont pas couverts. Zeitwerk réussit avec un avertissement : les aperçus de mailers ne sont pas chargés en eager loading.
- Les derniers changements de tests précèdent les contrôles complets, sauf l'assertion navigateur ajoutée après la suite navigateur complète et rejouée avec succès en ciblé. Aucun changement de code de production ou de dépendances n'a été constaté depuis ces contrôles ; les modifications documentaires ultérieures ne nécessitent pas leur rejeu. Les limites ci-dessus restent à examiner au bloc 15.

#### 20. Catégories avant import — autorisation du 26/11/2026 après clôture du bloc 13

Cette étape distincte ne rouvre pas le bloc 13 et ne démarre pas le bloc 14. Le client autorise une implémentation incrémentale sur données synthétiques, avec migrations en base de test uniquement. Tout inventaire réel, migration hors test et déploiement nécessite un accord distinct ; aucun envoi réel, commit ou push.

- Référentiel global plat `product_categories`, sans activation par boutique ; catégories facultatives dans le formulaire et l'import actuels. Toute nouvelle affectation fournie doit viser une catégorie globale active ; une catégorie archivée déjà affectée reste conservée.
- Identifiants stables pour les nouveaux filtres ; anciens liens texte limités aux produits encore non rattachés, sans résultat incohérent après recatégorisation. Aucun rapprochement automatique ni suppression du texte historique.
- Liste V1 validée : Fruits, Légumes, Viandes et volailles, Œufs, Produits laitiers, Épicerie, Boissons ; extension après validation. Aucun peuplement hors tests ni rattachement réel n'est autorisé.
- La règle antérieure « catégorie déjà existante dans la boutique » est remplacée par « catégorie globale active existante », sans création automatique. Le futur import du bloc 14 conserve sa catégorie obligatoire et son aperçu/confirmation ; l'import actuel reste une création uniquement, avec catégorie facultative. Leur bascule n'est pas livrée par le socle ci-dessous.
- Journal dédié : accès plateforme actif, MFA et motif. Douze mois constituent une durée de travail, non une obligation légale spécifique. La finalité, le cadre applicable et les gels ciblés avec revue trimestrielle sont documentés dans [la matrice de conservation](MATRICE_CONSERVATION.md). Activation et purge restent bloquées ; tout élément remettant en cause cette durée impose un arrêt et un arbitrage préalable.
- **Premier incrément :** table globale avec nom unique sans distinction de casse, archivage et référence produit facultative/indexée avec clé étrangère restrictive ; modèles et tests synthétiques uniquement. Aucun écran, route, import, seed, journal ni purge n'est basculé. Le code historique reste utilisé jusqu'à la brique de transition coordonnée.
- **Vérifications du socle :** configuration `test` et base `yoo_markeet_test` vérifiées avant migration ; 40 tests ciblés, 352 assertions, aucun échec ni erreur, incluant les régressions catalogue/import et permissions existantes. RuboCop ciblé : 4 fichiers sans infraction. Une attente de classe d'exception PostgreSQL a été corrigée dans le nouveau test, sans affaiblir la clé étrangère. Les contrôles complets du bloc 13 restent historiques et ne valident pas ce nouveau code.
- **Découpage initial :** services/policies, puis transition coordonnée sélection vendeur, filtres publics et import actuel. L'autorisation suivante isole la sélection vendeur et impose un bilan avant de poursuivre ; aucune opération réelle n'est déduite de l'autorisation de développer.
- **Deuxième incrément autorisé — services/policies et sélection vendeur :** sélection facultative par identifiant stable parmi toutes les catégories globales actives, maintien ou retrait de l'affectation archivée existante, texte historique préservé. Le service recontrôle la session, le contexte boutique et le droit catalogue, puis verrouille la catégorie dans la transaction produit/prix. Les opérations de gestion du référentiel restent refusées et aucune route d'administration n'est ajoutée tant que les conditions du journal ne sont pas levées. La liste vendeur affiche le référentiel avec repli sur le texte historique ; le formulaire explicite que les filtres publics et l'import sont encore historiques.
- **Vérifications de cette brique :** 57 tests ciblés, 514 assertions, aucun échec ni erreur, couvrant notamment permissions, isolation, révocation, erreurs de catégorie sans sauvegarde partielle, conservation des prix soumis et archivage concurrent réellement bloquant. Le parcours navigateur vendeur existant enrichi passe à 375 px : 1 test, 19 assertions. Les erreurs initiales de tests et de réaffichage des prix ont été corrigées ; le navigateur a ensuite révélé le sélecteur répété dans la boucle des champs, corrigé avant le rejeu réussi des tests ciblés et navigateur. RuboCop ciblé : 8 fichiers sans infraction ni autocorrection ; Zeitwerk en environnement test réussi, avec l'avertissement connu sur les aperçus de mailers. Ces preuves ne constituent ni un contrôle complet de l'application ni une recette globale/NVDA.
- **Arrêt après la brique vendeur :** filtres publics et adaptation de l'import alors non commencés, en attente du bilan et d'une nouvelle validation. Journal et purge désactivés ; aucun inventaire réel, seed, nouvelle migration, envoi réel, déploiement, commit ou push pour cette brique. Les contrôles complets sont à rejouer en fin de fonctionnalité ; les résultats historiques du bloc 13 ne valident pas ces nouveaux changements.
- **Troisième incrément autorisé — filtres publics uniquement :** nouveaux liens et sélection de recherche par `category_id`, sans changement de schéma. L'annuaire paginé distingue les références des anciens libellés, même homonymes ; seuls les produits publics alimentent l'annuaire et les choix. Le libellé public suit le référentiel dans les listes, fiches et boutiques. Un renommage conserve le lien et une catégorie archivée reste consultable tant qu'elle est représentée par des produits publics. Après recatégorisation, les anciens liens texte ne retrouvent que les produits sans référence ; aucun rapprochement ou changement du texte historique n'est effectué.
- **Sécurité des filtres :** maintien du scope public existant, exclusion des brouillons, produits suspendus et boutiques fermées ; seules des requêtes paramétrées sont utilisées pour les entrées. Identifiants strictement positifs dans la limite bigint, refus HTTP 400 des formes invalides et des filtres texte/identifiant simultanés. Un identifiant valide inconnu ou sans produit public donne une liste vide, sans divulguer le nom d'une catégorie privée. L'ancien filtre est explicitement affiché et peut être changé ou retiré ; aucun accès vendeur ou plateforme n'est ajouté.
- **Vérifications des filtres :** 41 tests ciblés, 379 assertions, sans échec ni erreur, avec renommage, archivage, recatégorisation, anciens liens, visibilité, pagination et recherche, entrées mal formées, préchargement borné et régressions vendeur/import existantes. Deux parcours navigateur mobiles existants (catalogue public et vendeur) réussissent : 46 assertions. Le premier passage a révélé un tri SQL incompatible avec DISTINCT, un chargement de catégories inutile dans le comptage et des erreurs dans l'assertion de pagination ; corrections puis rejeux réussis. RuboCop ciblé : 6 fichiers sans infraction ni autocorrection ; `git diff --check` réussi. Aucune recette exhaustive ni NVDA dans cette brique.
- **Arrêt après les filtres publics :** import alors inchangé et en attente d'une étape distincte ; journal et purge restent désactivés. Aucun inventaire réel, nouvelle migration, envoi réel, déploiement, commit ou push. Les contrôles complets restent à relancer en fin de fonctionnalité. Bloc 12 et Brevo restent en pause.
- **Quatrième incrément autorisé — import actuel :** création uniquement, catégorie facultative et, si fournie, nom exact d'une catégorie globale active après retrait des espaces périphériques. Aucun rapprochement automatique, aucune création de catégorie ni modification d'un produit existant. Les catégories du lot sont verrouillées par identifiant croissant ; le service recontrôle sous verrou l'acteur, la session, le contexte boutique et le droit catalogue. Une erreur annule produits et prix de tout le lot, y compris quand le contrôleur intercepte l'erreur dans sa transaction. L'import futur du bloc 14 reste distinct et non implémenté.
- **Vérifications de l'import :** 56 tests ciblés, 619 assertions, sans échec ni erreur, couvrant notamment catégorie absente, active, inconnue, archivée ou non exacte, création uniquement, retour HTTP, annulation des produits et prix, isolation, session révoquée et retrait du droit. Les tests concurrents attestent une attente effective sur verrou avant archivage, renommage ou retrait du droit. Les premiers CSV synthétiques omettaient des quantités obligatoires pour l'unité utilisée et ont été corrigés. Un test HTTP a révélé une annulation incomplète préexistante lorsque l'erreur était interceptée dans la transaction externe ; un point de sauvegarde dédié corrige ce défaut, puis les tests ont été rejoués. RuboCop ciblé : 5 fichiers sans infraction ni autocorrection ; `git diff --check` réussi. Aucune migration ni donnée réelle.
- **Arrêt après l'import actuel :** journal et purge désactivés ; aucun inventaire réel, envoi réel, migration, déploiement, commit ou push. Les contrôles complets restent à lancer en fin de fonctionnalité ; bloc 12 et Brevo restent en pause.
- **Cinquième incrément autorisé le 30/11/2026 — gestion plateforme et journal :** liste paginée, création, renommage et archivage derrière un verrou serveur fermé par défaut. Administrateur actif, session valide et MFA sont recontrôlés sous verrou ; motif requis. La modification et son événement sont atomiques. Le journal global conserve uniquement acteur, catégorie, action, date, motif et noms avant/après nécessaires ; il est immuable via le modèle et ses clés étrangères sont restrictives. La consultation paginée exige un motif distinct, une trace d'accès par page et par événement, et échoue sans divulgation si la trace ne peut être écrite. Le journal et la gestion restent inaccessibles en écriture tant que le verrou est fermé.
- **Conditions et limites :** migration appliquée uniquement après vérification de `yoo_markeet_test` local ; aucune migration hors test, activation, purge, inventaire réel, envoi réel, déploiement, commit ou push. Aucun gel ou job de purge n'est implémenté. Avant activation, confirmer les conditions de conservation de la [matrice](MATRICE_CONSERVATION.md), les responsables des gels et la gestion du cycle de vie des acteurs référencés. La démo locale fictive n'est pas le peuplement définitif ; ses données n'ont pas été modifiées par cet incrément. Bloc 12 et Brevo restent en pause.
- **Vérifications de la gestion plateforme :** 62 tests ciblés, 613 assertions, sans échec, couvrant verrou fermé, accès/MFA/motifs, annulation en cas d'échec du journal, pagination et trace de consultation, contraintes d'événement et courses sur verrous (changements, révocation de session, sélection et import). Quatre parcours navigateur du tableau de bord, 88 assertions, réussis, dont le nouveau parcours catégories/MFA à 375 px. Suite Rails complète finale : 903 tests, 7 615 assertions, sans échec ni omission. RuboCop `-a` : 671 fichiers, aucune infraction ni autocorrection ; Brakeman : aucune alerte ; Bundler Audit : aucune vulnérabilité. Zeitwerk réussi avec avertissement connu sur les aperçus de mailers. La suite Rails émet un avertissement PostgreSQL sur un verrou consultatif et des avertissements de dépréciation Rack ; Brakeman émet des avertissements de constantes URI Ruby/Bundler redéfinies. La recette globale et NVDA restent au bloc 15.

### Objectif

Fournir aux vendeurs, administrateurs de groupe et administrateurs plateforme des interfaces adaptées à leurs tâches autorisées.

### Travaux

- Construire le tableau de bord vendeur : commandes, livraisons, stocks, groupes, clients professionnels, factures et messages retenus.
- Permettre au responsable vendeur de créer et révoquer des comptes collaborateurs nominatifs, d’attribuer séparément les permissions prévues et de journaliser chaque changement d’accès.
- Attribuer aux collaborateurs des permissions granulaires par action, refusées par défaut et limitées à la boutique concernée : catalogue/stock, commandes/livraisons, messagerie, règlements, exports et gestion d’autres collaborateurs. Ne jamais accorder implicitement les opérations sensibles ; exiger une permission explicite pour les exports. Historiser tout changement de droits et appliquer immédiatement leur révocation.
- Ne jamais conférer au rôle collaborateur des droits d’administration plateforme ou d’administration de groupe ; ces rôles restent distincts et ne peuvent être obtenus par héritage des permissions vendeur.
- Construire l’espace administrateur de groupe sans accès aux commandes des membres au-delà des droits confirmés.
- Étendre le tableau de bord plateforme uniquement après définition et validation des règles métier des prochains indicateurs ; les alertes de commandes et conversations non lues/en attente restent exclues de la V1.
- Mettre en place gestion de comptes, suspension, profils, contenus, catégories, points de retrait et paramètres selon la matrice du bloc 1 ; motiver et auditer les changements sensibles.
- Limiter l’accès administrateur aux données détaillées et conversations aux besoins de support, modération ou conformité ; auditer toute consultation sensible.

### Critères de clôture

Ces critères sont conservés comme cible historique ; la clôture effective et les critères reportés ou non démontrés sont précisés en section 19.

- Les espaces ne contournent pas les policies ni les scopes multi-tenant.
- Report validé du bloc 6 : notifier les seuls collaborateurs autorisés des stocks faibles ou épuisés et tester permissions, isolation et révocation. Implémenté et testé au bloc 13 ; preuves en section 18.
- Report validé du bloc 9 : permissions explicites pour fiches professionnelles, contacts et brouillons, versions et PDF ; refus par défaut, isolation et révocation. Implémenté et testé au bloc 13 ; preuves en section 18.
- Les reports validés des blocs 11 et 12 restent obligatoires. L'intégration des collaborateurs à la messagerie est implémentée et partiellement documentée en section 18 ; le rapprochement complet des critères et preuves reste à faire, sans clôturer le bloc 12.
- Les tests vérifient que chaque collaborateur n’accède qu’aux fonctions et données autorisées, et que la révocation retire ses accès vendeur.
- Les tests vérifient le refus par défaut, chaque permission attribuée séparément, l’autorisation explicite des exports, le refus d’accès aux fonctions d’administration plateforme et de groupe, l’absence d’accès aux autres boutiques, l’historisation des changements et leur révocation immédiate.
- Les données sensibles et paiements ne sont jamais affichés en clair lorsqu’ils ne doivent pas l’être.
- Les tableaux et actions sont utilisables sur mobile et testés par rôle.

---

## Bloc 14 — Indicateurs, exports et finitions métier

Le cadrage des catégories précède l'import ; l'implémentation et le démarrage du bloc 14 exigent chacun une validation distincte. Les exports et leurs contrôles restent dans ce bloc.

### Premier incrément autorisé — prévalidation CSV, 30/11/2026

Le démarrage du bloc 14 est autorisé pour le seul validateur CSV interne, sans interface ni écriture, avec données synthétiques. Le contrat de format et d'erreurs figure dans le README. Catégorie obligatoire et globale active ; aucun rapprochement de produit, aucune création de catégorie et aucun changement de l'import actuel. Le stockage du code produit, l'aperçu complet et la confirmation restent à cadrer et à autoriser séparément. La future interface devra contrôler les droits et revalider les données à la confirmation.

Tests du validateur : 7 tests, 39 assertions. Avec la régression du bloc 6 : 20 tests, 196 assertions, sans échec. RuboCop ciblé sans infraction ; Zeitwerk réussi en test, avec l'avertissement connu sur les aperçus de mailers. Aucune migration, activation du journal ou purge des catégories, opération réelle, envoi, déploiement, commit ou push. Le bloc 12 et Brevo restent en pause.

### Deuxième incrément autorisé — code produit et attribution manuelle, 30/11/2026

Code facultatif, unique par boutique et sensible à la casse, de 1 à 100 caractères ASCII selon le format documenté dans le README. Les produits existants restent sans code ; l'attribution manuelle par une personne disposant du droit catalogue n'effectue aucun rapprochement par nom. Le formulaire et le modèle refusent la modification ou l'effacement du code attribué ; la base impose format et unicité, sans protéger contre la modification par SQL direct ou par des opérations qui contournent les callbacks. Un code supprimé avec son produit peut être réutilisé. **Une erreur de saisie n'est pas corrigeable dans cette brique : un parcours exceptionnel doit être cadré et validé séparément avant utilisation réelle.** Le prévalidateur utilise le même format ; l'import actuel, l'aperçu et la confirmation restent inchangés.

Migration appliquée uniquement à `yoo_markeet_test` local. Vérifications ciblées : 60 tests, 615 assertions, dont concurrence PostgreSQL, permissions et régressions d'import ; parcours navigateur vendeur à 375 px : 1 test, 22 assertions. RuboCop ciblé : 10 fichiers, aucune infraction ; Zeitwerk réussi en test avec l'avertissement connu sur les aperçus de mailers. Aucune donnée réelle, activation ou purge du journal catégories, migration hors test, envoi, déploiement, commit ou push. Bloc 12 et Brevo restent en pause.

### Troisième incrément autorisé — aperçu et confirmation CSV, 03/12/2026

Le parcours séparé reste fermé par défaut ; l'import historique de création reste disponible. L'aperçu chiffré et le reçu sont liés à la boutique, à l'acteur et à sa session, avec une validité de 30 minutes chacun. Toutes les pages sont requises. La confirmation revalide les autorisations et les états, bloque le lot entier en cas de conflit, et conserve les données non prévues dans le CSV. Un reçu permet le rejeu sans réécriture durant sa validité. La fin de session supprime aperçus et reçus ; le nettoyage des expirés est implémenté et testé mais non planifié ni activé.

Les sauvegardes peuvent restaurer des aperçus ou reçus devenus périmés : la procédure et ses prérequis sont décrits dans le README. Un test synthétique simule le retour d'un aperçu antérieur à une confirmation et vérifie son invalidation, mais aucun exercice réel de sauvegarde/restauration n'a été effectué. Avant utilisation réelle : validation distincte, nettoyage et supervision opérationnels, vérification des copies et des journaux, et cadrage du parcours exceptionnel de correction des codes. Ne pas confondre expiration logique et suppression physique ; aucune purge du journal des catégories n'est autorisée.

La migration a été appliquée uniquement en base de test. Vérifications ciblées : 63 tests et 445 assertions, notamment isolation, retrait de droit, expiration, rollback, restauration simulée et concurrence PostgreSQL ; navigateur mobile : 1 test et 8 assertions. RuboCop ciblé : 19 fichiers sans infraction ; Zeitwerk réussi avec l'avertissement connu sur les aperçus de mailers. Les contrôles complets de fin de fonctionnalité restent à lancer ; aucune opération sur données réelles, migration hors test, activation, envoi, déploiement, commit ou push. Bloc 12 et Brevo restent en pause.

### Objectif

Compléter les fonctions décrites dans les cahiers, dont les indicateurs et exports, une fois leurs données sources stabilisées.

### Point de reprise après contrôles — 03/12/2026

Les trois incréments autorisés de l'import (prévalidation, code persistant, aperçu/confirmation) et leurs contrôles complets sont terminés sur données synthétiques. Après la correction ciblée WebSocket : 954 tests Rails / 7 957 assertions réussis, dont les tests Action Cable ; RuboCop, Brakeman, Bundler Audit avec base actualisée et Zeitwerk réussis, avec les avertissements d'environnement consignés dans le README. Les mentions d'attente des bilans précédents restent historiques. Cela ne clôture pas le bloc 14 et n'autorise ni l'utilisation réelle ni l'activation de l'import.

La reprise se limite aux tâches déjà autorisées : elle ne vaut pas validation d'une architecture d'exports, de nouveaux indicateurs métier, de la correction exceptionnelle des codes ou de l'activation du nettoyage. Ces sujets restent à cadrer et à faire valider séparément ; les colonnes et règles comptables des documents restent soumises à l'arbitrage prévu. Aucun traitement réel, changement d'hébergement, migration hors test, envoi réel, déploiement, commit ou push n'est effectué. Journal/purge des catégories désactivés ; bloc 12 et Brevo en pause.

### Quatrième incrément autorisé — correction exceptionnelle des codes, 03/12/2026

L'autorisation ultérieure couvre le responsable réauthentifié, la réservation définitive des anciens codes et l'invalidation de tous les aperçus d'import en attente de la boutique. Le parcours est implémenté sur données synthétiques, fermé par défaut par `product_code_correction_enabled = false` : formulaire, aperçu chiffré valable dix minutes, mot de passe à la confirmation, politique propriétaire non délégable et limites de tentatives. Une même transaction écrit réservation, code et événement dédié, puis supprime les aperçus pending ; les reçus confirmés sont conservés. Le rejeu ne réécrit pas le journal et tout conflit refuse la correction entière.

La migration du registre et du journal n'a été exécutée qu'en base de test. L'attribution initiale réserve aussi son code ; un ancien code ne redevient pas disponible et les références bloquent la suppression physique d'un produit concerné. Prévalidation contextualisée et confirmation CSV refusent un code retiré ; aucun alias ni rapprochement par nom n'est ajouté. L'import historique reste inchangé et le nouvel import désactivé.

Vérifications : suite complète Rails réussie (974 tests, 8 120 assertions), puis lot ciblé final après les derniers cas et durcissements (60 tests, 383 assertions). Trois parcours navigateur mobile réussis (39 assertions), dont correction et régressions catalogue/import. Concurrence PostgreSQL réelle, rejeu, réauthentification, expiration exacte, isolation et rollback y sont couverts. RuboCop `-a` : 699 fichiers, aucune infraction ; Brakeman et Bundler Audit actualisé : aucune alerte ; Zeitwerk et `git diff --check` réussis. Avertissements d'environnement connus décrits dans le README.

Avant utilisation réelle, faire valider le dossier distinct de `MATRICE_CONSERVATION.md` : durée et point de départ du journal, gels ciblés, acteurs pseudonymisés, suppression de boutique/produit, sauvegardes et procédure de restauration. Douze mois restent une hypothèse ; aucun gel, traitement de conservation ou purge de ce journal n'est activé. Les contrôles d'hébergement, dont l'exposition Internet inconnue de `/cable`, restent des préalables à tout déploiement. Exports et nouveaux indicateurs attendent un accord séparé ; journal/purge des catégories désactivés, bloc 12 et Brevo en pause. Aucun envoi réel, migration hors test, déploiement, commit ou push.

### Cinquième incrément autorisé — export CSV vendeur des commandes

Fonction fermée par défaut, réservée aux essais synthétiques : fichier privé pour la boutique sélectionnée, trois colonnes (numéro, date de création, statut), sans identité client, montant ni détail. Période par défaut : 30 jours calendaires de Paris, maximum 90 ; 5 000 commandes maximum, au-delà refus explicite. Les commandes anonymisées sont exclues. Responsable ou collaborateur muni simultanément des droits `exports` et `orders` ; scope et autorisation individuelle `SellerOrderPolicy` réutilisés.

Le téléchargement revalide acteur, session, boutique, permissions et commandes sources. Fin de session, changement de contexte, retrait puis réattribution d'un droit, anonymisation ou suppression d'une source rendent le fichier entier inaccessible. Expiration logique à 24 heures ; nettoyage physique et restauration sont préparés mais **non planifiés ni activés pour utilisation réelle**, qui reste conditionnée à la validation distincte du nettoyage, de sa surveillance et des sauvegardes. Le journal de génération distinct ne contient ni fichier ni données de commande ; son cycle de vie et ses références d'acteurs doivent être revus avant activation. Format et procédure détaillés dans le README.

À cette étape historique, la migration a été exécutée uniquement en base de test et le PDF n'était pas inclus ; voir l'incrément PDF ultérieur. Import et correction de codes restent désactivés ; aucune opération réelle, activation de purge, migration hors test, envoi, déploiement, commit ou push.

### Sixième incrément autorisé — CSV des fiches professionnelles actives

Périmètre validé : quatre colonnes (identifiant interne, nom professionnel, référence facultative, date de création), fiches non archivées uniquement, sans filtre temporel, plafond de 5 000 et refus intégral au-delà. Aucun contact, adresse, condition commerciale/de paiement, instruction ou donnée de commande. Le CSV n'est pas anonyme ; les champs texte sont préfixés par une apostrophe contre les formules de tableur et importés comme texte.

Verrou distinct fermé par défaut. Responsable ou collaborateur avec `exports` **et** `professional_customers` ; scope existant et policy fiche par fiche, sans accès supplémentaire groupe/plateforme, boutique fermée refusée. Le socle session, permissions, livraison HTTP privée et nettoyage physique est partagé avec l'export commandes ; données temporaires, journal minimal et autorisations restent propres au domaine.

Durée maximale de 24 h ; téléchargement lié à acteur/session/boutique/version du contexte, avec revalidation des droits et versions des sources. Modification, archivage ou suppression d'une fiche source rendent l'ancien fichier indisponible. Upload validé avant finalisation en base et nettoyage du fichier staged sur rollback ; panne/crash et fichiers orphelins demandent surveillance/rapprochement avant activation.

Vérifications synthétiques : 51 tests ciblés avec régression commandes, 318 assertions ; deux parcours CSV mobiles, 13 assertions ; suite Rails complète, 1 022 tests et 8 427 assertions, sans échec ni erreur. RuboCop complet (726 fichiers), Brakeman, Bundler Audit avec base actualisée et Zeitwerk réussis ; avertissement existant sur les previews mailers hors eager loading.

Migration en base de test uniquement, essais synthétiques. Nettoyage non planifié, journal sans purge, surveillance et sauvegardes/restaurations soumis à validation distincte avant usage réel. Les deux exports, l'import et la correction restent désactivés ; `/cable` reste à vérifier avant déploiement. Aucun envoi réel, opération réelle, migration hors test, déploiement, commit ou push.

### PDF vendeur commandes et fiches professionnelles

Choix CSV ou PDF à chaque demande, sans extension des données, droits, filtres ni limites existants. Police DejaVu Sans embarquée ; caractères non pris en charge refusés explicitement, sans suppression ; préfixe de protection tableur conservé uniquement en CSV. Livraison privée PDF binaire, journal indiquant le format et mêmes revalidations, verrous, expiration à 24 h et rollback. Aucun nettoyage ou export réel activé ; la conservation des journaux, les sauvegardes et la surveillance restent à valider.

La migration du journal a été appliquée uniquement dans une nouvelle base synthétique isolée. Mesures uniques à 5 000 lignes : commandes 8,829 s, 304 pages, 1 834 685 octets et pic processus 231 884 Kio ; fiches 13,805 s, 455 pages, 4 360 539 octets et 229 372 Kio. Les pics incluent initialisation et lecture PDF ; environnement et périmètre dans le README. Aucun seuil utilisateur ni conclusion de capacité ; contention sous verrous à évaluer. Aucun contrôle visuel revendiqué.

Vérifications ciblées : 65 tests et 454 assertions sans échec, couvrant notamment les deux formats, révocations, journal/rollback, concurrence, plafonds, caractères et multipages ; RuboCop ciblé sur 15 fichiers sans infraction. La suite complète n'a pas été relancée pour cet incrément.

### Prérequis communs des exports — lot 1 autorisé sur données synthétiques

Finalisation des fichiers commune aux deux domaines : upload avant `ready_at` et journal, suppression du fichier préparé sur rollback, refus explicite d'un fichier manquant. Migration nullable de `ready_at` sur commandes sans backfill ; aucun export existant régénéré ou modifié.

Nettoyage derrière `private_export_cleanup_enabled = false`, distinct des deux verrous d'export fermés. Passage borné à 500 candidats par domaine, curseur rotatif, verrou consultatif PostgreSQL inter-workers et verrous des lignes. Un fichier en erreur reste pour reprise sans empêcher le traitement des suivants ; le résultat partiel est persisté puis signalé comme échec, jamais succès complet.

Une ligne de métriques courantes par domaine, sans acteur ni contenu exporté : derniers début/fin/succès intégral du lot, compteurs de suppressions/échecs/en attente, date du plus ancien dû, durée et nombre de passages suivant un échec. Alertes applicatives à 15 minutes de retard ou sans succès, échec partiel et état non initialisé. Planification toutes les 5 minutes uniquement commentée ; raccordement des alertes et surveillance externe du scheduler/monitor restent à valider en exploitation.

Vérifications : 63 tests ciblés et 414 assertions ; deux parcours mobiles, 13 assertions ; suite Rails complète, 1 034 tests et 8 523 assertions sans échec/erreur/ignoré. RuboCop complet (733 fichiers), Brakeman, Bundler Audit actualisé, Zeitwerk et contrôle du diff réussis. Aucun nouveau job de nettoyage/monitoring présent dans les entrées récurrentes actives.

Tests et migrations exécutés dans une nouvelle base locale dédiée et un stockage de test distinct, sans modifier/supprimer les données existantes. Les lots 2 (inventaire/rapprochement des orphelins), 3 (sauvegardes/restaurations), décisions de conservation et activation réelle restent en attente. Aucun inventaire, nettoyage/restauration réel, journal supplémentaire de conservation ou purge n'est activé ; `/cable` reste un contrôle avant déploiement. Aucun déploiement, commit ni push.

### Prérequis communs des exports — lot 2 diagnostique autorisé sur données synthétiques

Service en lecture seule, sans migration, route, planification, registre ou rapport persistant. Verrou distinct fermé par défaut ; refus hors environnement test même avec verrou ouvert. Service Disk privé dédié aux fixtures synthétiques, racine explicitement isolée ; aucun changement du stockage de génération de l'application ni déplacement de fichiers existants.

Contrôle des références des deux domaines et inventaire physique du seul espace dédié. Références sur les autres services exclues sans accès à leur stockage ; anciens objets sans métadonnées non attribuables. Attribution boutique uniquement par chaîne export/attachement/blob/service vérifiée, jamais par nom/extension/âge. Pas de lecture du CSV ; symlinks et chemins inattendus refusés. Double observation pour signaler les changements concurrents, sans prétendre à un snapshot atomique.

Rapport mémoire complet/partiel/échec, observations opaques et erreurs neutralisées. Orphelins candidats sans boutique connus comme tels, objets récents/transitoires, accès refusé et inventaire incomplet explicitement signalés ; jamais assimilés à une absence globale d'orphelins. Lots SQL de 500, plafond de 10 000 observations, 30 000 entrées parcourues et budget coopératif de 30 secondes, sans reprise automatique. Grâce d'une heure pour les objets récents.

Zéro suppression, invalidation, réparation, écriture métier ou changement des métriques de nettoyage pendant le diagnostic. Tests uniquement en nouvelle base et stockage isolés. Registre durable, rapports conservés, habilitations d'exploitation/hébergement, toute suppression opérationnelle, restauration réelle et activation restent en attente ; exports et nettoyage fermés. Aucun inventaire réel, exploration du stockage général/sauvegardes/hébergement, déploiement, commit ni push.

Vérifications : 55 tests ciblés avec régression exports/nettoyage, 373 assertions ; suite Rails complète de 1 055 tests et 8 636 assertions, sans échec/erreur/ignoré. RuboCop complet (736 fichiers), Brakeman, Bundler Audit actualisé, Zeitwerk et contrôle du diff réussis. Aucun nouveau schéma ni migration ; aucune programmation du diagnostic.

### Prérequis communs des exports — lot 3 autorisé sur données synthétiques uniquement

Helper de test fermé sans consentement explicite et hors Rails test, sans nouveau code de production, migration ou planification. Source et destination PostgreSQL locales neuves à noms aléatoires, stockage privé temporaire possédé par l'exercice ; aucun paramètre permettant de viser une base, racine ou sauvegarde existante. Vérification du nom/socket/commentaire de propriété de la base, du marqueur/inode de la racine et des adaptateurs test avant les phases ; refus de nettoyage si propriété incertaine.

Deux boutiques synthétiques, quatre exports des deux domaines expirés/non expirés, sessions, données métier, journaux, métriques historiques et média non exporté. Sauvegarde PostgreSQL custom et fichiers locaux avec manifeste SHA-256/versions/schéma en mémoire ; comparaison source avant/après et restauration dans une destination vide sans remplacement. Invalidation des deux domaines dans une transaction avant suppression ciblée, avec refus des anciens téléchargements ; aucune ouverture des verrous applicatifs hors sondes confinées au subprocess synthétique. Suppression via le socle existant, blobs partagés/dérivés refusés, garde Disk et verrou local contre deux suppressions concurrentes.

Échec explicite et arrêt pour archive corrompue/invalide, fichier manquant ou symlink, destination occupée, propriété perdue, panne stockage et partage de blob. Une restauration non vérifiée ne permet ni invalidation/suppression ni réutilisation de sa destination partielle. Reprise demandée explicitement dans les tests, invalidation déjà commitée conservée. Intégrité finale : source inchangée, zéro export restauré, données/journaux/métriques et média conservés. Nettoyage uniquement des bases et racine créées par l'exercice.

Vérifications : 85 tests ciblés et régressions exports/nettoyage/diagnostic, 538 assertions ; suite Rails complète de 1 062 tests et 8 678 assertions sans échec/erreur/ignoré. RuboCop complet (739 fichiers), Brakeman, Bundler Audit actualisé, Zeitwerk et contrôle du diff réussis ; avertissements existants non masqués.

Limites : aucune sauvegarde/restauration réelle, validation hébergement/object storage/PITR, arrêt coordonné multi-instance, reprise scheduler/queues/cache/cable ou décision juridique de conservation/gels. Métriques de succès restaurées historiques, pas preuve de reprise. Exercice opérationnel, durée/destruction des copies et journalisation requièrent un accord distinct. Exports, nettoyage et diagnostic restent fermés ; `/cable` à vérifier avant tout déploiement. Aucun envoi réel, migration hors test, déploiement, commit ni push.

### Décision de cadrage — indicateurs vendeur sans fichier persistant, 04/12/2026

Pour les seuls indicateurs vendeur déjà définis, le client valide une exception à la conservation des fichiers pendant 24 heures : chaque demande autorisée recalcule un instantané cohérent et daté de la boutique sélectionnée ; les CSV et PDF de cet instantané sont générés en mémoire et remis ensemble dans une archive unique, sans fichier d'export persistant côté serveur ni réutilisation d'un ancien fichier. Une demande ultérieure produit un nouvel instantané et peut donc donner d'autres valeurs. Aucune garantie de suppression des copies déjà téléchargées n'en découle.

La session, la boutique et les droits sont revalidés à chaque demande ; les permissions et policies propres à chaque bloc s'appliquent. Les lignes non autorisées sont omises et une demande sans ligne autorisée est refusée avec un message explicite. Aucun nom de boutique ni détail métier n'est inclus. La génération est journalisée sans contenu exporté ; l'architecture du journal et sa conservation restent à valider.

Cette décision ne modifie pas les règles des autres exports, notamment leur expiration à 24 heures, et n'autorise aucun export plateforme. Elle ne constitue pas une autorisation d'implémentation ou d'utilisation réelle. Exports réels, nettoyage et diagnostic restent fermés ; conservation et sauvegardes attendent leurs validations distinctes. Aucun déploiement, commit ni push ; `/cable` reste à vérifier avant mise en ligne.

### Implémentation autorisée — export des indicateurs vendeur

L'export CSV/PDF est généré en mémoire à chaque demande, dans un seul ZIP, sous droits et scopes du tableau. La transaction `READ COMMITTED` verrouille acteur, session puis boutique, revalide les permissions sans cache, exécute une seule requête pour les compteurs et garde les verrous jusqu'au commit du journal minimal. Les rubriques non autorisées sont omises ; sans indicateur accessible, la demande est refusée. La migration du journal est réservée à une base synthétique de test ; aucun fichier serveur ni objet Active Storage n'est créé.

Le drapeau reste fermé par défaut. La durée de conservation et le cycle de vie du journal, les sauvegardes et l'utilisation réelle restent soumis à validation séparée ; aucun nettoyage ou diagnostic n'est activé. Aucun déploiement, commit ou push.

### Travaux

- **Exports vendeur commandes/fiches : interfaces raccordées au pipeline uniquement sous les trois gardes, toutes fausses par défaut.** POST existants → admission/303 → nouvelle route GET de statut attente/échec/prêt, I18n française sans détails source ni objet staged. Saturation boutique/globale explicitement 429, demande invalide 422. Registre exports + policy du domaine ; tenant/acteur/session/boutique/version et identités des permissions revalidés sous verrous. URL de téléchargement existante également fermée pour un fichier asynchrone si une garde est retirée. Si une garde async est fausse, création/téléchargement des fichiers synchrones conservent leur comportement. Refresh Turbo Frame manuel, sans polling/scheduler ; consultation bornée 30/min/acteur, génération toujours 5/h. Statut prêt vérifie métadonnées/publication/expiration ; les sources sont revalidées au téléchargement, qui peut alors refuser.
- Admission et outbox tenantée commitent ensemble ; deux créneaux globaux durables, unicité du créneau occupé et d'une admission active par boutique. Seule la création async évite l'ancienne transaction HTTP extérieure ; garde de contexte session/tenant conservée, admission propriétaire de sa transaction avec vérifications répétées sous verrous. Relais redondants bornés, adapter Solid Queue réel et base effectivement distincte vérifiés ; délai de dispatch d'une minute puis enqueue hors transaction métier. Échec/ack perdu autorise une nouvelle enveloppe uniquement tant qu'aucun claim durable n'existe. Relais/scheduler non activés ; s'ils ne démarrent jamais, les créneaux restent indisponibles et l'état demeure attente sans délai garanti.
- Claim atomique unique par admission, token propriétaire et fencing distincts. Tout doublon, y compris après crash ou job bloqué, refuse de lancer un second rendu. À chaque capture/staging/publication : tenant et `Current` reconstruits, session/boutique/version capturées comparées explicitement, identités des permissions continues revalidées. A→B→A et logout refusés. Capture cohérente `REPEATABLE READ` sous verrous, instantané daté en mémoire seulement ; CSV/PDF rendus synchroniquement hors transaction/verrous sources. Publication fraîche `READ COMMITTED`, policies/sources revalidées avec règles commandes vs fiches ; fichier privé, références, journal minimal, claim publié et libération du créneau commitent ensemble. Expiration 24 heures après publication.
- **Sécurité avant disponibilité : seul le même worker peut finaliser.** Après retour/levée du rendu synchrone fixe (ou avant tout début), un échec certain peut être clôturé : transaction verrouillant admission puis claim, contrôle boutique/owner/fencing/absence publication, `failed_at`/classe d'échec et libération atomiques. Logout, révocation/source/glyphe et erreurs synchrones connues du journal sont couverts. Le claim reste irréversible ; aucun doublon ne rend à nouveau, seule une nouvelle demande autorisée capture de nouvelles sources. Identité processus/thread/connexion/backend et nonce PostgreSQL doivent correspondre avant et pendant la clôture ; un reset peut conserver l'objet Ruby, donc son identité seule ne suffit pas. Continuité aussi contrôlée avant staging/publication et dans la publication.
- **Incertain ≠ certain :** erreurs inconnues, timeout ou cause DB, perte/reset de connexion, upload ambigu, rendu bloqué/crash conservent le slot ; pas de bail, heartbeat, reprise automatique ni suppression de blob. Pré-claim désactivé, relais absent ou preuve d'exécution non établie restent bloquants. Rollback de clôture conserve slot/ancien claim. Un ACK de COMMIT perdu ne prouve pas rollback : la base autoritative peut avoir l'ancien état ou le couple échec/libération atomiquement commité, toujours après arrêt prouvé du rendu. Ne pas annoncer un slot retenu après commit déjà réalisé. Preuve de mort/procédure manuelle toujours hypothétiques ; renderer détaché, replay transparent de session, SQL privilégié, migration destructive ou failover/restauration avec perte sont hors garantie.
- **Option A — expérience de clôture uniquement synthétique :** prototype hors dépôt sur base PostgreSQL neuve `template0` attestée et stockage privé isolé, jamais branché à l'application réelle. Une transaction expérimentale verrouille admission puis claim, contrôle boutique, propriétaire, fencing et absence de publication, et associe marqueur d'échec, libération et journal dédié ; une répétition constate la clôture déjà journalisée. Huit tests, 78 assertions, aucun échec ni erreur : preuve absente ou incohérente refusée, rollback avant/après journal et erreur SQL, clôtures concurrentes, publication concurrente ou obsolète refusée, admission nouvelle avec nouvelle capture, et upload ambigu conservé. Le journal dédié était une table expérimentale dans la seule base de test, pas une migration ni un journal opérationnel validé.
- **Blocage de reprise :** la « preuve » du prototype est injectée par le test sous forme de booléens ; elle ne prouve aucun arrêt réel. Une preuve mensongère permet une clôture alors qu'un upload est encore actif : celui-ci termine ensuite, même si sa publication est refusée par le fencing. Un essai local distinct confirme qu'une écriture déjà transmise peut aboutir après la terminaison du producteur ; il ne démontre aucune garantie de Render ou d'un stockage objet. Le schéma actuel n'identifie pas durablement tous les processus et uploads pour une attestation exhaustive, et aucune preuve indépendante de leur arrêt n'est disponible ici. Donc aucune clôture ni réaffectation opérationnelle ; aucun objet douteux supprimé ; pas de reprise basée sur un délai. Identification, preuve indépendante, drainage sync/async, journal, restauration et procédure de reprise restent à concevoir et valider avant usage réel ; cas sans claim et ACK de commit perdu non couverts par ce prototype.
- Staging privé attribué à la boutique via claim/blob/clé avant upload ; configuration `public?` refusée (ne prouve pas les ACL réelles de l'hébergement). Échec upload/journal laisse un objet privé suivi et non téléchargeable plutôt qu'une suppression incertaine. Aucun rapprochement/suppression opérationnelle d'orphelins, nettoyage réel ou purge des admissions/claims/journaux activé. Téléchargements existants inchangés, revalidation et refus d'un fichier absent conservés.
- Migrations et tests sur deux nouvelles paires de bases PostgreSQL locales aléatoires `template0` (métier/queue distinctes), ownership/comment attestés avant/après, Disk/cache/logs isolés et auto-recréation Rails désactivée. **Palier précédent : 45 tests, 355 assertions**, zéro échec/erreur/ignoré : logout avant rendu, révocation pendant rendu, glyphes/journal après arrêt, rollback après mise à jour du slot, timeout/erreur inconnue/cause DB, reset sans erreur et backend réellement terminé pendant processus vivant puis reset/logout, en plus des exclusions multi-process, fencing, queue, champs des exemples et expiration existants. La première passe a détecté l'identité d'objet insuffisante lors d'un reset ; corrigée puis revalidée. Bases et seuls stockages possédés nettoyés après déconnexion/attestation. Résultats antérieurs : 38/281 pipeline, 68/535 avec workflows existants (pas encore relancés à ce palier). RuboCop ciblé sur les trois Ruby modifiés ; aucun contrôle complet.
- **Palier précédent de journalisation : 78 tests, 648 assertions**, zéro échec/erreur/ignoré, quatre fichiers async/admission et workflows commandes/fiches. L'erreur de clôture est signalée séparément par `seller_export_async.finalization_failed error=<classe>`, sans message, cause, backtrace, acteur ni token ; test dédié des deux lignes exactes, non-divulgation, créneau conservé et doublon refusé. Passes sur nouvelles paires métier/queue `template0` attestées, Disk/cache/logs isolés, puis seuls objets possédés nettoyés après déconnexion/attestation. RuboCop ciblé sans infraction ; aucun test global.
- **Dernier palier interfaces : 110 tests, 1 088 assertions**, zéro échec/erreur/ignoré : quatre services, trois fichiers contrôleurs et registre d'accès. TDD rouge initial 200 synchro contre 303 attendu ; quatre formats via POST/attente/relais manuel/job réellement sérialisé en queue distincte/prêt/téléchargement HTTP, saturation globale/boutique, replis synchrones des deux domaines pour chaque combinaison de gardes, acteur/tenant/session/A→B→A, ownership client ignoré, logout/révocation/regrant, journal/objet staged non servi, sources/expiration exacte ; exclusions multi-process/crash/fencing existantes relancées. Index partiel claim `(shop_id, published_export_id)` pour contrôle de provenance, migré/attesté exclusivement sur base neuve ; `db/schema.rb` version/index alignés sur le dump Rails en mémoire de cette base. RuboCop neuf Ruby liés sans infraction. Nouvelle paire `template0` et tous stockages/cache/logs isolés, propriété attestée puis seuls objets créés nettoyés. Aucun scheduler, activation réelle, test global ni données existantes touchés.
- **Mesure antérieure du 7 décembre, avant clôture/logging :** quatre exports de 5 000 lignes, 70 000 champs sérialisés exacts, ordre/multiplicité ; anciens temps uniques conservés dans le README, distincts du scénario HTTP final ci-dessous, pas des échantillons supplémentaires d'une même série.
- **Comparaison intégrale répétée sur code final, index compris, via interfaces HTTP :** 4 × 5 000 lignes, **70 000 champs sérialisés exacts**, ordre/multiplicités des lignes et champs comparés à des sources SQL indépendantes ; accents, références formule/zéros initiaux, doublons, dates ex aequo/non chronologiques et longues chaînes. PDF : 304/409 pages, 1 713 continuations et 152/247 frontières de pages divisant des fiches vérifiées ; 715 nulls et 715 vides aux positions blanches, **type d'origine indistinguable en PDF**. POST/303, attente, relais manuel, job Solid Queue sérialisé/base distincte exécuté via ActiveJob, prêt/lien et téléchargement HTTP révalidé. Temps uniques HTTP admission/attente/relais/worker/prêt/download/comparaison dans le README (workers 4,403 / 9,622 / 4,537 / 12,854 s ; premier rendu de page inclut chargement initial des vues). Code final fingerprint `826a94deb87adb1a8604825f9675ae40a0f4797d4869a3faec1ad58d29d5f56a` et sources inchangés avant/après. Encore une paire neuve métier/queue `template0` et stockages/cache/logs isolés attestés, seuls objets possédés nettoyés. **Ni daemon/scheduler, ni p99, ni capacité/débit concurrent/recette production**.
- Ces preuves ne valident pas la capacité en production (5 000 reste provisoire), le démarrage/relais/supervision multi-hôte, failover/restauration sans perte, confidentialité et conservation des stockages/logs/sauvegardes, ni la procédure de reprise/cleanup. Interfaces raccordées sous gardes, mais les deux gardes asynchrones, celles des domaines et le nettoyage restent faux ; aucun indicateur/export plateforme, données existantes, déploiement, commit ou push modifié. Ouverture réelle toujours conditionnée à la validation d'exploitation.
- Plafonds durables propres au candidat **asynchrone**, pas au repli synchrone conservé. Changement de gardes à chaud avec rendus actifs sur l'autre voie : plafond physique partagé non démontré ; pas de drainage/reprise ni transition rolling implémentés. Toute activation/désactivation réelle doit attendre une preuve indépendante de fin/drainage des rendus concernés.
- Avant toute ouverture : tests multi-process réels de saturation, perte de connexion pendant rendu actif, arrêt/crash et reprise, fencing, relais indisponible puis relancé, permissions/session/sources, échec du journal et intégralité CSV/PDF. Le seuil de 5 000 reste provisoire ; seuls des bases synthétiques neuves attestées et stockages isolés sont autorisés pour migrations et essais.
- Protocole de performance à conduire séparément : au moins 200 mesures par scénario et plusieurs séries, en traitant le p99 comme **indicatif** à cet effectif, avec nombre d'essais, dispersion, maximum et échecs. Comparer tous les champs et toutes les lignes aux sources synthétiques pour chaque domaine et format, sans normalisation masquant une perte ; mesurer séparément l'attente et la détention des verrous, la latence et la mémoire sous concurrence. Aucune capacité ni aucun plafond de production n'est validé par les tests fonctionnels.
- Ajouter les indicateurs vendeur et plateforme ; permettre l’export des commandes, clients, documents et indicateurs dans un format compatible avec Excel et en PDF. Réserver les fichiers générés à une session autorisée, les supprimer automatiquement 24 heures après génération et permettre une nouvelle génération sur demande autorisée, sauf pour les indicateurs vendeur générés sans fichier persistant selon la décision ci-dessus.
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
- Pour les exports avec fichier persistant, les tests vérifient qu’il n’est accessible qu’à une session autorisée, qu’il est supprimé après 24 heures et qu’il peut être régénéré par une nouvelle demande autorisée. Pour les indicateurs vendeur, les tests vérifient l'absence de fichier serveur persistant, le recalcul et la revalidation à chaque demande, ainsi que l'identité de l'instantané dans le CSV et le PDF remis ensemble.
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

### Référence locale — listes vendeur, 04/12/2026

Analyse sur données synthétiques, dans une nouvelle base de test supprimée après l'exercice. Cinq listes ont été mesurées en page 1 avec 1 000 enregistrements (1 001 pour les points de remise), après deux requêtes de chauffe et sur six rendus par mesure :

| Liste | Requêtes SQL non cachées | Temps total médian | Temps SQL médian |
|---|---:|---:|---:|
| Produits | 24 | 52,4 ms | 10,2 ms |
| Stock | 25 | 46,2 ms | 10,7 ms |
| Commandes | 19 | 34,8 ms | 6,6 ms |
| Clients professionnels | 23 | 42,5 ms | 9,1 ms |
| Points de remise | 23 | 38,7 ms | 8,2 ms |

Comptage hors requêtes de schéma et de transaction. Pages de 20 lignes : pages 1, 2 et 50 sans chevauchement dans les jeux testés ; dernière page des points de remise avec une ligne. Nombre de requêtes stable entre une et vingt lignes : aucun N+1 observé dans ces scénarios. Des requêtes sur utilisateur, session et boutique se répètent ; leur utilité et leurs verrous de sécurité n'ont pas été remis en cause par cette mesure.

Référence indicative pour la recette globale : mesures locales séquentielles, sans réseau ni navigateur, sans seuil de lenteur défini, ne couvrant ni les autres listes ni la charge, les accès collaborateurs et la concurrence. Elles ne démontrent ni capacité cible ni performances en production. Pas de correction, index ou ajout de tests autorisé à cette étape. Au bloc 15, choisir les seuils et scénarios adaptés, y compris isolation, permissions et pagination, puis mesurer sur une cible autorisée ; toute modification nécessite un accord distinct.

### Travaux

- Exécuter les tests automatisés, tests système retenus, lint et audits de sécurité/dépendances.
- Effectuer une recette par rôle couvrant le périmètre V1 retenu à partir des quatre cahiers, sans exiger les fonctionnalités reportées.
- Vérifier l’isolation entre deux tenants et les tentatives d’accès non autorisé.
- Vérifier les transactions et scénarios concurrents de stock/commande.
- Vérifier les emails, jobs, médias, locales, logs, erreurs et comportements de reprise.
- Examiner les lacunes de preuve acceptées à la clôture du bloc 13 : combinaisons routes/permissions et refus sans modification métier, anciens et nouveaux messages après révocation, et parcours clavier/mobile au-delà des exemples déjà testés. Déterminer les vérifications complémentaires nécessaires sans présenter les preuves existantes comme exhaustives.
- Examiner la couverture des dépendances JavaScript non auditées par Importmap Audit et l'avertissement Zeitwerk sur les aperçus de mailers ; réaliser la recette d'accessibilité et NVDA après le design final.
- Rendre les seeds idempotents avec des données réalistes non sensibles si ce jeu est requis.
- Documenter installation, configuration, migrations, sauvegardes, tâches d’exploitation et déploiement.
- **Préalable obligatoire à tout déploiement : exposition Internet de `/cable` non déterminée.** L'absence de domaine connu ne prouve pas une absence d'exposition. Identifier l'hôte cible et les règles effectives du proxy/ingress/pare-feu, vérifier le routage WebSocket et les contrôles d'accès par des vérifications non offensives séparément autorisées, puis consigner les preuves pour cette configuration. Sans accès ou preuve, le contrôle reste ouvert ; les correctifs de dépendances ne le remplacent pas. Toute modification d'hébergement reste soumise à accord distinct.
- Corriger les défauts de ce périmètre avant la livraison ; ne pas masquer un échec par un fallback silencieux.

### Critères de clôture

- Les critères de recette validés par le client sont satisfaits.
- Les vérifications automatisées convenues passent et les exceptions éventuelles sont documentées et acceptées.
- La procédure de déploiement et d’exploitation est testable.
- Le client valide la livraison.

#### Critères bloquants de la recette Render — report approuvé du bloc 12

Sur une préproduction Render isolée, après validation de l'ensemble du site par le client et le porteur du projet et autorisation de provisionnement : données synthétiques uniquement, révision testée identifiée, preuves expurgées et résultats consignés. Aucun provisionnement, coût ou déploiement avant ce feu vert. Tout échec ou preuve manquante bloque la production jusqu'à correction et rejeu réussi.

| Critère | Réussite attendue |
|---|---|
| Proxy | Requêtes normales et en erreur corrélables ; aucun marqueur privé dans les journaux du proxy ni de ses intermédiaires configurés, y compris pour les URL, en-têtes et corps. |
| APM | Traces et erreurs corrélables ; aucun marqueur privé dans les attributs, paramètres SQL, corps ou secrets collectés par les outils réellement configurés. |
| SMTP | TLS vérifié ; acceptation relais et remise dans une boîte synthétique prouvées séparément. Refus et coupure après `DATA` distingués ; aucune relance automatique d'un résultat incertain et rapprochement audité sur preuve externe. Reprise des jobs en attente sans doublon. |
| ClamD | Service joignable par le réseau privé uniquement ; signatures à jour. Fichier sain libéré après analyse, EICAR refusé, indisponibilité traitée sans résultat sain ; pièce non consultable avant validation ni après rejet. |
| Accessibilité sur cible | Sur mobile et ordinateur, les parcours concernés restent utilisables au clavier et au lecteur d'écran dans les pages effectivement servies ; focus, libellés, erreurs, contraste et zoom conformes aux critères convenus, sans défaut bloquant. Les tests possibles sur les interfaces locales restent au bloc 12. |
| Charge sur cible | Profil et budgets chiffrés approuvés avant l'essai. Depuis un client distinct, vérifier débit, latences, taux d'erreur, délai des files et ressources ; seuils respectés, aucune fuite ni émission en double, retour des files au niveau nominal après la pointe. |

Le double feu vert préalable au premier déploiement ne vaut ni validation de cette recette ni autorisation de production. La production exige la réussite de la recette puis l'accord explicite du porteur du projet. Ce report n'inclut pas l'essai réel Twilio.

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
