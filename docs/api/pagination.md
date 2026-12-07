# API Pagination

Standard list endpoints return a Stripe-style list envelope:

```json
{
  "object": "list",
  "data": [
    {"id": "cus_123", "object": "customer", "data": {}}
  ],
  "pagination": {
    "page": 1,
    "limit": 50,
    "total_count": 137,
    "has_more": true
  }
}
```

## Parameters

| Parameter | Default | Maximum | Notes |
| --- | --- | --- | --- |
| `limit` | `50` | `200` | Number of records to return. |
| `page` | `1` | n/a | One-based page number. |

The effective offset is `(page - 1) * limit`.

Most list endpoints reject malformed pagination parameters before reaching the
controller. Use positive integers for both fields.

## Completion

Clients should page until `pagination.has_more` is `false`.

`pagination.total_count` describes the full filtered result set, not just the
current page. It can be used to show progress, but clients should still rely on
`has_more` for completion because filters and records may change while paging.

## Sorting

Endpoints that support sorting use a `sort` query parameter:

- `sort=created_at` sorts ascending.
- `sort=-created_at` sorts descending.
- Multiple fields may be comma-separated when the endpoint allows them.

Sort fields are allowlisted per endpoint. Unknown fields return
`422 validation_error` with a `sort` entry in `details` or `errors`.

## Filters

Filter validation is strict for normalized endpoints. Invalid enum, status, and
date filters return `422 validation_error` instead of being silently ignored.
Date filters use ISO `YYYY-MM-DD` unless the endpoint documents a full timestamp.

## Dates, Times, And Money

Date-only parameters are calendar dates in `YYYY-MM-DD` format. When a date
filter is applied to a timestamp-backed field, Backfill expands the boundary in
UTC: `start_date` begins at `00:00:00Z` and `end_date` ends at `23:59:59Z`.
Timestamp response fields are ISO 8601 UTC timestamps.

Money values are decimal strings, not floating-point numbers. Preserve them as
strings in API clients unless your decimal library can round-trip the value
without precision loss.
