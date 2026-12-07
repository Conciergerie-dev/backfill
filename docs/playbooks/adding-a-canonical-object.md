# Add a canonical object type

Use the invoice implementation to trace an accounting document from its input
payload to the journal and the public API. Decide which operations the new
type supports, which operations post to the ledger, and how the system should
handle a correction, void or repeated request before adding entry points.

## Define the document

- Define its fields, source identity, dates, status transitions and line data
  in the [canonical contract](../../apps/backfill_core/lib/backfill/contracts/canonical/invoice.ex).
  Keep the [canonical struct](../../apps/backfill_core/lib/backfill/canonical/invoice.ex),
  [input validation](../../apps/backfill_core/lib/backfill/inbound/payloads/invoice.ex)
  and generated schema in sync. Test a real input through validation and
  ingestion. [Schema conventions](../CANONICAL_SCHEMA_CONVENTIONS.md)
- Register the [Ash resource](../../apps/backfill_core/lib/backfill/resources/finance/invoice.ex)
  with its domain. Tenant resources use `Ash.Policy.Authorizer`,
  `Backfill.ResourceRls` and `Backfill.ResourcePolicy`. Generate the migration
  and snapshots with `mix ash.codegen <name>`. Check that every new tenant
  table has enabled and forced row-level security, with a tenant isolation
  policy. Test access with the restricted database role.
- Reference ledger accounts by `account_id` UUID. Cover an account with no
  code in posting and readback tests.

## Post to the ledger

Route writes to a posting document through its workflow and reactor. The
reactor validates and persists the document, records its canonical version
and enqueues policy processing. Calling a domain create or update directly
from a controller or LiveView can leave a financial document without its
corresponding journal. [Invoice workflow](../../apps/backfill_core/lib/backfill/inbound/finance/invoice_workflow.ex) · [Invoice reactor](../../apps/backfill_core/lib/backfill/inbound/finance/invoice_reactor.ex)

Define the accounting rules in a policy pack and register the relevant
document operations, ingress and provenance with the GL mutation registry.
Exercise actual policy processing and verify the posted lines, debits and
credits, source version and account UUIDs. Cover denied mutations, retry,
correction, and void for each supported operation.
[Invoice policy pack](../../apps/backfill_core/lib/backfill/policies/invoice_pack.ex) · [GL mutation registry](../../apps/backfill_core/lib/backfill/provenance/gl_mutation_registry.ex)

## Expose the supported operations

Add the UI routes in the authenticated LiveView session. Pass the current actor
and tenant to mutations so permission checks and audit attribution follow the
initiating user. For REST writes, use the same workflow and the API actor.
Document the operation in OpenAPI and exercise its success and denial paths
through the controller. [Invoice LiveView](../../apps/backfill_app/lib/backfill_web/live/canonical/invoice_live.ex) · [Invoice API](../../apps/backfill_app/lib/backfill_web/controllers/api/invoices/controller.ex)

Update the list, detail, dataset and export projections that expose the new
type. Compare a representative posted document across these surfaces to check
that dates, amounts, currency and identity are consistent.
[Invoice projections](../../apps/backfill_core/lib/backfill/contracts/surface/invoice_projections.ex)

Run focused resource, workflow and policy tests and the shared quality gate
from the contributor guide. The gate checks the GL mutation inventory. The
reactor compliance suite covers entry points that would bypass registered
workflows. [Reactor compliance tests](../../apps/backfill_core/test/backfill/resources/reactor_compliance_test.exs) · [Contributor guide](../../CONTRIBUTING.md)
