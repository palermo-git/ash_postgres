# SPDX-FileCopyrightText: 2019 ash_postgres contributors <https://github.com/ash-project/ash_postgres/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule AshPostgres.Test.RepoOptsTest do
  use AshPostgres.RepoCase, async: true

  alias AshPostgres.Test.Post
  alias AshPostgres.Test.Temporal.Tier

  require Ash.Query
  require Ash.Expr

  @default_event [:ash_postgres, :test_repo, :query]
  @custom_event [:ash_postgres, :repo_opts_test, :query]
  @metadata [operation: :repo_opts_test]

  @context %{
    data_layer: %{
      repo_opts: [telemetry_event: @custom_event, telemetry_options: @metadata, log: false]
    }
  }

  test "reads and aggregates use the query's telemetry options" do
    post = Ash.create!(Post, %{title: "repo options"})
    query = post_query(post) |> Ash.Query.set_context(@context)

    watch_queries()
    assert [%{id: id}] = Ash.read!(query)
    assert id == post.id
    assert_query("SELECT")

    assert Ash.count!(query) == 1
    assert_query("SELECT")

    assert Ash.exists?(query)
    assert_query("SELECT")
  end

  test "creates, updates, and destroys use the changeset's telemetry options" do
    watch_queries()

    post = Ash.create!(Post, %{title: "created"}, context: @context)
    assert_query("INSERT")

    assert %{title: "updated"} = Ash.update!(post, %{title: "updated"}, context: @context)
    assert_query("UPDATE")

    assert :ok = Ash.destroy!(post, context: @context)
    assert_query("DELETE")
  end

  test "bulk creates and upserts use the custom event, including skipped upsert reads" do
    watch_queries()

    assert %Ash.BulkResult{status: :success, records: [a, b]} =
             Ash.bulk_create!([%{title: "a"}, %{title: "b"}], Post, :create,
               context: @context,
               return_records?: true
             )

    assert_query("INSERT")

    assert %Ash.BulkResult{status: :success, records: records} =
             Ash.bulk_create!(
               [%{id: a.id, title: "new a"}, %{id: b.id, title: "new b"}],
               Post,
               :create,
               context: @context,
               return_records?: true,
               upsert?: true,
               upsert_fields: [:title]
             )

    assert Enum.sort(Enum.map(records, & &1.title)) == ["new a", "new b"]
    assert_query("INSERT")

    assert %Ash.BulkResult{status: :success, records: [_]} =
             Ash.bulk_create!([%{id: a.id, title: "skipped"}], Post, :create,
               context: @context,
               return_records?: true,
               return_skipped_upsert?: true,
               upsert?: true,
               upsert_fields: [:title],
               upsert_condition: Ash.Expr.expr(false)
             )

    assert_query("INSERT")
    assert_query("SELECT")
  end

  test "atomic bulk updates and destroys use repo options from both inputs" do
    post = Ash.create!(Post, %{title: "before"})
    query = post_query(post)
    watch_queries()

    assert %Ash.BulkResult{status: :success, records: [%{title: "after"}]} =
             query
             |> Ash.Query.limit(1)
             |> Ash.Query.set_context(@context)
             |> Ash.bulk_update!(:update, %{title: "after"},
               strategy: :atomic,
               return_records?: true
             )

    assert_query("WITH")

    assert %Ash.BulkResult{status: :success, records: [_]} =
             Ash.bulk_destroy!(query, :destroy, %{},
               context: @context,
               strategy: :atomic,
               return_records?: true
             )

    assert_query("DELETE")
  end

  @tag :postgres_17
  test "update_many uses the custom telemetry event for MERGE" do
    post = Ash.create!(Post, %{title: "before"})
    watch_queries()

    assert %Ash.BulkResult{status: :success, records: [%{title: "after"}]} =
             Ash.update_many([{post, %{title: "after"}}], Post, :update,
               context: @context,
               return_records?: true
             )

    assert_query("MERGE")
  end

  @tag :postgres_18
  @tag :temporal
  test "temporal upsert uses the custom event for the catalog read and write" do
    watch_queries([:ash_postgres, :temporal_test_repo, :query], nil)

    assert %Ash.BulkResult{status: :success, records: [%{name: "tier"}]} =
             Ash.bulk_create!([%{id: 123, name: "tier"}], Tier, :create,
               context: @context,
               return_records?: true,
               upsert?: true,
               upsert_fields: [:name]
             )

    assert_query("SELECT", [:ash_postgres, :temporal_test_repo, :query])
    assert_query("WITH", [:ash_postgres, :temporal_test_repo, :query])
  end

  test "nil suppresses telemetry on reads and upserts" do
    post = Ash.create!(Post, %{title: "before"})
    query = post_query(post)
    context = %{data_layer: %{repo_opts: [telemetry_event: nil]}}
    watch_queries()

    assert [_] = Ash.read!(query)
    assert_received {:query, @default_event, _, _}

    assert [_] = query |> Ash.Query.set_context(context) |> Ash.read!()

    assert %{title: "after"} =
             Ash.create!(Post, %{id: post.id, title: "after"},
               context: context,
               upsert?: true,
               upsert_fields: [:title]
             )

    refute_received {:query, _, _, _}
  end

  test "prefix, timeout, and unrecognized options fail before running SQL" do
    watch_queries()

    for key <- [:prefix, :timeout, :query_cache, :unknown] do
      query = Ash.Query.set_context(Post, %{data_layer: %{repo_opts: [{key, false}]}})

      assert {:error, error} = Ash.read(query)

      assert Exception.message(error) =~
               "unsupported option #{inspect(key)} in context.data_layer.repo_opts"
    end

    refute_received {:query, _, _, _}
  end

  test "changesets with different repo options cannot share one insert" do
    first = Ash.Changeset.for_create(Post, :create, %{title: "first"}, context: @context)
    second = Ash.Changeset.for_create(Post, :create, %{title: "second"})
    watch_queries()

    assert_raise ArgumentError, ~r/all changesets in a batch must use the same/, fn ->
      AshPostgres.DataLayer.bulk_create(Post, [first, second], %{return_records?: true})
    end

    refute_received {:query, _, _, _}
  end

  defp post_query(post), do: Ash.Query.filter(Post, id == ^post.id)

  defp watch_queries(default_event \\ @default_event, table \\ ~s("posts")) do
    pid = self()
    handler = {__MODULE__, pid}

    :ok =
      :telemetry.attach_many(
        handler,
        [default_event, @custom_event],
        &__MODULE__.handle_event/4,
        {pid, table}
      )

    on_exit(fn -> :telemetry.detach(handler) end)
  end

  def handle_event(event, _measurements, metadata, {pid, table}) do
    if self() == pid && (is_nil(table) || String.contains?(metadata.query, table)) do
      send(pid, {:query, event, metadata.query, metadata.options})
    end
  end

  defp assert_query(verb, default_event \\ @default_event) do
    size = byte_size(verb)
    assert_received {:query, @custom_event, <<^verb::binary-size(size), _::binary>>, @metadata}
    refute_received {:query, ^default_event, <<^verb::binary-size(size), _::binary>>, _}
  end
end
