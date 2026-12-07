# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.MailDeliveryTest do
  use ExUnit.Case, async: false

  test "unconfigured sender neither invents an address nor sends mail" do
    previous_env = System.get_env("BACKFILL_MAIL_FROM")
    previous_config = Application.get_env(:backfill_core, :notification_from_email)
    System.delete_env("BACKFILL_MAIL_FROM")
    Application.delete_env(:backfill_core, :notification_from_email)

    on_exit(fn ->
      if previous_env, do: System.put_env("BACKFILL_MAIL_FROM", previous_env)

      if previous_config,
        do: Application.put_env(:backfill_core, :notification_from_email, previous_config)
    end)

    email =
      Backfill.Emails.generic_notification("reader@example.com", %{
        title: "Notice",
        body: "Synthetic"
      })

    assert is_nil(email.from)
    refute Backfill.MailDelivery.configured?()
    assert {:error, :mail_not_configured} = Backfill.MailDelivery.deliver(email)
  end

  test "notification email uses the operator's runtime sender" do
    previous = System.get_env("BACKFILL_MAIL_FROM")
    System.put_env("BACKFILL_MAIL_FROM", "books@example.com")

    on_exit(fn ->
      if previous,
        do: System.put_env("BACKFILL_MAIL_FROM", previous),
        else: System.delete_env("BACKFILL_MAIL_FROM")
    end)

    email =
      Backfill.Emails.generic_notification("reader@example.com", %{
        title: "Notice",
        body: "Synthetic"
      })

    assert email.from == {"Backfill", "books@example.com"}
  end

  test "all application mail delivery flows use the central boundary" do
    root = Path.expand("../../lib", __DIR__)

    violations =
      root
      |> Path.join("**/*.ex")
      |> Path.wildcard()
      |> Enum.reject(&String.ends_with?(&1, "/backfill/mail_delivery.ex"))
      |> Enum.filter(fn path ->
        path
        |> File.read!()
        |> String.contains?("Mailer.deliver(")
      end)

    assert violations == []
  end
end
