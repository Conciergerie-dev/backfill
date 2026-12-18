# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

build_path = Mix.Project.build_path()

credo_build_path =
  [build_path, Path.join(Path.dirname(build_path), "dev")]
  |> Enum.find(&File.dir?(Path.join(&1, "lib/credo/ebin")))

if credo_build_path do
  for app <- ["credo", "bunt", "file_system", "jason"],
      credo_build_path == build_path or not File.dir?(Path.join(build_path, "lib/#{app}/ebin")),
      ebin = Path.join(credo_build_path, "lib/#{app}/ebin"),
      File.dir?(ebin) do
    Code.append_path(ebin)
  end
end

Code.require_file(Path.expand("../../../../scripts/credo/unsafe_binary_to_term.ex", __DIR__))

defmodule Backfill.Credo.Check.Warning.UnsafeBinaryToTermTest do
  use Credo.Test.Case

  alias Backfill.Credo.Check.Warning.UnsafeBinaryToTerm

  setup_all do
    {:ok, _} = Application.ensure_all_started(:credo)
    :ok
  end

  test "it does NOT report safe calls or unrelated modules" do
    """
    defmodule Sample do
      def encode(term) do
        :erlang.term_to_binary(term)
        :erlang.term_to_binary(term, [:compressed])
      end

      def verify(secret, salt, token) do
        Plug.Crypto.verify(secret, salt, token)
      end

      def custom(bin) do
        Other.binary_to_term(bin)
        Other.non_executable_binary_to_term(bin)
        ":erlang.binary_to_term"
        "Plug.Crypto.non_executable_binary_to_term"
      end
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> refute_issues()
  end

  test "it does NOT report calls with non-existent arities" do
    """
    defmodule Sample do
      import Plug.Crypto

      def invalid_arity(a, b, c) do
        :erlang.binary_to_term(a, b, c)
        Plug.Crypto.non_executable_binary_to_term(a, b, c)
        a |> :erlang.binary_to_term(b, c)
        a |> Plug.Crypto.non_executable_binary_to_term(b, c)
        a |> non_executable_binary_to_term(b, c)
      end
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> refute_issues()
  end

  test "it reports direct calls to :erlang.binary_to_term/1" do
    """
    defmodule Sample do
      def decode(bin), do: :erlang.binary_to_term(bin)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{
      line_no: 2,
      trigger: ":erlang.binary_to_term",
      message: ~r/:erlang\.binary_to_term\/1/
    })
  end

  test "it reports direct calls to :erlang.binary_to_term/2" do
    """
    defmodule Sample do
      def decode(bin), do: :erlang.binary_to_term(bin, [:safe])
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{
      line_no: 2,
      trigger: ":erlang.binary_to_term",
      message: ~r/:erlang\.binary_to_term\/2/
    })
  end

  test "it reports direct calls to Plug.Crypto.non_executable_binary_to_term/1" do
    """
    defmodule Sample do
      def decode(bin), do: Plug.Crypto.non_executable_binary_to_term(bin)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{
      line_no: 2,
      trigger: "Plug.Crypto.non_executable_binary_to_term",
      message: ~r/Plug\.Crypto\.non_executable_binary_to_term\/1/
    })
  end

  test "it reports direct calls to Plug.Crypto.non_executable_binary_to_term/2" do
    """
    defmodule Sample do
      def decode(bin), do: Plug.Crypto.non_executable_binary_to_term(bin, [:safe])
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{
      line_no: 2,
      trigger: "Plug.Crypto.non_executable_binary_to_term",
      message: ~r/Plug\.Crypto\.non_executable_binary_to_term\/2/
    })
  end

  test "it reports pipe calls to :erlang.binary_to_term/1" do
    """
    defmodule Sample do
      def decode(bin) do
        bin |> :erlang.binary_to_term()
      end
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{
      line_no: 3,
      trigger: ":erlang.binary_to_term",
      message: ~r/:erlang\.binary_to_term\/1/
    })
  end

  test "it reports a single issue for pipe calls to :erlang.binary_to_term/2" do
    """
    defmodule Sample do
      def decode(bin) do
        bin |> :erlang.binary_to_term([:safe])
      end
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{
      line_no: 3,
      trigger: ":erlang.binary_to_term",
      message: ~r/:erlang\.binary_to_term\/2/
    })
  end

  test "it reports pipe calls to Plug.Crypto.non_executable_binary_to_term/1" do
    """
    defmodule Sample do
      def decode(bin) do
        bin |> Plug.Crypto.non_executable_binary_to_term()
      end
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{
      line_no: 3,
      trigger: "Plug.Crypto.non_executable_binary_to_term",
      message: ~r/Plug\.Crypto\.non_executable_binary_to_term\/1/
    })
  end

  test "it reports a single issue for pipe calls to Plug.Crypto.non_executable_binary_to_term/2" do
    """
    defmodule Sample do
      def decode(bin) do
        bin |> Plug.Crypto.non_executable_binary_to_term([:safe])
      end
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{
      line_no: 3,
      trigger: "Plug.Crypto.non_executable_binary_to_term",
      message: ~r/Plug\.Crypto\.non_executable_binary_to_term\/2/
    })
  end

  test "it reports aliased Plug.Crypto calls in direct and pipe form" do
    """
    defmodule Sample do
      alias Plug.Crypto
      alias Plug.Crypto, as: PC

      def a(bin), do: Crypto.non_executable_binary_to_term(bin)
      def b(bin), do: bin |> Crypto.non_executable_binary_to_term([:safe])
      def c(bin), do: PC.non_executable_binary_to_term(bin, [:safe])
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 5, trigger: "Crypto.non_executable_binary_to_term"},
      %{line_no: 6, trigger: "Crypto.non_executable_binary_to_term"},
      %{line_no: 7, trigger: "PC.non_executable_binary_to_term"}
    ])
  end

  test "it reports Elixir-prefixed Plug.Crypto calls" do
    """
    defmodule Sample do
      def decode(bin), do: Elixir.Plug.Crypto.non_executable_binary_to_term(bin)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{line_no: 2, trigger: "Elixir.Plug.Crypto.non_executable_binary_to_term"})
  end

  test "it reports function captures" do
    """
    defmodule Sample do
      def fns do
        [
          &:erlang.binary_to_term/1,
          &:erlang.binary_to_term/2,
          &Plug.Crypto.non_executable_binary_to_term/1,
          &Plug.Crypto.non_executable_binary_to_term/2
        ]
      end
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(4)
    |> assert_issues_match([
      %{line_no: 4, trigger: ":erlang.binary_to_term"},
      %{line_no: 5, trigger: ":erlang.binary_to_term"},
      %{line_no: 6, trigger: "Plug.Crypto.non_executable_binary_to_term"},
      %{line_no: 7, trigger: "Plug.Crypto.non_executable_binary_to_term"}
    ])
  end

  test "it reports multi-aliased Plug.Crypto and chained pipe calls" do
    """
    defmodule Sample do
      alias Plug.{Crypto, MessageVerifier}

      def decode(bin) do
        bin
        |> :erlang.binary_to_term()
        |> Crypto.non_executable_binary_to_term([:safe])
      end
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(2)
    |> assert_issues_match([
      %{line_no: 6, trigger: ":erlang.binary_to_term"},
      %{line_no: 7, trigger: "Crypto.non_executable_binary_to_term"}
    ])
  end

  test "it preserves parent aliases across nested defmodule and handles alias shadowing" do
    """
    defmodule Outer do
      alias Plug.Crypto

      defmodule Inner do
        def ok(bin), do: Crypto.non_executable_binary_to_term(bin)
      end

      def after_inner(bin), do: Crypto.non_executable_binary_to_term(bin)

      alias Other.Crypto

      def shadowed(bin), do: Crypto.non_executable_binary_to_term(bin)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issue(%{line_no: 8, trigger: "Crypto.non_executable_binary_to_term"})
  end

  test "it reports Plug parent alias, multi-segment alias, and atom module literal" do
    """
    defmodule Sample do
      alias Plug, as: P
      alias Plug.Crypto, as: Foo.PC

      def a(bin), do: P.Crypto.non_executable_binary_to_term(bin)
      def b(bin), do: Foo.PC.non_executable_binary_to_term(bin)
      def c(bin), do: :"Elixir.Plug.Crypto".non_executable_binary_to_term(bin)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 5, trigger: "P.Crypto.non_executable_binary_to_term"},
      %{line_no: 6, trigger: "Foo.PC.non_executable_binary_to_term"},
      %{line_no: 7, trigger: "non_executable_binary_to_term"}
    ])
  end

  test "it reports imported Plug.Crypto.non_executable_binary_to_term calls, pipes, and captures" do
    """
    defmodule Sample do
      import Plug.Crypto

      def a(bin), do: non_executable_binary_to_term(bin)
      def b(bin), do: bin |> non_executable_binary_to_term([:safe])
      def c, do: &non_executable_binary_to_term/1
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 4, trigger: "non_executable_binary_to_term"},
      %{line_no: 5, trigger: "non_executable_binary_to_term"},
      %{line_no: 6, trigger: "non_executable_binary_to_term"}
    ])
  end

  test "it does NOT report local non_executable_binary_to_term without import Plug.Crypto" do
    """
    defmodule Sample do
      import Plug.Crypto, only: [verify: 4]

      def a(bin), do: non_executable_binary_to_term(bin)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> refute_issues()
  end

  test "it tracks imported Plug.Crypto arities for :only and :except and ignores def heads" do
    """
    defmodule OnlyArityOne do
      import Plug.Crypto, only: [non_executable_binary_to_term: 1]

      def ok_arity_two(bin), do: non_executable_binary_to_term(bin, [:safe])
      def ok_pipe_two(bin), do: bin |> non_executable_binary_to_term([:safe])
      def ok_capture_two, do: &non_executable_binary_to_term/2
      def bad_arity_one(bin), do: non_executable_binary_to_term(bin)
    end

    defmodule ExceptArityOne do
      import Plug.Crypto, except: [non_executable_binary_to_term: 1]

      def non_executable_binary_to_term(bin) when is_binary(bin), do: bin
      def ok_arity_one(bin), do: non_executable_binary_to_term(bin)
      def bad_arity_two(bin), do: non_executable_binary_to_term(bin, [:safe])
    end

    defmodule DefaultArgCall do
      def sneaky(bin \\\\ :erlang.binary_to_term(<<>>)), do: bin
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 7, trigger: "non_executable_binary_to_term"},
      %{line_no: 15, trigger: "non_executable_binary_to_term"},
      %{line_no: 19, trigger: ":erlang.binary_to_term"}
    ])
  end

  test "it reports apply/3 and Kernel.apply/3 targeting binary_to_term functions" do
    """
    defmodule Sample do
      alias Plug.Crypto

      def a(args), do: apply(:erlang, :binary_to_term, args)
      def b(args), do: Kernel.apply(Plug.Crypto, :non_executable_binary_to_term, args)
      def c(args), do: apply(Crypto, :non_executable_binary_to_term, args)
      def d(args), do: apply(:erlang, :term_to_binary, args)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 4, trigger: "apply"},
      %{line_no: 5, trigger: "Kernel.apply"},
      %{line_no: 6, trigger: "apply"}
    ])
  end

  test "it reports forbidden calls inside piped anonymous functions, captures, and dynamic receivers" do
    """
    defmodule Sample do
      def a(bin), do: bin |> (&:erlang.binary_to_term/1).()
      def b(bin), do: bin |> (fn x -> :erlang.binary_to_term(x) end).()
      def c(bin), do: 1 |> foo(:erlang.binary_to_term(bin)).bar()
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 2, trigger: ":erlang.binary_to_term"},
      %{line_no: 3, trigger: ":erlang.binary_to_term"},
      %{line_no: 4, trigger: ":erlang.binary_to_term"}
    ])
  end

  test "it isolates function-local aliases and imports from subsequent functions" do
    """
    defmodule AliasScope do
      alias Plug.Crypto

      def local_shadow(bin) do
        alias Other.Crypto
        Crypto.non_executable_binary_to_term(bin)
      end

      def still_plug_crypto(bin), do: Crypto.non_executable_binary_to_term(bin)
    end

    defmodule ImportScope do
      def local_import(bin) do
        import Plug.Crypto
        non_executable_binary_to_term(bin)
      end

      def local_helper(bin), do: non_executable_binary_to_term(bin)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(2)
    |> assert_issues_match([
      %{line_no: 9, trigger: "Crypto.non_executable_binary_to_term"},
      %{line_no: 15, trigger: "non_executable_binary_to_term"}
    ])
  end

  test "it reports forbidden calls inside capture expressions dividing by 1 or 2" do
    """
    defmodule Sample do
      def half, do: &(:erlang.binary_to_term(&1) / 2)
      def whole, do: &(Plug.Crypto.non_executable_binary_to_term(&1) / 1)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(2)
    |> assert_issues_match([
      %{line_no: 2, trigger: ":erlang.binary_to_term"},
      %{line_no: 3, trigger: "Plug.Crypto.non_executable_binary_to_term"}
    ])
  end

  test "it handles alias directives with warn: false and multiple options" do
    """
    defmodule WarnFalseAliases do
      alias Plug.Crypto, warn: false
      alias Plug.Crypto, as: PC, warn: false

      def a(bin), do: Crypto.non_executable_binary_to_term(bin)
      def b(bin), do: PC.non_executable_binary_to_term(bin)

      alias Other.Crypto, warn: false

      def shadowed(bin), do: Crypto.non_executable_binary_to_term(bin)
    end

    defmodule MultiAliasWarnFalse do
      alias Plug.{Crypto, MessageVerifier}, warn: false

      def c(bin), do: Crypto.non_executable_binary_to_term(bin)
    end
    """
    |> to_source_file()
    |> run_check(UnsafeBinaryToTerm)
    |> assert_issues(3)
    |> assert_issues_match([
      %{line_no: 5, trigger: "Crypto.non_executable_binary_to_term"},
      %{line_no: 6, trigger: "PC.non_executable_binary_to_term"},
      %{line_no: 16, trigger: "Crypto.non_executable_binary_to_term"}
    ])
  end
end
