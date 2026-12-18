# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.SDK.ValidationTest do
  use ExUnit.Case, async: true

  alias Backfill.Connectors.SDK.Validation

  describe "validate_required/2" do
    test "passes when all required fields present" do
      attrs = %{api_key: "sk_123", url: "https://example.com"}
      {_attrs, errors} = Validation.validate_required(attrs, [:api_key, :url])
      assert errors == %{}
    end

    test "returns errors for missing fields" do
      attrs = %{}
      {_attrs, errors} = Validation.validate_required(attrs, [:api_key, :url])
      assert errors[:api_key] == "is required"
      assert errors[:url] == "is required"
    end

    test "returns error for nil fields" do
      attrs = %{api_key: nil}
      {_attrs, errors} = Validation.validate_required(attrs, [:api_key])
      assert errors[:api_key] == "is required"
    end

    test "returns error for empty string fields" do
      attrs = %{api_key: ""}
      {_attrs, errors} = Validation.validate_required(attrs, [:api_key])
      assert errors[:api_key] == "is required"
    end

    test "works with string keys" do
      attrs = %{"api_key" => "sk_123"}
      {_attrs, errors} = Validation.validate_required(attrs, [:api_key])
      assert errors == %{}
    end

    test "preserves original attrs in tuple" do
      attrs = %{api_key: "sk_123"}
      {returned_attrs, _errors} = Validation.validate_required(attrs, [:api_key])
      assert returned_attrs == attrs
    end
  end

  describe "validate_format/3" do
    test "validates starts_with" do
      {_attrs, errors} =
        %{api_key: "sk_123"}
        |> Validation.validate_required([:api_key])
        |> Validation.validate_format(:api_key, starts_with: "sk_")

      assert errors == %{}
    end

    test "returns error for starts_with mismatch" do
      {_attrs, errors} =
        %{api_key: "pk_123"}
        |> Validation.validate_required([:api_key])
        |> Validation.validate_format(:api_key, starts_with: "sk_")

      assert errors[:api_key] == "must start with 'sk_'"
    end

    test "validates ends_with" do
      {_attrs, errors} =
        %{file: "data.csv"}
        |> Validation.validate_required([:file])
        |> Validation.validate_format(:file, ends_with: ".csv")

      assert errors == %{}
    end

    test "returns error for ends_with mismatch" do
      {_attrs, errors} =
        %{file: "data.txt"}
        |> Validation.validate_required([:file])
        |> Validation.validate_format(:file, ends_with: ".csv")

      assert errors[:file] == "must end with '.csv'"
    end

    test "validates regex match" do
      {_attrs, errors} =
        %{code: "ABC-123"}
        |> Validation.validate_required([:code])
        |> Validation.validate_format(:code, matches: ~r/^[A-Z]+-\d+$/)

      assert errors == %{}
    end

    test "returns error for regex mismatch" do
      {_attrs, errors} =
        %{code: "invalid"}
        |> Validation.validate_required([:code])
        |> Validation.validate_format(:code, matches: ~r/^[A-Z]+-\d+$/)

      assert errors[:code] == "has invalid format"
    end

    test "uses custom message" do
      {_attrs, errors} =
        %{code: "bad"}
        |> Validation.validate_required([:code])
        |> Validation.validate_format(:code,
          matches: ~r/^[A-Z]+$/,
          message: "must be uppercase"
        )

      assert errors[:code] == "must be uppercase"
    end

    test "skips validation when allow_blank and value is nil" do
      {_attrs, errors} =
        %{optional: nil}
        |> Validation.validate_required([])
        |> Validation.validate_format(:optional, starts_with: "x", allow_blank: true)

      assert errors == %{}
    end

    test "validates min_length" do
      {_attrs, errors} =
        %{password: "short"}
        |> Validation.validate_required([:password])
        |> Validation.validate_format(:password, min_length: 8)

      assert errors[:password] == "must be at least 8 characters"
    end

    test "validates max_length" do
      {_attrs, errors} =
        %{code: "toolongvalue"}
        |> Validation.validate_required([:code])
        |> Validation.validate_format(:code, max_length: 5)

      assert errors[:code] == "must be at most 5 characters"
    end
  end

  describe "validate_url/3" do
    test "accepts valid https URL" do
      {_attrs, errors} =
        %{url: "https://example.com"}
        |> Validation.validate_required([:url])
        |> Validation.validate_url(:url)

      assert errors == %{}
    end

    test "accepts valid http URL" do
      {_attrs, errors} =
        %{url: "http://example.com"}
        |> Validation.validate_required([:url])
        |> Validation.validate_url(:url)

      assert errors == %{}
    end

    test "rejects invalid URL" do
      {_attrs, errors} =
        %{url: "not-a-url"}
        |> Validation.validate_required([:url])
        |> Validation.validate_url(:url)

      assert errors[:url] == "must be a valid URL"
    end

    test "enforces scheme restrictions" do
      {_attrs, errors} =
        %{url: "http://example.com"}
        |> Validation.validate_required([:url])
        |> Validation.validate_url(:url, schemes: ["https"])

      assert errors[:url] == "must use https protocol"
    end

    test "skips when allow_blank and value is nil" do
      {_attrs, errors} =
        %{url: nil}
        |> Validation.validate_required([])
        |> Validation.validate_url(:url, allow_blank: true)

      assert errors == %{}
    end

    test "uses custom message" do
      {_attrs, errors} =
        %{url: "bad"}
        |> Validation.validate_required([:url])
        |> Validation.validate_url(:url, message: "enter a valid webhook URL")

      assert errors[:url] == "enter a valid webhook URL"
    end
  end

  describe "validate_email/3" do
    test "accepts valid email" do
      {_attrs, errors} =
        %{email: "user@example.com"}
        |> Validation.validate_required([:email])
        |> Validation.validate_email(:email)

      assert errors == %{}
    end

    test "rejects email without @" do
      {_attrs, errors} =
        %{email: "notanemail"}
        |> Validation.validate_required([:email])
        |> Validation.validate_email(:email)

      assert errors[:email] == "must be a valid email address"
    end

    test "rejects email without domain" do
      {_attrs, errors} =
        %{email: "user@"}
        |> Validation.validate_required([:email])
        |> Validation.validate_email(:email)

      assert errors[:email] == "must be a valid email address"
    end

    test "skips when allow_blank and value is nil" do
      {_attrs, errors} =
        %{email: nil}
        |> Validation.validate_required([])
        |> Validation.validate_email(:email, allow_blank: true)

      assert errors == %{}
    end

    test "uses custom message" do
      {_attrs, errors} =
        %{email: "bad"}
        |> Validation.validate_required([:email])
        |> Validation.validate_email(:email, message: "provide a work email")

      assert errors[:email] == "provide a work email"
    end
  end

  describe "validate_inclusion/4" do
    test "accepts value in list" do
      {_attrs, errors} =
        %{env: "production"}
        |> Validation.validate_required([:env])
        |> Validation.validate_inclusion(:env, ["production", "sandbox"])

      assert errors == %{}
    end

    test "rejects value not in list" do
      {_attrs, errors} =
        %{env: "staging"}
        |> Validation.validate_required([:env])
        |> Validation.validate_inclusion(:env, ["production", "sandbox"])

      assert errors[:env] =~ "must be one of:"
    end

    test "skips when allow_blank and value is nil" do
      {_attrs, errors} =
        %{env: nil}
        |> Validation.validate_required([])
        |> Validation.validate_inclusion(:env, ["a", "b"], allow_blank: true)

      assert errors == %{}
    end

    test "uses custom message" do
      {_attrs, errors} =
        %{env: "bad"}
        |> Validation.validate_required([:env])
        |> Validation.validate_inclusion(:env, ["a", "b"], message: "pick a valid env")

      assert errors[:env] == "pick a valid env"
    end
  end

  describe "validate_length/3" do
    test "passes for min length" do
      {_attrs, errors} =
        %{password: "longpassword"}
        |> Validation.validate_required([:password])
        |> Validation.validate_length(:password, min: 8)

      assert errors == %{}
    end

    test "fails for min length" do
      {_attrs, errors} =
        %{password: "short"}
        |> Validation.validate_required([:password])
        |> Validation.validate_length(:password, min: 8)

      assert errors[:password] == "must be at least 8 characters"
    end

    test "passes for max length" do
      {_attrs, errors} =
        %{code: "abc"}
        |> Validation.validate_required([:code])
        |> Validation.validate_length(:code, max: 10)

      assert errors == %{}
    end

    test "fails for max length" do
      {_attrs, errors} =
        %{code: "this is way too long"}
        |> Validation.validate_required([:code])
        |> Validation.validate_length(:code, max: 5)

      assert errors[:code] == "must be at most 5 characters"
    end

    test "passes for exact length" do
      {_attrs, errors} =
        %{code: "123456"}
        |> Validation.validate_required([:code])
        |> Validation.validate_length(:code, is: 6)

      assert errors == %{}
    end

    test "fails for exact length" do
      {_attrs, errors} =
        %{code: "12345"}
        |> Validation.validate_required([:code])
        |> Validation.validate_length(:code, is: 6)

      assert errors[:code] == "must be exactly 6 characters"
    end

    test "skips when allow_blank and value is nil" do
      {_attrs, errors} =
        %{code: nil}
        |> Validation.validate_required([])
        |> Validation.validate_length(:code, min: 3, allow_blank: true)

      assert errors == %{}
    end
  end

  describe "to_result/1" do
    test "returns :ok when no errors" do
      assert :ok = Validation.to_result({%{}, %{}})
    end

    test "returns error tuple when errors present" do
      errors = %{api_key: "is required", url: "must be a valid URL"}
      assert {:error, ^errors} = Validation.to_result({%{}, errors})
    end
  end

  describe "get_field/2" do
    test "gets atom key" do
      assert Validation.get_field(%{api_key: "sk_123"}, :api_key) == "sk_123"
    end

    test "falls back to string key when atom key missing" do
      assert Validation.get_field(%{"api_key" => "sk_123"}, :api_key) == "sk_123"
    end

    test "gets string key" do
      assert Validation.get_field(%{"api_key" => "sk_123"}, "api_key") == "sk_123"
    end

    test "returns nil for missing key" do
      assert Validation.get_field(%{}, :api_key) == nil
    end
  end

  describe "normalize_field/1" do
    test "returns atom as-is" do
      assert Validation.normalize_field(:api_key) == :api_key
    end

    test "converts existing string to atom" do
      # :api_key already exists as an atom from the test above
      assert Validation.normalize_field("api_key") == :api_key
    end

    test "returns unknown string as-is without creating an atom" do
      unknown = "unknown_validation_field_#{System.unique_integer([:positive])}"

      assert Validation.normalize_field(unknown) == unknown

      assert_raise ArgumentError, fn ->
        String.to_existing_atom(unknown)
      end
    end
  end

  describe "chaining validations end-to-end" do
    test "accumulates errors from multiple validations" do
      result =
        %{api_key: "", url: "not-a-url", env: "staging"}
        |> Validation.validate_required([:api_key, :url, :env])
        |> Validation.validate_url(:url)
        |> Validation.validate_inclusion(:env, ["production", "sandbox"])
        |> Validation.to_result()

      assert {:error, errors} = result
      assert errors[:api_key] == "is required"
      assert errors[:url]
      assert errors[:env]
    end

    test "returns :ok when all validations pass" do
      result =
        %{api_key: "sk_test_123", url: "https://api.example.com", env: "production"}
        |> Validation.validate_required([:api_key, :url, :env])
        |> Validation.validate_format(:api_key, starts_with: "sk_")
        |> Validation.validate_url(:url)
        |> Validation.validate_inclusion(:env, ["production", "sandbox"])
        |> Validation.to_result()

      assert :ok = result
    end
  end
end
