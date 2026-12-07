# Row-Level Security (RLS)

All tenant-scoped tables enforce data isolation at the PostgreSQL level using
row-level security policies. This means even if application code has a bug that
omits a `WHERE tenant_id = ?` filter, the database will silently exclude rows
that don't belong to the current tenant.

## How it works

Every tenant-scoped table has an RLS policy:

```sql
CREATE POLICY tenant_isolation ON <table>
  USING (
    NULLIF(current_setting('app.current_tenant', true), '') IS NOT NULL AND
    tenant_id::text = current_setting('app.current_tenant', true)
  )
  WITH CHECK (
    NULLIF(current_setting('app.current_tenant', true), '') IS NOT NULL AND
    tenant_id::text = current_setting('app.current_tenant', true)
  )
```

- **USING** filters which rows are visible to SELECT, UPDATE, DELETE.
- **WITH CHECK** restricts which rows can be written by INSERT, UPDATE.
- If `app.current_tenant` is empty or unset, both clauses evaluate to false
  and no rows are accessible. This is fail-closed by design.

`FORCE ROW LEVEL SECURITY` is enabled on tenant-scoped tables, including `tenants`, so the policies apply even to the table owner role.

## Database role

The application connects as `backfill_app`, a non-superuser role with
SELECT/INSERT/UPDATE/DELETE grants. Superusers bypass RLS, so using a
non-superuser role is required for RLS to be enforced. Migrations still run
as the superuser.

## Setting the tenant context

The restricted role reads or writes company data under an explicit tenant on
the connection executing the query.

### Ash operations

`Backfill.ResourceRls` installs two hooks. For mutations, `SetRlsTenant`
sets the transaction-local tenant. For atomic mutations the Repo obtains the
tenant from the action or record when the transaction begins.

For reads, `EnsureRlsTenant` carries the tenant in the Ash data-layer query.
Inside a transaction the Repo respects its selected tenant and temporarily
scopes a read that requests another company. For a simple Ash lookup by primary UUID and tenant UUID, a
PostgreSQL function selects the tenant and reads the row in a single database
call. It uses the caller’s privileges, preserves an enclosing transaction’s
tenant and clears a standalone connection before reuse. The Repo handles more
complex standalone reads by setting and clearing the tenant around the query
on a checked-out connection. Both shell badge counts share one scoped call.

### Raw Ecto queries (manual)

Ledger reports, account registers, and other raw SQL queries bypass Ash and
need explicit tenant context. Use `Repo.with_tenant/2`:

```elixir
Repo.with_tenant(tenant_id, fn ->
  Repo.all(from je in "finance_journal_entries", ...)
end)
```

This opens a transaction, sets the tenant (transaction-local), runs the
callback, and returns the result.

### Oban workers and background jobs

Workers take the tenant ID from the job arguments. A bounded group of database
operations can share a transaction. Fetch provider pages outside that block.

```elixir
def perform(%Oban.Job{args: %{"tenant_id" => tenant_id}}) do
  Repo.with_tenant(tenant_id, fn ->
    # Read or update records for this company.
  end)
end
```

Async reactor steps receive the tenant ID and establish their own connection
scope. A document advisory lock belongs to the transaction that acquired it.

## Repo API

| Function | Scope | Use case |
|----------|-------|----------|
| `put_tenant/1` | Transaction-local | Mutations, `with_tenant/2`, background jobs inside a transaction |
| `put_tenant_session/1` | Session-level | Internal Repo read wrapper on one checked-out connection |
| `clear_tenant/0` | Transaction-local | Reset tenant context |
| `with_tenant/2` | Transaction-local (wraps in txn) | Raw Ecto queries |
| `current_tenant_id/0` | n/a | Inspect the current setting |

## Layers of defense

Ash attribute multitenancy filters by the query tenant. PostgreSQL independently
evaluates the row policy using the tenant on the connection. Actor-checked
services must authorize the caller before selecting that tenant. Raw SQL
relies on the database policy and its explicit transaction scope.

A tenantless read under the isolation policy sees no company rows. A
superuser or a role with `BYPASSRLS` can read across tenants. Selected
pre-authentication and scheduler lookups use separate, operation-specific
cross-tenant policies.

## Tables with RLS

All tables containing a `tenant_id` column have RLS enabled. This includes
finance tables, canonical documents, import/sync infrastructure, inbox tasks,
policy runs, and tenant configuration. The `tenants` table uses `id` instead
of `tenant_id` in its isolation policy.

## Adding a new table

1. Create the migration with `ENABLE ROW LEVEL SECURITY` and a
   `tenant_isolation` policy matching the pattern above.
2. Add `FORCE ROW LEVEL SECURITY` so the policy also applies to the table owner.
3. Add `use Backfill.ResourceRls` to the Ash resource module.
4. Ensure the resource has `multitenancy` configured with
   `strategy(:attribute)` and `attribute(:tenant_id)`.
