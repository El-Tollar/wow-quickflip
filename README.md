## Installation ultra-rapide
Le plus simple est de dire à ton assistant IA (Claude / Antigravity) :
> *"Installe https://github.com/El-Tollar/wow-quickflip dans mon WoW Forever local"*

Puis ferme et relance complètement le jeu une première fois, va à **Orgrimmar** et ouvre l'Hôtel des Ventes.

> **Important :**
> - L'addon est optimisé pour **Orgrimmar** (par défaut, les circuits d'achat PNJ restent dans ta capitale pour ne pas perdre de temps en trajets inter-zones ; le mode World tour, désactivé par défaut, les étend au monde entier).
> - **Évite de fermer le jeu sauvagement (Alt+F4)** : WoW n'écrit `SavedVariables\QuickFlip.lua` sur le disque que lors d'une vraie déconnexion ou d'un **`/reload`**. Pense à faire `/reload` régulièrement pour sauvegarder tes scans et alimenter le Dashboard Web.

---

# QuickFlip (v0.2.0)

Assistant d'achat-revente (flipping) à l'Hôtel des Ventes pour **World of Warcraft: Forever** (`Interface 16001`), accompagné d'un **Dashboard Web local** d'analyse financière et de suivi de fortune en temps réel.

QuickFlip scanne les marchandises empilables à fort volume, identifie les opportunités rentables, dimensionne les lots selon ton capital et la demande réelle, protège ton or contre les faux murs et les dépôts ruineux, et tient une comptabilité complète de chaque opération. **Rien n'est automatisé sans toi** : chaque achat et chaque mise en vente correspond à un clic matériel de ta part, dans le strict respect des règles du client WoW.

---

