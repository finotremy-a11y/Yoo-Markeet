# Suivi des arbitrages de cadrage — YooMarkeet V1

Ce registre complète le [plan de développement](./PLAN_DEVELOPPEMENT.md). Le client a approuvé le bloc 0, le bloc 1 et le plan complet. Il récapitule les décisions acquises et les deux contrôles finaux encore reportés (juridique et comptable), à réaliser juste avant la livraison et la mise en production.

## A. Décisions validées

1. **Motifs de refus d’une commande** — Cinq motifs sans sous-motifs bloquants en V1 : stock insuffisant/rupture, produit ou service indisponible, erreur de prix/catalogue, problème de préparation/remise, autre avec explication facultative. Le motif est communiqué à l’acheteur concerné et historisé ; le refus effectif libère le stock.
2. **Permissions des collaborateurs vendeurs** — Droits détaillés par action, refusés par défaut et limités à la boutique ; couvrir catalogue, stock, commandes, livraisons, messagerie, règlements, exports et collaborateurs. Le responsable principal gère les accès ; aucun privilège de groupe ou de plateforme.
3. **Unités et quantités** — Quantités représentées en décimal exact à trois décimales au maximum ; liste contrôlée d’unités, minimum et pas validés, refus sans arrondi et sans conversion automatique en V1. Montants en centimes.
4. **Architecture multi-tenant** — Boutique comme tenant des données métier qui lui appartiennent ; comptes, sessions et paramètres plateforme globaux. Tenant établi côté serveur, scopes et policies Pundit, tests d’accès croisés et d’IDOR.
5. **Transitions métier** — Diagrammes distincts pour commandes, demandes vendeur, livraisons, factures/brouillons et groupes ; documenter pour chaque transition les rôles autorisés, préconditions, historique, notifications et effets sur le stock.
6. **Validation du cadrage** — Maxime Marty est désigné comme administrateur global et responsable des validations métier, de la recette, de la sécurité et des données personnelles. La revue finale du bloc 0, son approbation explicite, l’approbation du bloc 1 et celle du plan complet sont acquises. La revue juridique et de protection des données est reportée au contrôle final pré-livraison.
7. **Récupération manuelle d’un compte ordinaire** — Procédure documentée, responsables habilités et approbateur des cas sensibles ; preuves définies par le client dans cette procédure, collecte minimisée et trace de décision privilégiée.
8. **Continuité et récupération de l’administration globale** — Aucun remplaçant n’est désigné pour le moment et le compte de Maxime Marty ne doit pas être partagé, y compris avec sa conjointe. Si un remplaçant devient nécessaire, le client définira une procédure distincte avant l’attribution de droits. La récupération sécurisée de l’accès au compte nominatif de Maxime reste à prévoir pour la production.
9. **Conservation des données** — La matrice par catégorie, ainsi que les durées et exceptions de conservation, sont validées par le client. Les appliquer telles quelles ; ne pas leur substituer de nouvelles durées.
10. **Revue juridique et données personnelles** — Contrôle final reporté à la toute fin du projet, juste avant livraison et mise en production : mentions, bases/règles de consentement promotionnel, droits des personnes et journaux d’hébergement/services tiers.
11. **Comptabilité** — Contrôle comptable reporté à la toute fin du projet, juste avant livraison et mise en production ; factures générées avant validation identifiées comme brouillons.

## B. Actions restantes

- Continuer la réalisation bloc par bloc conformément au plan approuvé ; les blocs 0 et 1 sont fermés.
- Le client désigne les personnes/fonctions habilitées à traiter les récupérations ordinaires et à approuver les cas sensibles. Le compte administrateur de Maxime n’est pas partagé ; aucun remplaçant n’est défini pour le moment.
- Prévoir avant production une récupération sécurisée de l’accès au compte nominatif de l’administrateur global. Si un remplaçant devient nécessaire, définir une procédure distincte et les preuves acceptables avant de lui attribuer des droits ; aucune preuve précise n’est présumée.
- Appliquer en conception et développement la matrice de conservation, les durées et les exceptions déjà validées.
- À la toute fin du projet, juste avant livraison et mise en production, effectuer les contrôles juridiques/données personnelles et comptables ; maintenir les documents comptables comme brouillons jusque-là.

## B bis. Prérequis de mise en production (validés par le client)

- Procédure écrite, personne/fonction habilitée et preuves acceptables pour la récupération assistée des comptes ordinaires sans facteur préétabli ; le code livre uniquement le garde-fou et un point d’entrée de demande d’assistance, sans preuve codée.
- Procédure de récupération du compte de Maxime Marty (personne de confiance désignée) en cas de perte de la passkey et des codes.
- Hôte de production (`APP_HOST`), configuration SMTP, hôte ClamAV réel remplaçant l’hôte d’exemple et vérification dans cet environnement.
- Vérification que l’hébergeur et les services tiers n’enregistrent pas d’adresses IP.
- Matrice de conservation (MATRICE_CONSERVATION.md) : durées validées par le client le 12/11/2026 ; il reste la revue juridique finale.

## B ter. Critères du bloc 3 reportés aux blocs qui créent le domaine

Report validé par le client ; chaque critère devient un critère de clôture du bloc cible. Le bloc 3 peut être clôturé sans eux.
- Accès aux conversations, groupes et commandes ; permissions groupe : blocs 7, 10 et 12.
- Panier et invitations dans la purge à 30 jours : blocs 7 et 10.
- Commandes en cours et mise en attente de fermeture : bloc 7.
- Transfert de rôle, acceptation du remplaçant, collaborateurs : blocs 5 et 10.
- Fermeture de compte et conversations/pièces jointes : bloc 12.

## C. Règles déjà validées à conserver comme référence

- Invitations de groupe : une par destinataire/groupe sur 24 h, cinq par administrateur sur 24 h ; révocation possible à tout moment.
- Exports : accès autorisé seulement, suppression automatique après 24 h, régénération sur nouvelle demande autorisée.
- Pièces jointes : inaccessibles avant analyse anti-malware saine ; suppression et refus en cas de détection ou d’échec.
- Commandes : rappel après 24 h, réponse de la boutique sous 48 h ; aucune annulation ou libération automatique du stock sans décision.
- Les paiements en ligne, abonnements et espace fournisseur sont hors V1.
