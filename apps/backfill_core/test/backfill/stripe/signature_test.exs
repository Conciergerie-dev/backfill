# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Stripe.SignatureTest do
  use ExUnit.Case, async: true

  alias Backfill.Stripe.Signature

  test "verifies a valid signature" do
    secret = "whsec_test"
    payload = ~s({"object":"event"})
    timestamp = System.system_time(:second)

    signed_payload = "#{timestamp}.#{payload}"
    signature = :crypto.mac(:hmac, :sha256, secret, signed_payload) |> Base.encode16(case: :lower)
    header = "t=#{timestamp},v1=#{signature}"

    assert {:ok, ^timestamp} = Signature.verify(payload, header, secret)
  end

  test "rejects mismatched signature" do
    timestamp = System.system_time(:second)
    header = "t=#{timestamp},v1=deadbeef"

    assert {:error, :signature_mismatch} =
             Signature.verify(~s({"object":"event"}), header, "whsec_test")
  end

  test "rejects stale timestamps" do
    secret = "whsec_test"
    payload = "{}"
    timestamp = System.system_time(:second) - 400
    signed_payload = "#{timestamp}.#{payload}"
    signature = :crypto.mac(:hmac, :sha256, secret, signed_payload) |> Base.encode16(case: :lower)
    header = "t=#{timestamp},v1=#{signature}"

    assert {:error, :timestamp_too_old} = Signature.verify(payload, header, secret)
  end

  describe "verify/3 input validation" do
    test "rejects nil raw_body" do
      assert {:error, :invalid_arguments} = Signature.verify(nil, "t=1,v1=a", "s")
    end

    test "rejects non-binary signature_header" do
      assert {:error, :invalid_arguments} = Signature.verify("body", 123, "s")
    end

    test "rejects non-binary secret" do
      assert {:error, :invalid_arguments} = Signature.verify("body", "t=1,v1=a", nil)
    end
  end

  describe "verify/3 header parsing" do
    test "rejects header missing t= field" do
      assert {:error, :invalid_signature_format} = Signature.verify("body", "v1=abc", "secret")
    end

    test "rejects header missing v1= field" do
      assert {:error, :invalid_signature_format} = Signature.verify("body", "t=123", "secret")
    end

    test "rejects non-integer timestamp" do
      assert {:error, :invalid_signature_format} =
               Signature.verify("body", "t=abc,v1=def", "secret")
    end

    test "rejects completely malformed header" do
      assert {:error, :invalid_signature_format} = Signature.verify("body", "garbage", "secret")
    end
  end

  describe "verify/3 timestamp tolerance" do
    test "accepts timestamp exactly at tolerance boundary" do
      secret = "whsec_test"
      payload = "{}"
      timestamp = System.system_time(:second) - 300

      header = build_signature(payload, secret, timestamp)
      assert {:ok, ^timestamp} = Signature.verify(payload, header, secret)
    end

    test "rejects timestamp one second beyond tolerance" do
      secret = "whsec_test"
      payload = "{}"
      timestamp = System.system_time(:second) - 301

      header = build_signature(payload, secret, timestamp)
      assert {:error, :timestamp_too_old} = Signature.verify(payload, header, secret)
    end
  end

  describe "verify!/3" do
    test "returns {:ok, timestamp} on valid signature" do
      secret = "whsec_test"
      payload = ~s({"id":"evt_1"})
      timestamp = System.system_time(:second)

      header = build_signature(payload, secret, timestamp)
      assert {:ok, ^timestamp} = Signature.verify!(payload, header, secret)
    end

    test "raises on signature mismatch" do
      timestamp = System.system_time(:second)
      header = "t=#{timestamp},v1=deadbeef"

      assert_raise RuntimeError, ~r/signature_mismatch/, fn ->
        Signature.verify!("body", header, "whsec_test")
      end
    end

    test "raises on stale timestamp" do
      secret = "whsec_test"
      payload = "{}"
      timestamp = System.system_time(:second) - 400

      header = build_signature(payload, secret, timestamp)

      assert_raise RuntimeError, ~r/timestamp_too_old/, fn ->
        Signature.verify!(payload, header, secret)
      end
    end
  end

  defp build_signature(payload, secret, timestamp) do
    sig =
      :crypto.mac(:hmac, :sha256, secret, "#{timestamp}.#{payload}")
      |> Base.encode16(case: :lower)

    "t=#{timestamp},v1=#{sig}"
  end
end
