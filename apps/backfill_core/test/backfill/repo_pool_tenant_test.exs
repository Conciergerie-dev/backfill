# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.RepoPoolTenantTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Backfill.Domains.Finance
  alias Backfill.Inbound.Finance.ReactorHelpers
  alias Backfill.LedgerCI.SnapshotTransaction
  alias Backfill.Policies.Transition
  alias Backfill.Repo
  alias Backfill.Resources.Finance.Customer
  alias Backfill.TenantContext
  alias Backfill.Workers.Context

  @tenant_a "10000000-0000-0000-0000-000000000001"
  @tenant_b "10000000-0000-0000-0000-000000000002"

  defmodule Record do
    use Ecto.Schema

    schema "rls_pool_records" do
      field(:tenant_id, Ecto.UUID)
      field(:value, :integer)
      has_many(:matches, __MODULE__, foreign_key: :id)
    end
  end

  defmodule ReadInChild do
    use Reactor

    input(:tenant)
    input(:payload)

    step :read do
      argument(:pool, input(:payload))

      run(fn %{pool: pool}, _context ->
        # Use the one-connection test fixture in this task. Only the workflow
        # itself supplies the tenant.
        Repo.put_dynamic_repo(pool)
        {:ok, %{child: self(), rows: Repo.all(from(r in "rls_pool_records", select: r.id))}}
      end)
    end

    return(:read)
  end

  setup do
    options =
      Repo.config()
      |> Keyword.merge(
        name: nil,
        pool: DBConnection.ConnectionPool,
        pool_size: 1,
        after_connect: &__MODULE__.prepare_connection/1
      )

    repo = start_supervised!({Repo, options})
    previous_repo = Repo.put_dynamic_repo(repo)
    previous_tenant = Process.delete(:current_tenant)

    on_exit(fn ->
      Repo.put_dynamic_repo(previous_repo)
      if previous_tenant, do: Process.put(:current_tenant, previous_tenant)
    end)

    %{repo: repo}
  end

  # Use one real pooled connection, independent of the outer SQL sandbox, so
  # connection reuse and transaction-local resets behave as in production.
  # The fixture is temporary and disappears when the supervised pool stops.
  def prepare_connection(connection) do
    Postgrex.query!(
      connection,
      "CREATE TEMP TABLE rls_pool_records (id integer, tenant_id uuid, value integer)",
      []
    )

    Postgrex.query!(
      connection,
      "INSERT INTO rls_pool_records VALUES (1, $1::text::uuid, 10), (2, $2::text::uuid, 20)",
      [@tenant_a, @tenant_b]
    )

    Postgrex.query!(connection, "ALTER TABLE rls_pool_records ENABLE ROW LEVEL SECURITY", [])
    Postgrex.query!(connection, "ALTER TABLE rls_pool_records FORCE ROW LEVEL SECURITY", [])

    Postgrex.query!(
      connection,
      "CREATE POLICY tenant_isolation ON rls_pool_records USING (tenant_id::text = current_setting('app.current_tenant', true)) WITH CHECK (tenant_id::text = current_setting('app.current_tenant', true))",
      []
    )

    Postgrex.query!(
      connection,
      "CREATE POLICY cross_tenant_lookup ON rls_pool_records FOR SELECT USING (current_setting('app.cross_tenant_lookup', true) = 'true')",
      []
    )

    Postgrex.query!(
      connection,
      "GRANT SELECT, UPDATE, DELETE ON rls_pool_records TO backfill_app",
      []
    )

    Postgrex.query!(connection, "SET ROLE backfill_app", [])
    :ok
  end

  test "a tenantless process cannot reuse a previous process's connection scope", %{repo: repo} do
    {backend, [1]} =
      Task.async(fn ->
        Repo.put_dynamic_repo(repo)
        Process.put(:current_tenant, @tenant_a)
        backend = Repo.query!("SELECT pg_backend_pid()", []).rows
        {backend, Repo.all(from(r in "rls_pool_records", select: r.id))}
      end)
      |> Task.await()

    assert Repo.query!("SELECT pg_backend_pid()", []).rows == backend

    assert Repo.query!(
             "SELECT rolsuper, rolbypassrls FROM pg_roles WHERE rolname = current_user",
             []
           ).rows == [[false, false]]

    assert Repo.current_tenant_id() == nil
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
    assert Repo.one(from(r in "rls_pool_records", where: r.id == 1, select: r.value)) == nil

    Process.put(:current_tenant, @tenant_b)
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [2]
    assert Repo.current_tenant_id() == nil
  end

  test "tenantless reads and bulk writes clear an already stale session tenant" do
    Repo.put_tenant_session(@tenant_a)
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []

    Repo.put_tenant_session(@tenant_a)
    assert Repo.update_all("rls_pool_records", set: [value: 99]) == {0, nil}

    Repo.put_tenant_session(@tenant_a)
    assert Repo.delete_all("rls_pool_records") == {0, nil}

    assert Repo.with_tenant(@tenant_a, fn ->
             Repo.one(from(r in "rls_pool_records", where: r.id == 1, select: r.value))
           end) == 10
  end

  test "Ecto query helpers use the process tenant on a standalone checkout" do
    for {tenant, id, other_id} <- [{@tenant_a, 1, 2}, {@tenant_b, 2, 1}] do
      TenantContext.with(tenant, fn ->
        assert [%{id: ^id}] = Repo.all_by(Record, tenant_id: tenant)
        assert %{id: ^id} = record = Repo.get(Record, id)
        assert is_nil(Repo.get(Record, other_id))
        assert Repo.get!(Record, id) == record
        assert Repo.get_by(Record, id: id) == record
        assert Repo.get_by!(Record, id: id) == record
        assert Repo.one!(Record) == record
        assert Repo.exists?(Record)
        assert Repo.aggregate(Record, :count) == 1
        assert Repo.aggregate(Record, :max, :id) == id
        assert Repo.aggregate(Record, :max, :id, []) == id
        assert Repo.reload(record) == record
        assert Repo.reload!(record) == record
        assert Repo.preload(record, :matches).matches == [record]
        assert Repo.preload(%Record{id: other_id}, :matches).matches == []
      end)

      assert Repo.current_tenant_id() == nil
      refute Repo.exists?(Record)
      assert Repo.aggregate(Record, :count) == 0
      assert_raise Ecto.NoResultsError, fn -> Repo.one!(Record) end
    end
  end

  test "a custom Ash transaction supplies its tenant to raw reads and bulk mutations" do
    assert {:ok, :done} =
             Ash.transact(
               Customer,
               fn ->
                 assert Repo.current_tenant_id() == @tenant_a
                 assert Repo.get!(Record, 1).value == 10
                 assert Repo.get(Record, 2) == nil
                 assert Repo.update_all(Record, set: [value: 11]) == {1, nil}

                 other =
                   from(r in Record)
                   |> Map.put(:__ash_bindings__, %{
                     context: %{data_layer: %{rls_tenant: @tenant_b}}
                   })

                 assert Repo.update_all(other, set: [value: 21]) == {1, nil}
                 assert Repo.current_tenant_id() == @tenant_a
                 assert Repo.get!(Record, 1).value == 11
                 assert Repo.delete_all(other) == {1, nil}
                 assert Repo.get!(Record, 1).value == 11
                 :done
               end,
               tenant: @tenant_a
             )

    assert Repo.current_tenant_id() == nil
    refute TenantContext.with(@tenant_b, fn -> Repo.exists?(Record) end)
  end

  test "query failure clears the connection scope before it returns to the pool" do
    Process.put(:current_tenant, @tenant_a)

    assert_raise RuntimeError, "query failed", fn ->
      Repo.__ensure_rls__(nil, fn -> raise "query failed" end)
    end

    Process.delete(:current_tenant)
    assert Repo.current_tenant_id() == nil
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
  end

  test "tenant cleanup in a failed transaction preserves the original SQL error" do
    error =
      assert_raise Postgrex.Error, fn ->
        Repo.transaction(fn ->
          TenantContext.put(@tenant_a)

          try do
            Repo.query!("SELECT 1 / 0")
          after
            TenantContext.clear()
          end
        end)
      end

    assert error.postgres.code == :division_by_zero
    assert TenantContext.current() == nil
    assert Repo.current_tenant_id() == nil
  end

  test "a disconnected checkout preserves the original error and drops its policy lock" do
    document = Ecto.UUID.generate()

    assert_raise RuntimeError, "original error", fn ->
      Transition.with_document_lock(@tenant_a, document, fn ->
        Repo.__ensure_rls__(Record, fn ->
          Repo.query("SELECT pg_terminate_backend(pg_backend_pid())")
          raise "original error"
        end)
      end)
    end

    assert Transition.with_document_lock(@tenant_a, document, fn -> :reacquired end) ==
             :reacquired

    assert Repo.current_tenant_id() == nil
  end

  test "explicit transaction tenants and nested with_tenant scopes are preserved" do
    assert {:ok, :done} =
             Repo.transaction(fn ->
               Repo.put_tenant(@tenant_a)
               assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [1]

               Repo.with_tenant(@tenant_b, fn ->
                 assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [2]

                 Repo.with_tenant(@tenant_a, fn ->
                   assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [1]
                 end)

                 assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [2]
               end)

               assert Repo.current_tenant_id() == @tenant_a
               assert Process.get(:current_tenant) == nil
               assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [1]
               :done
             end)

    assert Repo.current_tenant_id() == nil
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
  end

  test "Ash UUID lookups scope hits and misses in one statement and restore the connection" do
    # An independent restricted pool can exercise the actual Ash interface
    # without committing fixture rows to either company's books.
    Repo.query!(
      "CREATE TEMP TABLE finance_customers AS TABLE public.finance_customers WITH NO DATA"
    )

    id = Ecto.UUID.generate()

    Repo.query!(
      "INSERT INTO finance_customers (id, tenant_id, name) VALUES ($1::text::uuid, $2::text::uuid, 'Point lookup')",
      [id, @tenant_a]
    )

    Repo.query!("ALTER TABLE finance_customers ENABLE ROW LEVEL SECURITY")
    Repo.query!("ALTER TABLE finance_customers FORCE ROW LEVEL SECURITY")

    Repo.query!("""
    CREATE POLICY tenant_isolation ON finance_customers
    USING (tenant_id::text = current_setting('app.current_tenant', true))
    """)

    handler = make_ref()

    :telemetry.attach(
      handler,
      [:backfill, :repo, :query],
      fn _, _, %{query: query}, owner ->
        if self() == owner, do: send(owner, {:sql, query})
      end,
      self()
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:ok, %{id: ^id, name: "Point lookup"}} =
             Finance.get_canonical_customer(id, tenant: @tenant_a, authorize?: false)

    assert_received {:sql, hit}
    assert hit =~ "public.backfill_scoped_row("
    refute_received {:sql, _}

    Repo.put_tenant_session(@tenant_a)
    assert_received {:sql, _set}

    assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} =
             Finance.get_canonical_customer(id, tenant: @tenant_b, authorize?: false)

    assert_received {:sql, miss}
    assert miss =~ "public.backfill_scoped_row("
    refute_received {:sql, _}
    assert Repo.current_tenant_id() == nil

    Repo.with_tenant(@tenant_b, fn ->
      assert {:ok, %{id: ^id}} =
               Finance.get_canonical_customer(id, tenant: @tenant_a, authorize?: false)

      assert Repo.current_tenant_id() == @tenant_b
      assert Repo.query!("SELECT id FROM finance_customers").rows == []
    end)

    # Fail inside the protected read before its normal session cleanup.
    Repo.query!("""
    CREATE FUNCTION pg_temp.fail_point_read() RETURNS boolean LANGUAGE plpgsql AS $$
    BEGIN RAISE EXCEPTION 'fixture point read failed'; END $$
    """)

    Repo.query!("""
    CREATE POLICY failed_read ON finance_customers AS RESTRICTIVE
      FOR SELECT USING (pg_temp.fail_point_read())
    """)

    Repo.put_tenant_session(@tenant_b)
    assert {:error, _} = Finance.get_canonical_customer(id, tenant: @tenant_a, authorize?: false)
    assert Repo.current_tenant_id() == nil
  end

  test "a bounded batch sets its transaction tenant once for multiple reads" do
    handler = make_ref()

    :telemetry.attach(
      handler,
      [:backfill, :repo, :query],
      fn _, _, %{query: query}, parent ->
        if self() == parent and String.contains?(query, "app.current_tenant"),
          do: send(parent, :scope_statement)
      end,
      self()
    )

    on_exit(fn -> :telemetry.detach(handler) end)

    Repo.with_tenant(@tenant_a, fn ->
      assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [1]
      assert Repo.one(from(r in "rls_pool_records", select: r.value)) == 10
    end)

    assert_received :scope_statement
    refute_received :scope_statement
    assert Repo.current_tenant_id() == nil
  end

  test "an explicitly tenant-tagged read restores the actual scope across a SQL savepoint" do
    tagged =
      from(r in "rls_pool_records", select: r.id)
      |> Map.put(:__ash_bindings__, %{context: %{data_layer: %{rls_tenant: @tenant_a}}})

    Repo.with_tenant(@tenant_a, fn ->
      Repo.query!("SAVEPOINT before_tenant_change")
      Repo.query!("SELECT set_config('app.current_tenant', $1, true)", [@tenant_b])
      assert Repo.all(tagged) == [1]
      assert Repo.current_tenant_id() == @tenant_b
      Repo.query!("ROLLBACK TO SAVEPOINT before_tenant_change")
      assert Repo.current_tenant_id() == @tenant_a
      assert Repo.all(tagged) == [1]

      Repo.with_tenant(@tenant_a, fn ->
        Repo.query!("SELECT set_config('app.current_tenant', $1, true)", [@tenant_b])
      end)

      assert Repo.current_tenant_id() == @tenant_a
    end)
  end

  test "a nested rollback restores the tenant without disconnecting the checkout" do
    [[backend]] = Repo.query!("SELECT pg_backend_pid()").rows

    assert {:error, :rollback} =
             Repo.with_tenant(@tenant_a, fn ->
               Repo.with_tenant(@tenant_b, fn ->
                 assert {:error, :cancelled} =
                          Repo.transaction(fn -> Repo.rollback(:cancelled) end)

                 TenantContext.clear()
                 assert TenantContext.current() == nil
               end)
             end)

    assert [[^backend]] = Repo.query!("SELECT pg_backend_pid()").rows
    assert Repo.current_tenant_id() == nil
  end

  test "an explicit SQL transaction tenant takes precedence over stale process scope" do
    Process.put(:current_tenant, @tenant_b)

    assert {:ok, :done} =
             Repo.transaction(fn ->
               Repo.put_tenant(@tenant_a)

               assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [1]

               assert Repo.one(from(r in "rls_pool_records", where: r.id == 2, select: r.value)) ==
                        nil

               assert Repo.current_tenant_id() == @tenant_a
               assert Process.get(:current_tenant) == @tenant_b
               :done
             end)

    assert Repo.current_tenant_id() == nil
  end

  test "a stale process tenant cannot initialize a fresh SQL transaction" do
    Process.put(:current_tenant, @tenant_b)

    assert {:ok, []} =
             Repo.transaction(fn ->
               assert Repo.current_tenant_id() == nil
               Repo.all(from(r in "rls_pool_records", select: r.id))
             end)

    Process.delete(:current_tenant)
    assert Repo.current_tenant_id() == nil
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
  end

  test "one process scopes A, an exception, no tenant and B on one connection" do
    query = from(r in "rls_pool_records", select: r.id)

    assert_raise RuntimeError, "rollback", fn ->
      Repo.with_tenant(@tenant_a, fn ->
        assert Repo.all(query) == [1]
        raise "rollback"
      end)
    end

    assert Repo.transaction(fn -> Repo.all(query) end) == {:ok, []}
    assert Repo.with_tenant(@tenant_b, fn -> Repo.all(query) end) == [2]
    assert Repo.all(query) == []
  end

  test "an async reactor step reads the selected tenant on its own connection", %{repo: repo} do
    for {tenant_id, rows} <- [{@tenant_a, [1]}, {@tenant_b, [2]}] do
      assert {:ok, %{child: child, rows: ^rows}} =
               ReactorHelpers.process_with_reactor(
                 ReadInChild,
                 %{id: tenant_id},
                 repo,
                 "inbound.test",
                 workflow_tracking?: false,
                 quarantine?: false,
                 default_connection?: false
               )

      refute child == self()
      assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
    end
  end

  test "an async child owns neither the document lock nor its marker" do
    # A second backend can test the real advisory lock even while the parent
    # holds the fixture pool's only connection.
    options =
      Keyword.merge(Repo.config(), name: nil, pool: DBConnection.ConnectionPool, pool_size: 1)

    peer = start_supervised!(Supervisor.child_spec({Repo, options}, id: :peer))
    document = Ecto.UUID.generate()
    lock = "policy-transition:#{@tenant_a}:#{document}"
    marker = {Transition, :document_locks}

    Transition.with_document_lock(@tenant_a, document, fn ->
      assert [[1]] =
               Repo.query!(
                 "SELECT count(*) FROM pg_locks WHERE pid = pg_backend_pid() AND locktype = 'advisory' AND granted"
               ).rows

      assert {:ok, [["repeatable read"]]} =
               SnapshotTransaction.run(fn -> Repo.query!("SHOW transaction_isolation").rows end)

      inherited = Process.get(marker)

      Task.async(fn ->
        Repo.put_dynamic_repo(peer)
        Process.put(marker, inherited)

        assert [[false]] =
                 Repo.query!("SELECT pg_try_advisory_lock(hashtextextended($1, 0))", [lock]).rows

        version = %{tenant_id: @tenant_a, document_id: document}

        assert {:ok, {:error, :policy_transition_lock_required}} =
                 Repo.transaction(fn ->
                   Transition.run(version, fn -> flunk("unowned lock") end, & &1)
                 end)
      end)
      |> Task.await()
    end)

    Repo.put_dynamic_repo(peer)

    assert {:ok, [[true]]} =
             Repo.transaction(fn ->
               Repo.query!("SELECT pg_try_advisory_xact_lock(hashtextextended($1, 0))", [lock]).rows
             end)
  end

  test "nested cross-tenant lookups restore the outer flag and tenant scope" do
    Repo.with_tenant(@tenant_a, fn ->
      Repo.with_cross_tenant_lookup(fn ->
        assert Enum.sort(Repo.all(from(r in "rls_pool_records", select: r.id))) == [1, 2]

        Repo.with_cross_tenant_lookup(fn ->
          assert Enum.sort(Repo.all(from(r in "rls_pool_records", select: r.id))) == [1, 2]
        end)

        assert Process.get(:current_tenant) == nil
        assert Enum.sort(Repo.all(from(r in "rls_pool_records", select: r.id))) == [1, 2]
      end)

      assert Process.get(:current_tenant) == @tenant_a
      assert Repo.current_tenant_id() == @tenant_a
      assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [1]
    end)

    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
  end

  test "worker temporary scopes switch and clear RLS before restoring the enclosing tenant" do
    Repo.with_tenant(@tenant_a, fn ->
      Context.with_tenant(@tenant_b, fn ->
        assert Context.current_tenant() == @tenant_b
        assert Repo.query!("SELECT id FROM rls_pool_records", []).rows == [[2]]
        assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [2]

        for cleared_tenant <- [nil, ""] do
          Context.with_tenant(cleared_tenant, fn ->
            assert Process.get(:current_tenant) == nil
            assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
            assert Repo.update_all("rls_pool_records", set: [value: 99]) == {0, nil}
          end)

          assert Process.get(:current_tenant) == @tenant_b
          assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [2]
        end
      end)

      assert Repo.current_tenant_id() == @tenant_a
      assert Process.get(:current_tenant) == @tenant_a
      assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [1]
    end)

    assert Repo.current_tenant_id() == nil
    assert Process.get(:current_tenant) == nil
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
  end

  test "a failed worker temporary scope restores process context and leaves the pool clean" do
    Process.put(:current_tenant, @tenant_a)

    assert_raise RuntimeError, "worker failed", fn ->
      Context.with_tenant(@tenant_b, fn ->
        assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [2]
        raise "worker failed"
      end)
    end

    assert Repo.current_tenant_id() == nil
    assert Process.get(:current_tenant) == @tenant_a
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == [1]
    Process.delete(:current_tenant)
    assert Repo.all(from(r in "rls_pool_records", select: r.id)) == []
  end
end
