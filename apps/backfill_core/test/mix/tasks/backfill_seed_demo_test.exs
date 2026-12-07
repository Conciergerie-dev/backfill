# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.SeedDemoTest do
  use Backfill.DataCase, async: false

  import ExUnit.CaptureIO

  alias Backfill.Domains.Platform
  alias Mix.Tasks.Backfill.SeedDemo

  test "rerunning the opt-in demo without --reset preserves an existing demo company" do
    tenant_id = Ecto.UUID.generate()

    tenant =
      Platform.create_tenant!(%{id: tenant_id, name: "Existing demo", slug: "scenario-demo"},
        tenant: tenant_id,
        authorize?: false
      )

    output = capture_io(fn -> SeedDemo.run(["--json"]) end)
    assert %{"existing" => true, "tenant_id" => ^tenant_id} = Jason.decode!(output)

    assert Platform.get_tenant!(tenant_id, tenant: tenant_id, authorize?: false).name ==
             tenant.name
  end
end
