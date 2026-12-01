# SPDX-FileCopyrightText: 2019 ash_postgres contributors <https://github.com/ash-project/ash_postgres/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule AshPostgres.Test.RepoOptsTest do
  use AshPostgres.RepoCase, async: true

  alias AshPostgres.Test.Author
  alias AshPostgres.Test.Post
  alias AshPostgres.Test.Temporal.Member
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

  test "a related load uses its own query's repo options, not the parent's" do
    author = Ash.create!(Author, %{first_name: "a"})
    Ash.create!(Post, %{title: "p", author_id: author.id})
    authors = Ash.Query.filter(Author, id == ^author.id)
    # A limited load runs as its own lateral join read.
    posts = Ash.Query.limit(Post, 1)
    watch_queries()

    assert [_] =
             authors
             |> Ash.Query.set_context(@context)
             |> Ash.Query.load(posts: posts)
             |> Ash.read!()

    assert_received {:query, @default_event, "SELECT" <> _, _}
    refute_received {:query, @custom_event, _, _}

    assert [%{posts: [_]}] =
             authors
             |> Ash.Query.load(posts: Ash.Query.set_context(posts, @context))
             |> Ash.read!()

    assert_query("SELECT")
    refute_received {:query, _, _, _}
  end

  test "a lateral join aggregate uses its destination query's repo options" do
    author = Ash.create!(Author, %{first_name: "a"})
    Ash.create!(Post, %{title: "p", author_id: author.id})
    relationship = Ash.Resource.Info.relationship(Author, :posts)

    path = [
      {Ash.Query.new(Author), relationship.source_attribute, relationship.destination_attribute,
       relationship}
    ]

    {:ok, count} = Ash.Query.Aggregate.new(Post, :count, :count)
    {:ok, query} = Post |> Ash.Query.set_context(@context) |> Ash.Query.data_layer_query()
    watch_queries()

    assert {:ok, _} =
             AshPostgres.DataLayer.run_aggregate_query_with_lateral_join(
               query,
               [count],
               [author],
               Post,
               path
             )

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

    assert %{title: "new a"} =
             Ash.create!(Post, %{id: a.id, title: "skipped"},
               context: @context,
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
    suppressed = %{data_layer: %{repo_opts: [telemetry_event: nil]}}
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

    # The changeset's options win over the query's.
    assert %Ash.BulkResult{status: :success, records: [_]} =
             query
             |> Ash.Query.set_context(suppressed)
             |> Ash.bulk_destroy!(:destroy, %{},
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

    assert %Ash.BulkResult{status: :error} =
             Ash.update_many([{post, %{title: "again"}}], Post, :update,
               context: %{data_layer: %{repo_opts: [unknown: true]}}
             )

    refute_received {:query, _, "MERGE" <> _, _}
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

  @tag :postgres_18
  @tag :temporal
  test "temporal updates and destroys use the custom event" do
    event = [:ash_postgres, :temporal_test_repo, :query]
    tier = Ash.create!(Tier, %{id: 124, name: "tier"})
    watch_queries(event, ~s("tier"))

    assert %{name: "renamed"} =
             Ash.update!(tier, %{name: "renamed"}, action: :rename, context: @context)

    assert_query("WITH", event)

    assert :ok = Ash.destroy!(tier, action: :archive_parent_first, context: @context)
    assert_query("WITH", event)

    Ash.create!(Member, %{id: 124, email: "member@example.com"})
    watch_queries(event, ~s("member"), {__MODULE__, :member})

    assert %Ash.BulkResult{status: :success} =
             Member
             |> Ash.Query.filter(id == 124)
             |> Ash.bulk_destroy!(:destroy, %{}, context: @context, strategy: :atomic)

    assert_query("WITH", event)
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

  test "unsupported options return an error from reads and writes before running SQL" do
    watch_queries()

    for opts <- [[prefix: "other"], [timeout: 1], [query_cache: false], [unknown: true]] do
      context = %{data_layer: %{repo_opts: opts}}

      assert {:error, error} = Post |> Ash.Query.set_context(context) |> Ash.read()
      assert Exception.message(error) =~ "context.data_layer.repo_opts must be"

      assert {:error, error} = Ash.create(Post, %{title: "x"}, context: context)
      assert Exception.message(error) =~ "context.data_layer.repo_opts must be"
    end

    refute_received {:query, _, _, _}
  end

  test "changesets with different repo options cannot share one statement" do
    first = Ash.Changeset.for_create(Post, :create, %{title: "first"}, context: @context)
    second = Ash.Changeset.for_create(Post, :create, %{title: "second"})
    watch_queries()

    assert {:error, error} =
             AshPostgres.DataLayer.bulk_create(Post, [first, second], %{return_records?: true})

    assert Exception.message(error) =~ "must use the same context.data_layer.repo_opts"
    refute_received {:query, _, _, _}
  end

  defp post_query(post), do: Ash.Query.filter(Post, id == ^post.id)

  defp watch_queries(default_event \\ @default_event, table \\ ~s("posts"), id \\ __MODULE__) do
    pid = self()
    handler = {id, pid}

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

    assert_received {:query, @custom_event, query, @metadata}
                    when binary_part(query, 0, size) == verb

    receive do
      {:query, ^default_event, query, _} when binary_part(query, 0, size) == verb ->
        flunk("#{verb} also emitted #{inspect(default_event)}")
    after
      0 -> :ok
    end
  end
end
