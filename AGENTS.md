# Consignes pour les agents

Ce dépôt est le fork de Backfill de Conciergerie : ce qu'il change par rapport à l'amont, son
déploiement et ses pièges locaux sont dans `FORK.md`. Tests : `make test T="…"` (voir le
`Makefile`).

## Qonto

- Doc de l'API pour les agents : https://docs.qonto.com/llms.txt (index de toutes les pages ;
  chaque page se lit en Markdown en ajoutant `.md` à son adresse). La lire avant de toucher au
  connecteur (`connectors/qonto`), plutôt que de répondre de mémoire.
- Ce qu'on en a tiré (2026-12-18) :
  - aucune route ne liste toutes les pièces jointes de l'organisation, seulement celles d'une
    opération (`GET /v2/transactions/{id}/attachments`) ;
  - l'URL d'une pièce est présignée et vaut 30 minutes ;
  - la liste des opérations filtre sur `updated_at_from` et `with_attachments`, mais la doc ne dit
    pas si l'ajout d'une pièce change `updated_at` ;
  - limite : 15 requêtes par seconde en moyenne par organisation, 429 sans `Retry-After`.
