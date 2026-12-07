# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.EmailsTest do
  use ExUnit.Case, async: true

  alias Backfill.Emails

  describe "import_failed/2" do
    test "builds a valid Swoosh.Email" do
      email =
        Emails.import_failed("user@example.com", %{
          tenant_name: "Acme",
          error_summary: "connection timeout",
          connector: "stripe",
          stream: "payments",
          link: "/imports"
        })

      assert %Swoosh.Email{} = email
      assert email.subject == "Import failed: stripe"
      assert [{_, "user@example.com"}] = email.to
      assert email.html_body =~ "Your stripe import didn't finish."
      assert email.html_body =~ "connection timeout"
      assert email.html_body =~ "Review and retry the import"
      assert email.text_body =~ "The payments import for Acme stopped with an error"
      assert email.headers["X-PM-Message-Stream"] == "outbound"
    end
  end

  describe "connection_degraded/2" do
    test "builds a valid Swoosh.Email" do
      email =
        Emails.connection_degraded("user@example.com", %{
          connection_name: "Stripe",
          consecutive_failures: 3,
          link: "/connections"
        })

      assert %Swoosh.Email{} = email
      assert email.subject == "Stripe is having trouble syncing"
      assert email.html_body =~ "Stripe has failed 3 syncs in a row."
      assert email.html_body =~ "Recent syncs failed. Your data may lag until it recovers."
    end
  end

  describe "connection_unhealthy/2" do
    test "builds a valid Swoosh.Email" do
      email =
        Emails.connection_unhealthy("user@example.com", %{
          connection_name: "Stripe",
          last_success_at: ~U[2026-07-01 12:00:00Z],
          link: "/connections"
        })

      assert %Swoosh.Email{} = email
      assert email.subject == "Action needed: Stripe is offline"
      assert email.html_body =~ "Stripe has stopped syncing."
      assert email.html_body =~ "The last successful sync was Jul 1, 2026"
    end
  end

  describe "invite_sent/2" do
    test "builds a valid Swoosh.Email" do
      email =
        Emails.invite_sent("admin@example.com", %{
          title: "Invite sent",
          body: "Invitation sent to new@example.com",
          invited_email: "new@example.com"
        })

      assert %Swoosh.Email{} = email
      assert email.subject =~ "Invitation sent to new@example.com"
      assert email.html_body =~ "Invitation Sent"
    end
  end

  describe "escaping" do
    test "HTML-escapes user input" do
      email =
        Emails.import_failed("user@example.com", %{
          error_summary: "<script>alert('xss')</script>",
          connector: "stripe",
          stream: "payments"
        })

      refute email.html_body =~ "<script>"
      assert email.html_body =~ "&lt;script&gt;"
    end
  end

  describe "unsubscribe metadata" do
    test "digest headers retain signed-URL one-click POST delivery" do
      url = "https://example.com/email/unsubscribe?token=signed-token"

      for category <- [:digest_daily, :digest_weekly] do
        email =
          Emails.digest_notification("user@example.com", %{
            type: category,
            email_category: category,
            unsubscribe_url: url
          })

        assert email.headers["List-Unsubscribe"] == "<#{url}>"
        assert email.headers["List-Unsubscribe-Post"] == "List-Unsubscribe=One-Click"
        assert email.text_body =~ url
      end
    end

    test "does not add unsubscribe metadata when no category is provided" do
      email =
        Emails.invite_sent("admin@example.com", %{
          title: "Welcome",
          body: "Welcome to Backfill",
          invited_email: "new@example.com",
          unsubscribe_url: "https://example.com/email/unsubscribe?token=abc"
        })

      assert email.headers["X-PM-Message-Stream"] == "outbound"
      refute email.headers["List-Unsubscribe"]
      refute email.headers["List-Unsubscribe-Post"]
      refute email.html_body =~ "Unsubscribe from these emails"
      refute email.text_body =~ "https://example.com/email/unsubscribe?token=abc"
    end
  end
end
