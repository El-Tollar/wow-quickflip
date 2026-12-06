# QuickFlip — Dashboard Web Local

Interface web d'analyse financière, de valorisation réaliste du stock (*Mark-to-Market*) et d'exploration de l'Hôtel des Ventes pour l'addon **QuickFlip** sur *World of Warcraft: Forever*.

- **Zéro dépendance externe** : fonctionne uniquement avec la bibliothèque standard de **Python 3.10+**.
- **Lecture seule 100 % sûre** : lit `SavedVariables\QuickFlip.lua` sans jamais le modifier.
- **Auto-sync** : détecte automatiquement chaque `/reload` ou déconnexion en jeu et rafraîchit les graphiques en direct.

## Lancement

### Windows (1 clic)
Double-clique sur **`Lancer_Dashboard.bat`**.

### Ligne de commande
```bash
python dashboard/server.py
```
Puis ouvre **`http://127.0.0.1:8765`** (s'ouvre automatiquement par défaut).

### Options CLI
```bash
python dashboard/server.py --wow-dir "E:\World of Warcraft\_forever_" --port 8765
python dashboard/server.py --file "E:\World of Warcraft\_forever_\WTF\Account\MON_COMPTE\SavedVariables\QuickFlip.lua"
python dashboard/server.py --no-browser
```
Tu peux également définir la variable d'environnement `QUICKFLIP_WOW_DIR`.

## Méthodologie de valorisation réaliste (*Fortune & Stock Réel*)
Contrairement au simple coût d'achat ou au prix cible optimiste :
1. **Dédoublonnage exact des livraisons HV (`pendingById`)** : les unités déjà vendues à l'HV dont l'or est en transit (~1h avant d'arriver dans la boîte aux lettres) sont comptées dans *Or en attente* (net de la commission HV de 5 %) et exclues du stock invendu.
2. **Valorisation prudente du stock invendu** :
   - **En tête de file HV (`min HV >= prix listé`)** : valorisé au prix listé net de commission HV (avec décote progressive si le lot a déjà expiré plusieurs fois ou dépasse 24h).
   - **Undercut récent / persistant / stagnant** : pondération progressive entre ton ancre médiane 24h/72h et le prix minimum HV actuel selon l'âge du lot (`< 12h`, `12–30h`, `> 30h`) et son nombre d'expirations.
