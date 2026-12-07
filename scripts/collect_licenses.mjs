// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
import { cpSync, existsSync, mkdirSync, readdirSync, readFileSync } from "node:fs";
import { join, resolve } from "node:path";

const destination = resolve(process.argv[2] ?? "tmp/release-licenses");
mkdirSync(destination, { recursive: true });
for (const file of ["LICENSE", "NOTICE"]) cpSync(file, join(destination, file));
cpSync("licenses", join(destination, "assets"), { recursive: true });

function copyNotices(source, target, depth = 0) {
  if (!existsSync(source)) return;
  for (const entry of readdirSync(source, { withFileTypes: true })) {
    const path = join(source, entry.name);
    if (entry.isFile() && /^(licen[cs]e|copying|notice)([._-]|$)/i.test(entry.name)) {
      mkdirSync(target, { recursive: true });
      cpSync(path, join(target, entry.name));
    } else if (entry.isDirectory() && /^(licenses?|legal)$/i.test(entry.name) && depth < 3) {
      copyNotices(path, join(target, entry.name), depth + 1);
    }
  }
}

// The SDK is a path dependency, so it has no entry in mix.lock.
const sdkDestination = join(destination, "elixir", "backfill_connector_sdk");
mkdirSync(sdkDestination, { recursive: true });
for (const file of ["LICENSE", "NOTICE"]) {
  cpSync(join("packages/connector-sdk", file), join(sdkDestination, file));
}

// Select locked dependencies, never arbitrary stale directories in a local cache.
for (const match of readFileSync("mix.lock", "utf8").matchAll(/^  "([^"]+)":/gm)) {
  copyNotices(join("deps", match[1]), join(destination, "elixir", match[1]));
}

const store = "node_modules/.pnpm";
if (existsSync(store)) {
  for (const packageDir of readdirSync(store, { withFileTypes: true })) {
    if (!packageDir.isDirectory() || packageDir.name === "node_modules") continue;
    const modules = join(store, packageDir.name, "node_modules");
    if (!existsSync(modules)) continue;
    for (const entry of readdirSync(modules, { withFileTypes: true })) {
      if (!entry.isDirectory()) continue;
      const source = join(modules, entry.name);
      if (entry.name.startsWith("@")) {
        for (const scoped of readdirSync(source, { withFileTypes: true })) {
          if (scoped.isDirectory()) copyNotices(join(source, scoped.name), join(destination, "javascript", packageDir.name, entry.name, scoped.name));
        }
      } else {
        copyNotices(source, join(destination, "javascript", packageDir.name, entry.name));
      }
    }
  }
}
console.log(`Collected dependency and asset notices in ${destination}`);
