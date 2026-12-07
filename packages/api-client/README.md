# Backfill REST API Client

`@backfill-io/api-client` is the generated TypeScript client surface for the
public Backfill REST API.

The generated operation map and request/response types live in
`src/generated/openapi.ts`. Refresh them from the current OpenAPI builder:

```bash
pnpm --filter @backfill-io/api-client generate
```

The generator can also read a saved OpenAPI JSON file:

```bash
pnpm --filter @backfill-io/api-client generate -- --input ./openapi.json
```

## Usage

```ts
import { BackfillApiClient } from "@backfill-io/api-client";

const client = new BackfillApiClient({
  token: process.env.BACKFILL_API_TOKEN!,
  baseUrl: process.env.BACKFILL_PUBLIC_URL!,
});

const accounts = await client.operation("listAccount", {
  query: { limit: 50, page: 1 },
});
```

`baseUrl` is required and uses the same origin as your Backfill web UI.

Use `idempotencyKey` for mutating `POST` requests:

```ts
await client.operation("createCustomer", {
  body: { name: "Acme Inc." },
  idempotencyKey: "customer-import-0001",
});
```