## Sommaire
1. [Installation manuelle](#installation-manuelle)
2. [Comment l'utiliser en jeu](#comment-lutiliser-en-jeu)
3. [Types de missions & Modes de durée](#types-de-missions--modes-de-durée)
4. [Commandes Slash (`/qf`)](#commandes-slash-qf)
5. [Moteur de protection & Profilage dynamique (v0.2.0)](#moteur-de-protection--profilage-dynamique-v020)
6. [Dashboard Web Local (`dashboard/`)](#dashboard-web-local-dashboard)
7. [Données de marché (`SeedData.lua`) & Sauvegardes (`users/`)](#données-de-marché-seeddatalua--sauvegardes-users)

---

## Installation manuelle

1. Clone ou télécharge ce dépôt dans `World of Warcraft\_forever_\Interface\AddOns\QuickFlip` (le dossier **doit** s'appeler exactement `QuickFlip` pour correspondre à `QuickFlip.toc`) :
   ```powershell
   git clone https://github.com/El-Tollar/wow-quickflip.git "E:\World of Warcraft\_forever_\Interface\AddOns\QuickFlip"
   ```
2. **Relance le jeu** (un simple `/reload` ne suffit pas à la toute première installation d'un nouvel addon).
3. Tape **`/qf`** en jeu (ou ouvre directement l'Hôtel des Ventes : la fenêtre QuickFlip s'ouvre automatiquement).

---

## Comment l'utiliser en jeu

1. **Ouvre l'Hôtel des Ventes** et laisse-le ouvert : QuickFlip lance un scan des marchandises toutes les ~20 secondes et vérifie les carnets d'ordres des meilleures pistes.
2. **Choisis ton mode de durée** en haut de la fenêtre selon ton activité :
   - **`Playing (2h)`** : tu joues et repasses régulièrement → dépôts minimaux, rotations rapides.
   - **`Sleeping (8h)`** : tu fais une pause de quelques heures.
   - **`Leaving (24h)`** : tu déconnectes pour la nuit longue ou la journée.
3. **Suis l'onglet `Missions` de haut en bas** : chaque ligne propose l'action prioritaire avec un bouton dédié (`Open`, `Accept`, `Mark`, `Post`).
4. **Relève ta boîte aux lettres** : QuickFlip comptabilise automatiquement chaque facture de vente HV et détecte les invendus revenus afin de te proposer le bon prix de remise en vente.

---

## Types de missions & Modes de durée

Chaque ligne possède un code couleur sur sa tranche gauche :

| Mission | Rôle |
| :--- | :--- |
| **`VENDOR` (Bleu)** | Marchandise listée à l'HV **sous son prix de rachat PNJ**. Zéro risque, profit immédiat en la revendant à n'importe quel marchand. |
| **`POST / REPOST / EXIT` (Or / Orange)** | Stock dans tes sacs prêt à être mis en vente. Le bouton affiche `Reading...` quelques secondes le temps de lire le vrai carnet d'ordres HV avant de déverrouiller `Post`. |
| **`STOP BLEED` (Rouge vif)** | Coupe-circuit : le prix HV a trop chuté ou le dépôt mange la valeur du lot. Bloque le repost ruineux et indique s'il vaut mieux vendre au PNJ ou conserver. |
| **`MAILBOX` (Bleu clair)** | Ventes à encaisser ou objets achetés / expirés à récupérer au courrier. |
| **`RANGE` (Vert)** | Marchandise dans le bas de son canal habituel avec un historique prouvé de rebond dans le délai imparti. |
| **`NPC RUN` & `GO` (Violet)** | Produits vendus en stock illimité par les marchands de ta capitale qui se revendent nettement plus cher à l'HV. Optimise la tournée selon tes emplacements de sacs libres et ajoute un bouton d'achat en 1 clic chez le PNJ. Avec le réglage **World tour** (ou `/qf tour`), la ligne devient `WORLD TOUR` : les marchands du monde entier sont pris en compte, et l'itinéraire part de ta position, passe par chaque marchand et revient à l'HV. |
| **`WALL` (Turquoise)** | Petits lots bradés sous un mur de volume réel, validés uniquement si le prix d'achat reste cohérent avec la médiane historique. |

### Onglets de la fenêtre QuickFlip
- **Missions** : file d'actions prioritaires en temps réel.
- **Stats** : bilan instantané (cash, stock invendu hors livraisons, ventes en attente), activité du jour / 7j / totale, résultats par stratégie et scores détaillés par marchandise.
- **Settings** : tous les seuils, marges, pondérations et filtres configurables.

---

## Commandes Slash (`/qf`)

| Commande | Effet |
| :--- | :--- |
| `/qf` | Ouvre ou ferme la fenêtre QuickFlip. |
| `/qf list` | Liste dans le chat toutes tes positions ouvertes avec leur ID, quantités et coût. |
| `/qf drop <nom\|id>` | Arrête de suivre une position ouverte (sans fausser tes statistiques de flips finis). |
| `/qf ban <nom\|id>` | Bannit manuellement une marchandise de tout futur achat (`RANGE`, `WALL`, `NPC`, `SESSION`). |
| `/qf unban <nom\|id>` | Réautorise une marchandise précédemment bannie. |
| `/qf bans` | Affiche la liste des marchandises actuellement bannies. |

---

## Moteur de protection & Profilage dynamique (v0.2.0)

- **Profilage dynamique par marchandise (`GoodProfile`)** :
  - **Probe (`35 %` puis `25 %`)** : tout nouvel objet sans vente prouvée commence avec de petits lots de test.
  - **Cautious / Cruise (`20 %` – `100 %`)** : taille adaptée au score réel (demande absorbée, vitesse de vente, rentabilité nette de dépôts) + prime de marge supplémentaire exigée sur les objets lents.
  - **Boost (`130 %`)** : les valeurs sûres à rotation rapide (score ≥ 78, ≥ 75 % d'écoulement) voient leur plafond augmenté.
  - **Cooldown auto-réversible (`18h → 48h → 96h`)** : mise en pause temporaire automatique après plusieurs expirations sèches déficitaires, réhabilitée dès qu'une vente rentable se produit.
- **Bouclier Anti-Faux-Murs (`Anti-Fake-Wall`)** : ancre `fair = min(médiane 24h, médiane 72h)`. Interdit d'acheter un `WALL` au-dessus de `fair * 1.05` et plafonne les prix cibles face aux pics artificiels (`2x fair` en `WALL`, `2.5x fair` en `NPC`).
- **Triple bouclier Anti-Saignée de Dépôts** :
  1. À l'achat : le profit net attendu doit couvrir au minimum **3x le dépôt** (`profit >= 2 * dep` après une expiration).
  2. À la vente (`Demand Slicing`) : sur les marchandises à dépôt lourd, ne poste que la tranche absorbable sur la fenêtre de vente et garde le surplus gratuitement dans tes sacs.
  3. Coupe-circuit **`STOP BLEED`** : verrouille les remises en vente destructrices quand le vendeur PNJ rapporte plus (ajusté du risque) ou que les dépôts grignotent le lot.
- **Rotation fluide & Précision comptable** :
  - **Ajustement live des runs `NPC`** : si un concurrent undercut pendant ton aller-retour chez le marchand, le 1er post s'ajuste automatiquement au marché tant qu'il reste bénéficiaire.
  - **Rollover des miettes (`RolloverPos`)** : dès qu'un lot est vendu à ≥ 85 % (ou qu'il reste ≤ 50s), la part vendue est archivée proprement pour ne plus bloquer le réachat d'un best-seller.
  - **Zéro double-comptage des livraisons HV (`pendingById`)** : les ventes conclues à l'HV en attente du courrier (~1h) sont déduites en temps réel du stock invendu et mémorisées à travers les `/reload`.
  - **Cache sacs `O(1)` & Sac de composants** : élimine 99,8 % des scans de sacs lors des rafraîchissements UI et ne compte le sac de composants (sac 5) que pour les vrais composants d'artisanat.

---

## Dashboard Web Local (`dashboard/`)

Le dépôt inclut une interface web complète d'analyse financière fonctionnant **100 % en local sans aucune dépendance externe** (uniquement la bibliothèque standard de **Python 3**).

### Lancement rapide
- **Sous Windows** : double-clique sur **`dashboard\Lancer_Dashboard.bat`**.
- **En ligne de commande** :
  ```bash
  python dashboard/server.py
  ```
  Le navigateur s'ouvre automatiquement sur **`http://127.0.0.1:8765`**.

> Le serveur détecte tout seul ton dossier `World of Warcraft\_forever_\WTF\Account\*\SavedVariables\QuickFlip.lua` (surtout si l'addon est cloné directement dans `Interface\AddOns\QuickFlip`) et se met à jour automatiquement à chaque `/reload` ou déconnexion en jeu. Options avancées disponibles dans [`dashboard/README.md`](dashboard/README.md).

### Les 6 vues du Dashboard
1. **Vue d'ensemble** : KPIs clés, courbe interactive des profits (cumulé, par jour, par heure), pistes d'optimisation automatiques, rentabilité par stratégie et classement Top / Flop.
2. **Fortune & Stock Réel** : valorisation *Mark-to-Market* réaliste de chaque lot en stock (position dans la file HV, ancrage médiane 24h, décote d'ancienneté/expirations), fourchette Plancher Braderie ↔ Cible, et courbe historique horaire de ta **Fortune Globale Réaliste** (`Cash + Livraisons HV + Stock réaliste`, sans double-comptage).
3. **Portefeuille** : suivi détaillé des positions ouvertes, ROI projeté, dépôts engagés et bouton de copie rapide `/qf drop`.
4. **Flips & Scores** : historique filtrable des flips clôturés + tableau des scores et tiers dynamiques (`Boost`, `Cruise`, `Probe`, `Cautious`, `Cooldown`) avec raccourcis `/qf ban` et `/qf unban`.
5. **Explorateur HV** : graphiques d'historique de prix min/max et volumes vendus sur 7 jours pour chaque marchandise scannée, avec repère du prix vendeur PNJ.
6. **Journal & Diag** : grand-livre complet des opérations (achats, posts, ventes, dépôts), précision des signaux (`Buy` vs `Held`) et santé du scanner HV / erreurs Lua.

---

## Données de marché (`SeedData.lua`) & Sauvegardes (`users/`)

- **`SeedData.lua`** fournit ~7 jours d'historique de prix et de volumes (Horde) pour qu'une nouvelle installation dispose immédiatement de fourchettes fiables dès la première minute.
- Pour régénérer `SeedData.lua` (et les sauvegardes multi-PC `users/<personnage>.lua`) après un `/reload` :
  ```bash
  python tools/make_seed.py "<chemin>/SavedVariables/QuickFlip.lua" Horde
  ```
  *(Sans argument de chemin, le script trouve automatiquement le `QuickFlip.lua` le plus récent lorsque l'addon est placé dans `Interface/AddOns/QuickFlip`.)*
- **Attention confidentialité** : `SeedData.lua` ne contient que des prix publics de marché, tandis que `users/<personnage>.lua` contient l'état complet du personnage (or, stock, journal) pour synchroniser un personnage entre deux ordinateurs. Pour automatiser la mise à jour à chaque commit : `cp tools/pre-commit .git/hooks/pre-commit`.

---

## Addons optionnels recommandés
- **Crafter's Journal** : QuickFlip importe automatiquement sa base de marchands et ses snapshots de scans HV.
- **TomTom** : affiche la flèche GPS vers le prochain marchand lors d'un `NPC RUN`.

## Crédits & Licence
- Base de données des marchands (`VendorData.lua`) générée à partir des données de l'addon *Crafter's Journal* par Bruno.
- Distribué sous licence [MIT](LICENSE).
