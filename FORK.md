# Fork Conciergerie-dev/backfill

Fork AGPL de [backfill-io/backfill](https://github.com/backfill-io/backfill) qui sert de pré-comptabilité aux entreprises de Conciergerie, alimentée par Jarvis, et de base au livre des recettes de ThemisOS.

## Règle

`main` suit `upstream/main`. Chaque modification du fork est un ou plusieurs commits préfixés `fork(<n>):`, posés au-dessus de l'amont, pour que les remontées d'amont restent faciles.

## Modifications

1. Extraction des pièces par Mistral (point de terminaison UE) au lieu d'Anthropic. Chaque champ du schéma est exigé et peut être `null` : laissés facultatifs, Mistral ne renvoyait que 3 champs sur une vraie facture (essai du 2026-12-14), et la fiche arrivait vide.
2. Déposer une pièce par l'API (`POST /v1/documents`), idempotent sur une référence externe.
3. Ouvrir une page sur une société par `?company=<tenant_id>`.
4. Type « devis » à l'extraction ; valider une pièce comme facture fournisseur ou comme devis.
5. Lire où en est une pièce déposée (`GET /v1/documents`).
6. Valider par la clé d'API une facture d'achat ou un reçu extrait (`POST /v1/documents/:id/approve`, `documents:write`) : facture fournisseur brouillon, ou rattachement à celle du même achat (même fournisseur, devise et montant, à 7 jours près). Marqueur `proof` (`invoice` | `receipt`) sur la pièce (`GET /v1/documents`) et sur la facture fournisseur (`?proof=receipt` : celles qui attendent encore leur facture) ; un reçu peut aussi devenir facture fournisseur dans la boîte de réception.
7. TVA des pièces : Mistral extrait HT, TVA par taux et mention (autoliquidation, 293 B, exonération) ; une facture fournisseur validée porte une ligne de charge HT et une ligne `tax` par taux, sinon une ligne au TTC marquée `vat_to_check` ; affectation `vat_allocation` (`taxed` | `exempt` | `shared`). Comptabilisation des achats : réglage « Déduit la TVA » par société (`full`, `none`, `partial` + coefficient, sans défaut) ; slot `tax_recoverable` ; comptes `44566` « TVA déductible sur autres biens et services » et `44571` « TVA collectée » créés au besoin (code et nom exacts, jamais un compte existant renommé) ; la part déductible va en 44566, le reste en charge ; factures, avoirs et notes de frais (une note de frais n'a pas d'affectation, toujours `shared`) ; un achat avec TVA ne s'approuve pas tant que le réglage n'est pas choisi (l'Inbox le rappelle dès qu'un tel achat est à valider, avec un lien vers le réglage). Jamais de déclaration. Estimation `GET /v1/reports/vat_estimate?start_date=&end_date=` (`finance:read` ou `reports:read`) : TVA collectée, déductible et différence, lues sur les lignes `tax` des pièces datées dans la période (brouillons comptés à part, annulées exclues), avec ce qui n'est pas couvert (`not_covered`) ; estimation de trésorerie, jamais une déclaration.
8. Elixir 1.20.5 (`.tool-versions`, CI, Dockerfile) au lieu de 1.19.7 : en 1.19, Mix s'arrête quand l'écoute sur le loopback est refusée, ce que fait la sandbox des Marks de Jarvis. Le vérificateur de types de 1.20 a fait retirer 108 avertissements (clauses mortes ou impossibles, `require` inutiles), sans changer le comportement ; faker 0.19. Tests sur une socket Unix quand `PGHOST` est un dossier (`PGPORT`, `PGUSER`, base suffixée par `MIX_TEST_PARTITION`) ; sans variable `PGHOST` ni `DB_*`, celle du Postgres des Marks si elle existe sur la machine (plus de Docker pour les tests) ; en test, la migration de base ne change plus le mot de passe de `backfill_app` si le rôle courant n'a pas le droit de modifier des rôles.
9. Relecture d'une pièce : bouton « Read Again » sur toute pièce encore à valider, et dans les actions de la sélection de l'Inbox (job d'extraction `reread`). Les valeurs en place restent, et la pièce reste validable, tant que la nouvelle lecture n'a pas réussi ; une pièce validée entre-temps n'est jamais réécrite. La pièce repasse à « Open » une fois lue ; après trois échecs aussi, avec un avertissement sur la fiche.
10. Factures fournisseurs, actions de la sélection : « Post » (même commande que « Post Bill », facture par facture, après confirmation) à la place de « Mark Paid », bouton d'origine dont l'action était coupée.
11. Pas de GitHub Actions : workflows, actions, Dependabot et `bin/actionlint` retirés. `mix backfill.check` ne demande plus Docker. À chaque fusion de la base amont, les retirer de nouveau.
12. Connecteur Qonto (`connectors/qonto`, voir son README) : comptes et transactions réglées, par clé d'API. Le SDK gagne `auth_header` (`:bearer` par défaut, `:raw` : la clé seule dans `Authorization`, comme l'attend Qonto) ; Mercury inchangé. Un compte bancaire déjà comptabilisé puis renommé ou clos ne bloque plus les imports natifs : son nom et son statut restent, seul le solde est relevé.
13. Règles et virements vers le bilan : une règle ne s'applique qu'aux opérations de son sens (dépense, frais, virement sortant : argent qui sort ; dépôt, remboursement, virement entrant : argent qui entre), si bien qu'un même motif peut porter une règle par sens. Le formulaire des règles propose un compte de bilan pour les virements (compte courant d'associé, prêt intra-groupe, placements…) et le compte de charge pour un remboursement ; seul le compte du type choisi est gardé. Le détail d'une transaction et la catégorisation groupée proposent les mêmes comptes de bilan pour un virement.
14. Justificatifs Qonto : toutes les 6 h (`QontoAttachmentImportWorker`), les pièces jointes des opérations Qonto (`GET /v2/transactions/{id}/attachments` par le connecteur, URL présignée téléchargée sans identifiants, https vers Qonto ou son stockage S3 seulement) deviennent des documents de l'inbox (`qonto:<id de la pièce>`), par lots de 25 et sans rafale sur Qonto ; un fichier déjà présent dans l'entreprise (même SHA-256) est rattaché au lieu d'être recopié. Le lien vit dans `meta["qonto"]` de l'upload (pièces, opération, jour de l'opération). API : `GET /v1/documents?source=qonto&since=<jour>` et `GET /v1/documents/:id/content`, lus par Jarvis pour envoyer les nouvelles pièces à Pennylane.
15. Durcissement ETF / atomes et garde-fous Credo : `scripts/credo_diff.exs` sérialise son cache de baseline en JSON (`JSON` stdlib) au lieu de l'ETF (`binary_to_term`), les appels `String.to_atom` à l'exécution sont supprimés (remplacés par `String.to_existing_atom/1` ou table de schémas explicite), et `.credo.exs` active `Credo.Check.Warning.UnsafeToAtom` ainsi que la règle personnalisée `Backfill.Credo.Check.Warning.UnsafeBinaryToTerm` (`scripts/credo/unsafe_binary_to_term.ex`, chargée via `requires:`) et inclut `scripts/credo_diff.exs` pour bloquer toute réintroduction dans `mix backfill.check`.

## Variables d'environnement ajoutées

| Variable | Rôle | Défaut |
|---|---|---|
| `MISTRAL_API_KEY` | clé de l'API Mistral pour l'extraction | aucune (extraction coupée) |
| `MISTRAL_BASE_URL` | point de terminaison Mistral | `https://api.eu.mistral.ai` |
| `MISTRAL_OCR_MODEL` | modèle d'OCR et d'annotation | `mistral-ocr-latest` |

`ANTHROPIC_API_KEY` n'est plus lue pour l'extraction ; laissée vide, elle coupe aussi l'assistant de Backfill, ce que ce fork veut en production (rien ne part hors d'Europe).

