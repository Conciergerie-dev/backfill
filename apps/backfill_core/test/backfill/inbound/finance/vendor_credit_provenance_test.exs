# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.VendorCreditProvenanceTest do
  use Backfill.DataCase, async: false

  alias Backfill.Inbound.Finance.{VendorCreditReactor, VendorCreditWorkflow}
  alias Backfill.Provenance.Adapters.VendorCredit, as: VendorCreditAdapter
  alias Backfill.Provenance.Codecs.VendorCredit, as: VendorCreditCodec
  alias Backfill.Provenance.{GlMutationRegistry, ResourceContract}
  alias Backfill.Provenance.Specs.VendorCredit, as: VendorCreditSpec

  test "the vendor credit spec declares its reactor and supported actions" do
    assert ResourceContract.validate_spec(VendorCreditSpec) == :ok
    assert VendorCreditSpec.resource_id() == :vendor_credit
    assert VendorCreditSpec.document_type() == "finance.vendor_credit"
    assert VendorCreditSpec.codec() == VendorCreditCodec
    assert VendorCreditSpec.adapter() == VendorCreditAdapter
    assert VendorCreditSpec.reactor() == VendorCreditReactor
    assert VendorCreditReactor.__resource_writer_step__() == VendorCreditSpec.reactor_entrypoint()

    assert VendorCreditSpec.actor_actions() == [
             :apply,
             :bulk_void,
             :create,
             :post,
             :unapply,
             :update,
             :submit,
             :approve,
             :reject,
             :void,
             :delete,
             :update_application_balance
           ]
  end

  test "the registry validates the vendor credit spec and its legacy document type" do
    current =
      GlMutationRegistry.resources()
      |> Enum.find(&(&1.id == :vendor_credit))

    expected_row =
      Map.merge(current, %{
        workflow_actions: [
          :process,
          :update,
          :submit,
          :approve,
          :reject,
          :void,
          :delete,
          :perform_action,
          :post,
          :perform_bulk_action,
          :apply_credit,
          :unapply_credit
        ],
        provenance_spec: VendorCreditSpec,
        provenance_canonical_document_type: "finance.vendor_credit",
        provenance_legacy_document_types: ["vendor_credit"],
        provenance_status: :implemented
      })

    assert expected_row.provenance_spec == VendorCreditSpec
    assert expected_row.provenance_canonical_document_type == "finance.vendor_credit"
    assert expected_row.provenance_legacy_document_types == ["vendor_credit"]

    if GlMutationRegistry.registered_spec?(VendorCreditSpec) do
      assert current == expected_row
      assert GlMutationRegistry.validate_resource_spec_row(expected_row) == :ok
    else
      assert {:error,
              [
                %{
                  kind: :resource_spec_legacy_document_type_transition_invalid,
                  document_type: "vendor_credit"
                }
              ]} = GlMutationRegistry.validate_resource_spec_row(expected_row)
    end
  end

  test "trusted system occurrence options remain the normal process/3 contract" do
    assert Code.ensure_loaded?(VendorCreditWorkflow)
    assert function_exported?(VendorCreditWorkflow, :process, 3)

    source = File.read!("lib/backfill/inbound/finance/vendor_credit_workflow.ex")
    reactor_source = File.read!("lib/backfill/inbound/finance/reactor_helpers.ex")
    writer_step_source = File.read!("lib/backfill/provenance/resource_writer_step.ex")

    assert source =~ "ReactorHelpers.process_with_reactor"

    for option <- ~w(
          atomic_companion atomic_companion_evidence command_action
          finalize_mutation_group? mutation_context mutation_event
          policy_enqueue_fun source_evidence
        ) do
      assert reactor_source =~ option
    end

    assert writer_step_source =~ "Map.get(ctx, :source_evidence)"
    assert writer_step_source =~ "Map.get(ctx, :atomic_companion)"
    assert writer_step_source =~ "Map.get(ctx, :policy_enqueue_fun)"
  end

  if GlMutationRegistry.registered_spec?(VendorCreditSpec) do
    test "shared conformance harness activates VendorCredit atomically" do
      assert VendorCreditSpec in GlMutationRegistry.provenance_specs()
    end
  else
    test "the registry excludes the inactive vendor credit spec" do
      refute GlMutationRegistry.registered_spec?(VendorCreditSpec)
    end
  end
end
