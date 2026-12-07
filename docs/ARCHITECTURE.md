# Backfill architecture

The release runs the Phoenix web application, bookkeeping services and Oban
workers in one Elixir node. PostgreSQL stores company data, the job queue and
accounting history. Uploaded files live in instance storage and must be backed
up with the database and encryption keys. See the [operations guide](../ops/README.md).

## From a document to the books

The web layer passes the initiating actor and company to the core workflow.
For a GL-posting document, its reactor validates the payload and records a
canonical version. A policy worker evaluates that version and writes journal
entries and lines. Lines reference accounts by UUID. A correction can reverse
and replace a prior posting. A void records its application even when there
was no original posting to reverse. Trace an entry through its canonical
version and policy run in the ledger explorer. See the
[canonical object playbook](playbooks/adding-a-canonical-object.md) and
[ledger integrity guide](operations/ledger-integrity.md).

## Company boundaries

Native authentication establishes the user and selected company. Ash policies
check the actor's permissions. PostgreSQL enforces row-level security for the
application role. Core functions performing raw database work select the tenant
on the connection used by that operation. See the
[authentication guide](security/native-authentication.md) and
[security reporting and limitations](../SECURITY.md).

## Bank imports

Administrators configure a registered connector and its credentials. Each
import job pins the connector implementation. A page commits normalized bank
records, import evidence and its next checkpoint together. The host owns
persistence. A connector package implements the SDK contract and uses the
HTTP capability supplied by the host. See the [native connector guide](platform/native-connectors.md).
