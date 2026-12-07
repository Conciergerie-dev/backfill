# API Versioning and Deprecation Policy

Backfill's public REST API version is the path prefix: `/v1`.

The OpenAPI `info.version` describes the generated specification package. It is
not a request negotiation mechanism and should not be used to select behavior.

## Compatibility Rules

Non-breaking changes may ship within `/v1`:

- New endpoints.
- New optional request fields.
- New response fields.
- New list filters or sort options.
- More specific validation errors for requests that were already invalid.
- New event types for outbound webhooks.

Breaking changes require either a new API version or an explicit compatibility
window:

- Removing or renaming response fields.
- Changing a field type.
- Changing the response envelope for an existing endpoint.
- Removing enum values or making optional request fields required.
- Changing idempotency, auth, tenant isolation, or scope semantics in a way that
  can reject previously valid requests.

Enum additions are usually additive, but clients with exhaustive enum handling
should treat unknown values as forward-compatible.

## Deprecation Headers

Deprecated endpoints, fields, aliases, or response shapes should include these
headers whenever the deprecation can be detected at response time:

```http
Deprecation: true
Sunset: Wed, 30 Sep 2026 00:00:00 GMT
Link: <https://docs.example.com/api/changelog#initial-public-api-v1>; rel="deprecation"
```

Policy:

- Default deprecation window: at least 90 days.
- Widely used endpoints or envelope changes: target at least 180 days.
- Security, legal, or data integrity fixes may have a shorter window or no
  window when continuing compatibility would be unsafe.

When a deprecated alias remains available, responses should prefer the
replacement endpoint or field in links, docs, and OpenAPI descriptions.

## Future Versions

The next breaking API version should use a new path prefix such as `/v2`. If a
header-based preview or compatibility mode is introduced before `/v2`, it must be
documented here and in the changelog before clients are asked to depend on it.
