# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.Assistant do
  @moduledoc "Assistant conversations and review proposals."
  use Ash.Domain, otp_app: :backfill_core

  authorization do
    authorize(:always)
  end

  resources do
    resource Backfill.Resources.Assistant.Conversation do
      define(:create_conversation, action: :create)
      define(:get_conversation, action: :read, get_by: [:id])
      define(:list_conversations, action: :read)
    end

    resource Backfill.Resources.Assistant.Message do
      define(:create_message, action: :create)
      define(:update_message, action: :update)
      define(:get_message, action: :read, get_by: [:id])
      define(:list_messages, action: :read)
    end

    resource Backfill.Resources.Assistant.Proposal do
      define(:create_proposal, action: :create)
      define(:update_proposal, action: :update)
      define(:get_proposal, action: :read, get_by: [:id])
      define(:list_proposals, action: :read)
    end
  end
end
