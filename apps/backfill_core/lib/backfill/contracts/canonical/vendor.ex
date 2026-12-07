# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.Vendor do
  @moduledoc """
  Canonical contract for persisted vendor payloads.
  """

  use Backfill.Contracts.Schema

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, label: "Source System")
    field(:connection_id, :string, identity: true, label: "Connection ID")
    field(:name, :string, required: true, label: "Name")
    field(:email, :string, label: "Email")
    field(:phone, :string, label: "Phone")
    field(:currency, :string, label: "Currency")
    field(:company_name, :string, label: "Company Name")
    field(:entity_type, :string, label: "Entity Type", enum: ~w(individual company))

    field(:parent_id, :string,
      label: "Parent ID",
      doc:
        "Source-system ID of another vendor record that this record rolls up to (e.g. a parent company or master vendor). Leave blank for top-level vendors."
    )

    field(:subsidiary_of_id, :string,
      label: "Subsidiary Of ID",
      doc:
        "Source-system ID of the parent business entity or subsidiary that this vendor belongs to in multi-entity accounting setups. Leave blank when the tenant does not use subsidiaries."
    )

    field(:default_expense_account_id, :uuid, label: "Default Expense Account ID")
    field(:accounts_payable_account_id, :uuid, label: "Accounts Payable Account ID")
    field(:category_ids, {:array, :string}, label: "Category IDs")
    field(:payment_terms, :string, label: "Payment Terms")
    field(:payment_method, :string, label: "Payment Method")
    field(:is_1099_eligible, :boolean, label: "1099 Eligible")
    field(:w9_on_file, :boolean, label: "W-9 On File")

    field(:tax_id_number, :string,
      label: "1099 TIN",
      doc:
        "Canonical US taxpayer identification number used for 1099 reporting. Store digits only; display/export surfaces should mask it unless the file is explicitly intended for filing."
    )

    field(:tax_id_type, :string,
      label: "1099 TIN Type",
      enum: ~w(ssn ein),
      doc: "US TIN type for 1099 reporting."
    )

    field(
      :address,
      object do
        prop(:line1, :string, label: "Line 1")
        prop(:line2, :string, label: "Line 2")
        prop(:city, :string, label: "City")
        prop(:state, :string, label: "State")
        prop(:postal_code, :string, label: "Postal Code")
        prop(:country, :string, label: "Country")
        prop(:country_code, :string, label: "Country Code")
        prop(:address_type, :string, label: "Address Type", enum: ~w(billing shipping mailing))
        prop(:metadata, :map, label: "Metadata")
      end,
      composite: true,
      label: "Address"
    )

    field(
      :billing_address,
      object do
        prop(:line1, :string, label: "Line 1")
        prop(:line2, :string, label: "Line 2")
        prop(:city, :string, label: "City")
        prop(:state, :string, label: "State")
        prop(:postal_code, :string, label: "Postal Code")
        prop(:country, :string, label: "Country")
        prop(:country_code, :string, label: "Country Code")
        prop(:address_type, :string, label: "Address Type", enum: ~w(billing shipping mailing))
        prop(:metadata, :map, label: "Metadata")
      end,
      composite: true,
      label: "Billing Address"
    )

    field(
      :shipping_address,
      object do
        prop(:line1, :string, label: "Line 1")
        prop(:line2, :string, label: "Line 2")
        prop(:city, :string, label: "City")
        prop(:state, :string, label: "State")
        prop(:postal_code, :string, label: "Postal Code")
        prop(:country, :string, label: "Country")
        prop(:country_code, :string, label: "Country Code")
        prop(:address_type, :string, label: "Address Type", enum: ~w(billing shipping mailing))
        prop(:metadata, :map, label: "Metadata")
      end,
      composite: true,
      label: "Shipping Address"
    )

    field(
      :contacts,
      array_of(
        object do
          prop(:name, :string, label: "Name")
          prop(:email, :string, label: "Email")
          prop(:phone, :string, label: "Phone")
          prop(:title, :string, label: "Title")
          prop(:role, :string, label: "Role")
          prop(:is_primary, :boolean, label: "Primary")
          prop(:metadata, :map, label: "Metadata")
        end
      ),
      composite: true,
      label: "Contacts"
    )

    field(
      :tax_ids,
      array_of(
        object do
          prop(:type, :string,
            label: "Type",
            doc:
              "Tax ID kind, such as ein, ssn, itin, vat, gst, abn, or another country-specific identifier."
          )

          prop(:value, :string,
            label: "Value",
            doc:
              "Tax identifier value as registered with the issuing authority, for example 12-3456789 for a US EIN."
          )

          prop(:country, :string,
            label: "Country",
            doc:
              "ISO 3166-1 alpha-2 country code of the issuing authority, such as US for an EIN or GB for a UK VAT number."
          )
        end
      ),
      composite: true,
      label: "Tax IDs",
      doc:
        "Government-issued tax identifiers for the vendor, such as US EIN, SSN, or ITIN (used for 1099 reporting), or country-specific VAT, GST, or ABN registrations."
    )

    field(:dimensions, :map, composite: true, label: "Dimensions")
    field(:metadata, :map, default: %{}, composite: true, label: "Metadata")
  end
end
