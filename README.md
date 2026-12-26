# getrich

Relevé horaire de l'hôtel des ventes (WoW Forever EU, Horde), via l'API officielle de Blizzard.

- `releve.ps1` : lit l'HV et estime les ventes (un minimum, les reposts sont écartés).
- `.github/workflows/releve.yml` : le lance toutes les heures.
- Branche `donnees` : dernier relevé et ventes cumulées. Uniquement des données publiques de l'HV.

Il faut deux secrets dans Settings > Secrets and variables > Actions : `BLIZZARD_CLIENT_ID` et `BLIZZARD_CLIENT_SECRET`.
