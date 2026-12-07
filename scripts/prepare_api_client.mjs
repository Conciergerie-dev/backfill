// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
import { copyFileSync } from "node:fs";
for (const file of ["LICENSE", "NOTICE"]) copyFileSync(`../../${file}`, file);
