# Bookkeeping with Backfill

Sign in with the account created by your instance operator. Select the company
you want to work on before entering or reviewing transactions. For local owner
setup and account recovery, see the [authentication guide](../security/native-authentication.md).

## Enter and review activity

Use invoices for customer sales, vendor bills for amounts owed, and the
corresponding payment entry when money changes hands. Review the date,
currency, amounts and accounts before saving. The ledger explorer shows the
journal entries produced by posting policies, including reversals and
corrections. Open an account register to inspect its individual transactions.

A bank connection is optional. An administrator can configure
[Stripe Financial Connections](../operations/financial_connections_webhooks.md)
for automated feeds. Review imported activity
against existing transactions before categorizing it. Entering the same sale
or expense twice affects the books even when the bank feed itself deduplicates
delivery.

## Reconcile and report

Use the finance inbox to review documents, matches and posting failures.
Confirm the source document and amounts before committing a suggested result.
Reconcile bank accounts against the statement for the period. Compare the
trial balance, balance sheet and income statement at the same cutoff date.
Drill into account balances to investigate differences before closing the period.

To practice with synthetic invoices, expenses and accounts, follow the
[local demo instructions](../../README.md#try-it-locally).
