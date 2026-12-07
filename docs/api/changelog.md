# API changelog

## Initial public API (v1)

Use `/v1` for the supported REST API. Each installation serves its endpoint
reference at `/docs/api` and its OpenAPI 3.1 document at `/openapi.json`.
The specification lists the required scopes and request and response shapes
for each operation. Future changes follow the [versioning policy](./versioning.md).

The initial release covers accounting records and document lifecycle actions,
bank reconciliation, attachments, datasets, financial reports and exports, and
outbound webhook registration.

### Compatibility notes

- Standard list responses include `pagination.total_count` and
  `pagination.has_more`. Invalid values for validated list filters return
  `422 validation_error`. Some actions have their own success envelopes. Use
  the response schema for the operation. See [pagination](./pagination.md)
  and the [success envelopes](./errors.md#success-envelopes).
- Authenticated POST requests accept an `Idempotency-Key` of 1–255 visible
  ASCII bytes after trimming. Embedded whitespace, control characters and
  non-ASCII bytes return `400 invalid_idempotency_key`. Rate-limited requests
  return `429 rate_limited` with a `retry-after` header. Errors include a
  request ID. See [authentication and retries](./authentication.md) and
  [errors](./errors.md).
- `DELETE /v1/invoices/:id` requires `finance:write` and tombstones any
  non-void invoice, including approved or paid invoices. It can reverse posted
  journal entries. Success includes `"deleted": true` and `"tombstoned": true`.
  The invoice remains readable with status `void`. Retrying with the same
  idempotency key replays the result. A fresh delete returns `409 conflict`.
- `POST /v1/invoices/:id/mark_paid` and its deprecated `/confirm` alias
  accept draft invoices. Other invoice states return `409 conflict`.
  See the [invoice lifecycle guide](./invoices.md).
- The generated `@backfill-io/api-client` input and record types require
  `issued_at` for purchase orders and quotes, `refund_date` for refund
  receipts, and `credit_date` for vendor credits. TypeScript callers that
  previously omitted these fields must supply them. Multi-currency journal
  entry fields, payment and bill payment allocation fields, and refund
  receipt deposit-account fields are optional.
