#!/usr/bin/env node

// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

import { spawnSync } from "node:child_process";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const dirname = path.dirname(fileURLToPath(import.meta.url));
const packageRoot = path.resolve(dirname, "..");
const repoRoot = path.resolve(packageRoot, "../..");
const defaultOutput = path.join(packageRoot, "src/generated/openapi.ts");

const args = parseArgs(process.argv.slice(2));
const spec = await loadSpec(args);
const output = renderClient(spec);
const outputPath = path.resolve(packageRoot, args.output ?? defaultOutput);

if (args.check) {
  const current = await readFile(outputPath, "utf8");

  if (current !== output) {
    console.error(`${path.relative(repoRoot, outputPath)} is out of date.`);
    console.error("Run: pnpm --filter @backfill-io/api-client generate");
    process.exit(1);
  }

  console.log(`${path.relative(repoRoot, outputPath)} is up to date.`);
} else {
  await mkdir(path.dirname(outputPath), { recursive: true });
  await writeFile(outputPath, output);
  console.log(`Generated ${path.relative(repoRoot, outputPath)}`);
}

function parseArgs(argv) {
  const parsed = {
    check: false,
    input: undefined,
    output: undefined,
    url: undefined,
  };

  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];

    if (arg === "--check") {
      parsed.check = true;
    } else if (arg === "--input") {
      parsed.input = argv[++index];
    } else if (arg === "--output") {
      parsed.output = argv[++index];
    } else if (arg === "--url") {
      parsed.url = argv[++index];
    } else {
      throw new Error(`Unknown argument: ${arg}`);
    }
  }

  return parsed;
}

async function loadSpec(options) {
  if (options.input) {
    return JSON.parse(
      await readFile(path.resolve(repoRoot, options.input), "utf8"),
    );
  }

  if (options.url) {
    const response = await fetch(options.url);
    if (!response.ok)
      throw new Error(`Failed to fetch ${options.url}: ${response.status}`);
    return response.json();
  }

  return loadSpecFromMix();
}

function loadSpecFromMix() {
  const code = "IO.puts(Jason.encode!(Backfill.OpenAPI.Builder.build_spec()))";

  const result = spawnSync("mix", ["run", "-e", code], {
    cwd: path.join(repoRoot, "apps/backfill_core"),
    encoding: "utf8",
    env: { ...process.env, MIX_ENV: process.env.MIX_ENV ?? "test" },
  });

  if (result.status !== 0) {
    process.stderr.write(result.stderr);
    process.stdout.write(result.stdout);
    throw new Error("Failed to build OpenAPI spec with mix run.");
  }

  const start = result.stdout.indexOf("{");
  if (start === -1)
    throw new Error("mix run did not print an OpenAPI JSON object.");

  return JSON.parse(result.stdout.slice(start));
}

function renderClient(spec) {
  const operations = collectOperations(spec);
  const schemas = spec.components?.schemas ?? {};

  return `${header(spec)}

export interface Components {
  schemas: {
${Object.entries(schemas)
  .sort(([left], [right]) => left.localeCompare(right))
  .map(([name, schema]) => `    ${quoteKey(name)}: ${schemaToType(schema, 4)};`)
  .join("\n")}
  };
}

export type ComponentSchemas = Components["schemas"];

export interface OperationMap {
${operations.map(renderOperationType).join("\n")}
}

export type OperationId = keyof OperationMap;
export type OperationPathParams<K extends OperationId> = OperationMap[K]["pathParams"];
export type OperationQuery<K extends OperationId> = OperationMap[K]["query"];
export type OperationBody<K extends OperationId> = OperationMap[K]["body"];
export type OperationResponse<K extends OperationId> = OperationMap[K]["response"];

export const operations = {
${operations
  .map(
    (operation) =>
      `  ${quoteKey(operation.operationId)}: { method: ${JSON.stringify(
        operation.method.toUpperCase(),
      )}, path: ${JSON.stringify(operation.path)} },`,
  )
  .join("\n")}
} as const satisfies {
  [K in OperationId]: {
    method: OperationMap[K]["method"];
    path: OperationMap[K]["path"];
  };
};
`;
}

function header(spec) {
  return `// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
// Generated from Backfill OpenAPI ${spec.info?.version ?? "unknown"}.
// Do not edit by hand. Run: pnpm --filter @backfill-io/api-client generate
`;
}

