# API Errors

API errors use one standard envelope:

```json
{
  "status": "error",
  "code": "validation_error",
  "message": "Validation failed",
  "request_id": "F7qLx0e8hAA=",
  "details": {
    "status": "must be one of draft, approved, void"
  }
}
```

`request_id` is echoed from `x-request-id` when available. Include it in support
requests and logs.

## Common Codes

| HTTP | Code | Retry? | Meaning |
| --- | --- | --- | --- |
| 400 | `invalid_idempotency_key` | No | `Idempotency-Key` is blank, longer than 255 bytes, contains non-visible ASCII bytes, or is repeated in headers. |
| 401 | `unauthorized` | After fixing auth | Missing, expired, revoked, or invalid bearer token. |
| 403 | `forbidden` | No | Token is valid but lacks the required scope or policy permission. |
| 404 | `not_found` | No | The resource does not exist in the authenticated tenant. Cross-tenant lookups also return 404. |
| 409 | `conflict` | Usually no | Resource state does not allow the requested transition. |
| 409 | `idempotency_key_conflict` | No | The key was already used for a different request fingerprint. |
| 409 | `idempotency_key_in_progress` | Yes | The first request for this idempotency key has not completed. |
| 422 | `validation_error` | After fixing payload | Request body or query parameters failed validation. |
| 422 | `period_closed` | After period unlock | The accounting period is locked for the requested mutation. |
| 429 | `rate_limited` | Yes | Retry after the `retry-after` header value. |
| 500 | `server_error` | Yes | Unexpected server failure. |
| 500 | `workflow_crashed` | Yes | A workflow raised unexpectedly. |

## Retry Guidance

Retry:

- `429 rate_limited` after `retry-after`.
- `409 idempotency_key_in_progress` with the same request and same key.
- `5xx` failures with an `Idempotency-Key` on `POST` requests.

Do not retry unchanged:

- `401 unauthorized`.
- `403 forbidden`.
- `404 not_found`.
- `409 idempotency_key_conflict`.
- `422 validation_error` or `422 period_closed`.

## Success Envelopes

Record endpoints generally return `id`, `object`, and `data`. List responses
return `object: "list"`, an array in `data`, and pagination metadata. Delete
responses identify the affected resource and include `deleted: true`.
Some actions and dataset queries have operation-specific success responses.
Use the schema for the operation in the running instance’s [OpenAPI specification](README.md).
