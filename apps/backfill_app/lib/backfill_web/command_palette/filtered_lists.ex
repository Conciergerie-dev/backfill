# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.CommandPalette.FilteredLists do
  @moduledoc "Matches command palette queries to list filters and their navigation URLs."

  # Registry of list pages and their filterable options for structured search.
  # Enables queries like "paid invoices" -> /invoices?status=paid
  @filter_registry [
    %{
      name: "Invoices",
      path: "/invoices",
      icon: "hero-document-currency-dollar",
      aliases: ["invoice"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["draft"], value: "draft"},
            %{labels: ["open", "unpaid", "outstanding"], value: "open"},
            %{labels: ["paid", "settled"], value: "paid"},
            %{labels: ["void", "voided", "cancelled"], value: "void"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["csv"], value: "csv"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Credit Memos",
      path: "/credit-memos",
      icon: "hero-document-minus",
      aliases: ["credit memo", "credit memos", "credit"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["open"], value: "open"},
            %{labels: ["applied"], value: "applied"},
            %{labels: ["void", "voided"], value: "void"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["csv"], value: "csv"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Sales Receipts",
      path: "/sales-receipts",
      icon: "hero-arrow-down-circle",
      aliases: ["sales receipt", "receipt", "receipts"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["draft"], value: "draft"},
            %{labels: ["pending"], value: "pending"},
            %{labels: ["approved"], value: "approved"},
            %{labels: ["void", "voided"], value: "void"}
          ]
        },
        %{
          param: "category",
          options: [
            %{labels: ["services"], value: "services"},
            %{labels: ["product sales"], value: "product_sales"},
            %{labels: ["consulting"], value: "consulting"},
            %{labels: ["interest"], value: "interest"},
            %{labels: ["rental"], value: "rental"},
            %{labels: ["royalties"], value: "royalties"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["csv"], value: "csv"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Vendor Bills",
      path: "/vendor-bills",
      icon: "hero-document-minus",
      aliases: ["bills", "bill", "vendor bill"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["draft"], value: "draft"},
            %{labels: ["open", "unpaid", "outstanding"], value: "open"},
            %{labels: ["paid", "settled"], value: "paid"},
            %{labels: ["void", "voided"], value: "void"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["csv"], value: "csv"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Bill Payments",
      path: "/bill-payments",
      icon: "hero-banknotes",
      aliases: ["bill payment"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["completed"], value: "completed"},
            %{labels: ["pending"], value: "pending"},
            %{labels: ["void", "voided"], value: "void"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["csv"], value: "csv"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Payments",
      path: "/payments",
      icon: "hero-banknotes",
      aliases: ["payment"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["succeeded", "successful"], value: "succeeded"},
            %{labels: ["pending"], value: "pending"},
            %{labels: ["failed", "failure"], value: "failed"},
            %{labels: ["refunded", "refund"], value: "refunded"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["manual"], value: "manual"},
            %{labels: ["bank"], value: "bank"},
            %{labels: ["csv"], value: "csv"}
          ]
        }
      ]
    },
    %{
      name: "Expenses",
      path: "/expenses",
      icon: "hero-receipt-percent",
      aliases: ["expense"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["pending"], value: "pending"},
            %{labels: ["approved"], value: "approved"},
            %{labels: ["rejected"], value: "rejected"},
            %{labels: ["void", "voided"], value: "void"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["csv"], value: "csv"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Deposits",
      path: "/deposits",
      icon: "hero-arrow-down-on-square",
      aliases: ["deposit"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["pending"], value: "pending"},
            %{labels: ["deposited"], value: "deposited"},
            %{labels: ["void", "voided"], value: "void"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["csv"], value: "csv"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Payouts",
      path: "/payouts",
      icon: "hero-arrow-up-on-square",
      aliases: ["payout"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["paid"], value: "paid"},
            %{labels: ["pending"], value: "pending"},
            %{labels: ["in transit", "transit"], value: "in_transit"},
            %{labels: ["canceled", "cancelled"], value: "canceled"},
            %{labels: ["failed", "failure"], value: "failed"}
          ]
        },
        %{
          param: "reconciled",
          options: [
            %{labels: ["reconciled"], value: "yes"},
            %{labels: ["unreconciled", "not reconciled"], value: "no"}
          ]
        }
      ]
    },
    %{
      name: "Transfers",
      path: "/transfers",
      icon: "hero-arrows-right-left",
      aliases: ["transfer"],
      filters: [
        %{
          param: "status",
          options: [
            %{labels: ["draft"], value: "draft"},
            %{labels: ["approved"], value: "approved"},
            %{labels: ["void", "voided"], value: "void"}
          ]
        },
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["csv"], value: "csv"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Customers",
      path: "/customers",
      icon: "hero-user-group",
      aliases: ["customer"],
      filters: [
        %{
          param: "source",
          options: [
            %{labels: ["stripe"], value: "stripe"},
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Vendors",
      path: "/vendors",
      icon: "hero-building-storefront",
      aliases: ["vendor"],
      filters: [
        %{
          param: "source",
          options: [
            %{labels: ["quickbooks", "qbo"], value: "qbo"},
            %{labels: ["api"], value: "api"}
          ]
        }
      ]
    },
    %{
      name: "Items",
      path: "/items",
      icon: "hero-cube",
      aliases: ["item", "products", "product", "services"],
      filters: [
        %{
          param: "type",
          options: [
            %{labels: ["service", "services"], value: "service"},
            %{labels: ["product", "products", "goods"], value: "good"}
          ]
        },
        %{
          param: "active",
          options: [
            %{labels: ["active"], value: "true"},
            %{labels: ["inactive", "disabled", "archived"], value: "false"}
          ]
        }
      ]
    },
    %{
      name: "Files",
      path: "/files",
      icon: "hero-folder-open",
      aliases: ["file cabinet", "uploads", "file", "upload"],
      filters: [
        %{
          param: "type",
          options: [
            %{labels: ["csv", "csv import", "spreadsheet"], value: "csv_import"},
            %{labels: ["document", "extraction", "scan"], value: "document_extraction"},
            %{labels: ["invoice attachment", "attachment"], value: "invoice_attachment"},
            %{labels: ["receipt", "expense receipt"], value: "expense_receipt"}
          ]
        },
        %{
          param: "status",
          options: [
            %{labels: ["pending"], value: "pending"},
            %{labels: ["committed", "done"], value: "committed"},
            %{labels: ["failed", "error"], value: "failed"}
          ]
        }
      ]
    }
  ]

  def search(query) do
    words = query |> String.downcase() |> String.split()

    if length(words) < 2 do
      []
    else
      matches =
        for resource <- @filter_registry,
            [_ | _] = remaining <- [match_resource_words(words, resource)],
            {param, value, label} <- match_filter_words(remaining, resource.filters) do
          %{
            type: :navigate,
            category: resource.name,
            icon: resource.icon,
            label: "#{label} #{resource.name}",
            description: "View #{String.downcase(resource.name)} filtered by #{param}",
            path: "#{resource.path}?#{param}=#{URI.encode_www_form(value)}"
          }
        end

      Enum.take(matches, 4)
    end
  end

  # Try to match query words against a resource name or its aliases.
  # Returns remaining words or nil.
  defp match_resource_words(words, resource) do
    all_names =
      [String.downcase(resource.name) | Enum.map(resource.aliases, &String.downcase/1)]

    Enum.find_value(all_names, fn name ->
      find_and_remove_phrase(words, String.split(name))
    end)
  end

  # Try to match remaining words against filter options.
  # Returns list of {param, value, display_label}.
  defp match_filter_words(words, filters) do
    for %{param: param, options: options} <- filters,
        %{labels: labels, value: value} <- options,
        label = Enum.find(labels, &find_and_remove_phrase(words, String.split(&1))) do
      display = label |> String.split() |> Enum.map_join(" ", &String.capitalize/1)
      {param, value, display}
    end
  end

  # Find a phrase (list of words) within a word list and return remaining words.
  # Tries each position in words to find a contiguous match.
  defp find_and_remove_phrase(words, phrase_words) do
    phrase_len = length(phrase_words)

    Enum.find_value(0..(length(words) - phrase_len), fn start ->
      chunk = Enum.slice(words, start, phrase_len)

      if chunk == phrase_words do
        Enum.slice(words, 0, start) ++ Enum.slice(words, start + phrase_len, length(words))
      end
    end)
  end
end