function collectOperations(spec) {
  const paths = spec.paths ?? {};
  const operations = [];

  for (const [apiPath, methods] of Object.entries(paths)) {
    for (const [method, operation] of Object.entries(methods)) {
      if (!operation?.operationId) continue;

      const parameters = operation.parameters ?? [];
      const requestSchema =
        operation.requestBody?.content?.["application/json"]?.schema ??
        undefined;
      const responseSchema = successResponseSchema(operation.responses ?? {});

      operations.push({
        method,
        operationId: operation.operationId,
        path: apiPath,
        pathParams: parameters.filter((parameter) => parameter.in === "path"),
        queryParams: parameters.filter((parameter) => parameter.in === "query"),
        requestSchema,
        responseSchema,
      });
    }
  }

  return operations.sort((left, right) =>
    left.operationId.localeCompare(right.operationId),
  );
}

function successResponseSchema(responses) {
  const status = Object.keys(responses)
    .filter((code) => code.startsWith("2"))
    .sort()[0];

  return responses[status]?.content?.["application/json"]?.schema;
}

function renderOperationType(operation) {
  return `  ${quoteKey(operation.operationId)}: {
    method: ${JSON.stringify(operation.method.toUpperCase())};
    path: ${JSON.stringify(operation.path)};
    pathParams: ${paramsToType(operation.pathParams, true, 4)};
    query: ${paramsToType(operation.queryParams, false, 4)};
    body: ${operation.requestSchema ? schemaToType(operation.requestSchema, 4) : "never"};
    response: ${operation.responseSchema ? schemaToType(operation.responseSchema, 4) : "unknown"};
  };
`;
}

function paramsToType(parameters, allRequired, indentLevel) {
  if (parameters.length === 0) return "Record<string, never>";

  const indentText = indent(indentLevel);
  const childIndent = indent(indentLevel + 2);
  const fields = parameters
    .map((parameter) => {
      const optional = allRequired || parameter.required ? "" : "?";
      return `${childIndent}${quoteKey(parameter.name)}${optional}: ${schemaToType(
        parameter.schema ?? { type: "string" },
        indentLevel + 2,
      )};`;
    })
    .join("\n");

  return `{\n${fields}\n${indentText}}`;
}

function schemaToType(schema, indentLevel = 0) {
  if (!schema) return "unknown";
  if (schema.$ref) return refToType(schema.$ref);

  if (schema.allOf) {
    return schema.allOf
      .map((part) => wrapIntersection(schemaToType(part, indentLevel)))
      .join(" & ");
  }

  if (schema.oneOf || schema.anyOf) {
    return (schema.oneOf ?? schema.anyOf)
      .map((part) => schemaToType(part, indentLevel))
      .join(" | ");
  }

  const typeList = Array.isArray(schema.type)
    ? schema.type
    : [schema.type].filter(Boolean);
  const nullable = typeList.includes("null");

  if (schema.enum) {
    const values = schema.enum.map((value) => JSON.stringify(value));
    if (nullable) values.push("null");
    return values.join(" | ");
  }

  const primaryType = typeList.find((type) => type !== "null");
  const rendered = schemaTypeToTypeScript(schema, primaryType, indentLevel);

  return nullable ? `${rendered} | null` : rendered;
}

function schemaTypeToTypeScript(schema, type, indentLevel) {
  if (schema.properties) return objectToType(schema, indentLevel);

  switch (type) {
    case "array":
      return `Array<${schemaToType(schema.items ?? {}, indentLevel)}>`;
    case "boolean":
      return "boolean";
    case "integer":
    case "number":
      return "number";
    case "object":
      if (schema.additionalProperties) {
        return `Record<string, ${schemaToType(schema.additionalProperties, indentLevel)}>`;
      }
      return "Record<string, unknown>";
    case "string":
      return "string";
    default:
      return "unknown";
  }
}

function objectToType(schema, indentLevel) {
  const required = new Set(schema.required ?? []);
  const entries = Object.entries(schema.properties ?? {});

  if (entries.length === 0) return "Record<string, unknown>";

  const indentText = indent(indentLevel);
  const childIndent = indent(indentLevel + 2);
  const fields = entries
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([name, property]) => {
      const optional = required.has(name) ? "" : "?";
      return `${childIndent}${quoteKey(name)}${optional}: ${schemaToType(
        property,
        indentLevel + 2,
      )};`;
    })
    .join("\n");

  return `{\n${fields}\n${indentText}}`;
}

function refToType(ref) {
  return `ComponentSchemas[${JSON.stringify(ref.replace("#/components/schemas/", ""))}]`;
}

function wrapIntersection(type) {
  return type.includes("\n") ? `(${type})` : type;
}

function quoteKey(key) {
  return /^[A-Za-z_$][A-Za-z0-9_$]*$/.test(key) ? key : JSON.stringify(key);
}

function indent(level) {
  return " ".repeat(level);
}
