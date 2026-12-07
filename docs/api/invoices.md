# Invoice Lifecycle

Authenticated Invoice lifecycle routes require `finance:write`. The server
binds each command to the path Invoice and accepts an `Idempotency-Key` header;
when the header is omitted, the request ID identifies the command.

## State Transitions

| Action | Accepted state | Result |
| --- | --- | --- |
| `POST /v1/invoices/:id/submit` | `draft` | `pending_approval` |
| `POST /v1/invoices/:id/approve` | `pending_approval` | `approved` |
| `POST /v1/invoices/:id/reject` | `pending_approval` | `rejected` |
| `POST /v1/invoices/:id/void` | Any state except `void` | `void` |
| `POST /v1/invoices/:id/mark_paid` | `draft` | Payment status `paid` |
| `POST /v1/invoices/:id/confirm` | `draft` | Deprecated alias for `mark_paid` |

An action that is not legal from the current state returns `409 conflict`.
In particular, `mark_paid` and `confirm` intentionally preserve the existing
draft-only API contract; approved Invoices cannot be marked paid through these
routes.

## Delete Means Tombstone and Void

`DELETE /v1/invoices/:id` does not physically destroy an Invoice. It accepts
any non-void Invoice, including an approved or paid Invoice, appends a canonical
tombstone, moves the Invoice to `void`, and may reverse its posted journal
entries. It uses the same `finance:write` scope as the other Invoice lifecycle
actions.

A successful delete returns:

```json
{
  "id": "7f9c2e8a-4d3b-4f6a-9a71-2f4c9c6c2b1a",
  "object": "invoice",
  "deleted": true,
  "tombstoned": true
}
```

The `deleted` flag describes the delete command; it does not make the record
unreadable. `GET /v1/invoices/:id` continues to return the Invoice with status
`void`.

Retry the exact delete request with the same `Idempotency-Key` to receive the
original successful result. A fresh delete command, including one with a new
key, against an already-void Invoice returns `409 conflict`.

Reusing an `Idempotency-Key` for a different Invoice lifecycle action or target
also returns `409 conflict`.
