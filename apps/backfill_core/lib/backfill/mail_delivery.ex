# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.MailDelivery do
  @moduledoc "Central capability boundary for transactional email delivery."

  alias Backfill.Mailer
  alias Backfill.Platform.CapabilityBroker

  @doc "Sender address configured by the instance operator."
  def from_address do
    System.get_env("BACKFILL_MAIL_FROM") ||
      Application.get_env(:backfill_core, :notification_from_email)
  end

  @doc "Applies the configured sender, leaving email without a sender when mail is unconfigured."
  def put_sender(email, name) do
    case from_address() do
      address when is_binary(address) and address != "" ->
        Swoosh.Email.from(email, {name, address})

      _ ->
        email
    end
  end

  @doc "Whether a mail adapter is configured (local preview counts in development)."
  def configured? do
    config = Application.get_env(:backfill_core, Mailer, [])
    address = from_address()

    config[:adapter] not in [nil, Backfill.MailDelivery.DisabledAdapter] and
      is_binary(address) and address != ""
  end

  @spec deliver(Swoosh.Email.t(), keyword()) :: {:ok, term()} | {:error, term()}
  def deliver(email, opts \\ []) do
    with :ok <- CapabilityBroker.authorize(:mail),
         true <- configured?() do
      Mailer.deliver(email, opts)
    else
      false -> {:error, :mail_not_configured}
      error -> error
    end
  end
end
