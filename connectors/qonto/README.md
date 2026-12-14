# Connecteur Qonto

`BackfillQonto.Connector` importe les comptes Qonto et leurs transactions réglées, en lecture
seule, par l'API v2 de Qonto et le contrat de connecteur natif de Backfill.

## Mise en route

1. Dans Qonto : **Intégrations et partenariats > Clé API**. Noter l'identifiant de
   l'organisation (*sign-in*, le slug) et la clé secrète.
2. Dans Backfill (administrateur de la société) : **Connectors > Qonto**. Le champ « API token »
   attend les deux, séparés par deux-points, sans espace : `identifiant-organisation:clé-secrète`.
3. Choisir une date de début, enregistrer, puis **Test connection**. La liste des comptes se
   charge ensuite ; aucun compte coché = tous.

Une connexion par organisation Qonto, dans la société Backfill (en euros) qui lui correspond. Un
compte Qonto déjà importé par CSV donnerait un second compte et son historique en double : choisir
alors une date de début postérieure au dernier import CSV.

## Ce qui est importé

| Flux | Rythme | Contenu |
|---|---|---|
| `bank_transactions` (actif) | toutes les 6 h | transactions `completed`, et le compte avec son solde |
| `bank_accounts` (inactif) | chaque jour | comptes et soldes seuls |

- Montants en centimes entiers, négatifs au débit. Type : frais Qonto → `bank_fee` ;
  remboursement de carte ou de frais → `refund` ; autre crédit → `deposit` ; autre débit →
  `expense`. Un virement entre deux comptes Qonto arrive donc en `expense` d'un côté et
  `deposit` de l'autre : à reclasser en transfert dans Backfill.
- Gardés dans les métadonnées : identifiant Qonto, type d'opération, TVA, note, référence, nombre
  de justificatifs, derniers chiffres de la carte. Jamais l'IBAN entier (ses 4 derniers
  caractères seulement).
- Écartés, avec leur raison dans l'historique d'import : transaction non réglée, sans date de
  règlement, d'un sens inconnu, d'un compte non choisi, ou dans une autre devise que l'euro.
- Hors périmètre : justificatifs joints dans Qonto, OAuth.

## Reprise

Le point de reprise garde la date du dernier règlement importé **par compte**, et la page en cours
entre deux pages. Chaque passage relit la dernière semaine (règlements affichés en retard) : l'hôte
reconnaît les transactions déjà là, et une transaction comptabilisée n'est pas modifiée. Ajouter un
compte ne réimporte pas les autres ; une nouvelle date de début relit tout depuis cette date
(minuit UTC), une date déjà utilisée reprend où elle en était. Qonto limite un filtre à 10 000
résultats : au-delà, la lecture repart de la dernière date lue.

- Un compte renommé ou clos (chez Qonto ou dans Backfill) continue d'être importé ; une fois une
  de ses transactions comptabilisée, Backfill garde son nom et son statut, et ne relève que le solde.
- Un premier import de plus de 10 000 transactions, ou de plus de deux minutes, s'arrête avec
  « Import failed » puis reprend à la page suivante : rien n'est perdu.

## Vérifier

```sh
(cd connectors/qonto && mix test)
bash connectors/qonto/qualification/check.sh
```

Le second script monte une instance à part, sur une base dédiée, et rejoue des imports complets
sans appeler Qonto. `BACKFILL_DEPS_CACHE=$PWD/deps` évite de retélécharger les dépendances.
