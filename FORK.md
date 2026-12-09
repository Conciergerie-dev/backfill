# Fork Conciergerie-dev/backfill

Fork AGPL de [backfill-io/backfill](https://github.com/backfill-io/backfill) qui sert de pré-comptabilité aux entreprises de Conciergerie, alimentée par Jarvis, et de base au livre des recettes de ThemisOS.

## Règle

`main` suit `upstream/main`. Chaque modification du fork est un ou plusieurs commits préfixés `fork(<n>):`, posés au-dessus de l'amont, pour que les remontées d'amont restent faciles.

## Modifications

1. Extraction des pièces par Mistral (point de terminaison UE) au lieu d'Anthropic.
2. Déposer une pièce par l'API (`POST /v1/documents`), idempotent sur une référence externe.
3. Ouvrir une page sur une société par `?company=<tenant_id>`.
4. Type « devis » à l'extraction ; valider une pièce comme facture fournisseur ou comme devis.
5. Lire où en est une pièce déposée (`GET /v1/documents`).

## Variables d'environnement ajoutées

| Variable | Rôle | Défaut |
|---|---|---|
| `MISTRAL_API_KEY` | clé de l'API Mistral pour l'extraction | aucune (extraction coupée) |
| `MISTRAL_BASE_URL` | point de terminaison Mistral | `https://api.eu.mistral.ai` |
| `MISTRAL_OCR_MODEL` | modèle d'OCR et d'annotation | `mistral-ocr-latest` |

`ANTHROPIC_API_KEY` n'est plus lue pour l'extraction ; laissée vide, elle coupe aussi l'assistant de Backfill, ce que ce fork veut en production (rien ne part hors d'Europe).