## Déploiement

`compose.komodo.yml` : la stack `backfill` du dépôt `infra` (Komodo) construit ce fork sur le serveur, branche `main`. Base PostgreSQL dans le volume `<APP_ROUTER>-db`, créé par le compose, sauvegardée par la stack `backup` via un dump (`<APP_ROUTER>-dump`) ; pièces dans un bucket Scaleway Object Storage (fr-par), dont la conservation relève du bucket lui-même (versionnement), le script de sauvegarde de Backfill ne couvrant que le stockage local. Variables : voir l'en-tête du fichier et `ops/README.md`.

## Pièges locaux (macOS)

- Les tests n'utilisent que la moitié des cœurs (`test_helper.exs` des deux applications) ; `BACKFILL_TEST_SCHEDULERS=<n>` règle le nombre, `0` les rend tous.

- `mix backfill.check --base upstream/main` : l'étape Credo clone le dépôt et ne voit pas `upstream/main`, et les messages de git en français cassent sa sortie. Lancer `LC_ALL=C mix credo diff --from-git-ref "$(git merge-base upstream/main HEAD)" --strict`, puis les autres étapes de `backfill.check` une à une.
- Le stockage local refuse les racines sous `/var/folders` (lien symbolique) : `StorageLocalTest` et `CsvExportCleanupWorkerTest` échouent sauf avec `TMPDIR` sous `/private/tmp`. L'effacement d'une entreprise tient pour fait un dossier d'export absent (dont `/tmp/exports`, hérité, que la résolution sans lien refuse sous macOS) : `Privacy.DeletionTest` passe.
- Client OpenAPI : `node scripts/generate-openapi-client.mjs` lit la sortie de `mix run`, qu'une ligne de journal au démarrage casse ; écrire la spec dans un fichier (`mix run -e 'File.write!(..., Jason.encode!(Backfill.OpenAPI.Builder.build_spec()))'`) puis `--input <fichier>`.
- Les sauts de Sobelow (`apps/backfill_app/.sobelow-skips`) portent des numéros de ligne du routeur : après une modification au-dessus, `cd apps/backfill_app && mix sobelow --mark-skip-all`, puis ne garder que les nouvelles lignes.
