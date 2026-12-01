# SPDX-FileCopyrightText: 2019 ash_postgres contributors <https://github.com/ash-project/ash_postgres/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule AshPostgres.Test.RepoOptsTest do
  use AshPostgres.RepoCase, async: true

  import ExUnit.CaptureLog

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

  test "a lateral load uses the related query's repo options" do
    first = Ash.create!(Author, %{first_name: "a"})
    second = Ash.create!(Author, %{first_name: "b"})
    Ash.create!(Post, %{title: "a", author_id: first.id})
    Ash.create!(Post, %{title: "b", author_id: first.id})
    Ash.create!(Post, %{title: "c", author_id: second.id})
    author_ids = [first.id, second.id]
    authors = Author |> Ash.Query.filter(id in ^author_ids) |> Ash.Query.sort(:first_name)
    posts = Post |> Ash.Query.sort(:title) |> Ash.Query.limit(1)

    watch_queries()

    assert [%{posts: [%{title: "a"}]}, %{posts: [%{title: "c"}]}] =
             authors
             |> Ash.Query.set_context(@context)
             |> Ash.Query.load(posts: posts)
             |> Ash.read!()

    assert_received {:query, @default_event, sql, _}
    assert sql =~ "JOIN LATERAL"
    refute_received {:query, @custom_event, _, _}

    assert [%{posts: [%{title: "a"}]}, %{posts: [%{title: "c"}]}] =
             Ash.read!(Ash.Query.load(authors, posts: Ash.Query.set_context(posts, @context)))

    assert assert_query("SELECT") =~ "JOIN LATERAL"
  end

  test "a standalone read of a related page uses the related query's repo options for the count" do
    author = Ash.create!(Author, %{first_name: "a"})

    for title <- ["a", "b", "c"] do
      Ash.create!(Post, %{title: title, author_id: author.id})
    end

    posts =
      Post
      |> Ash.Query.for_read(:paginated)
      |> Ash.Query.page(limit: 2, count: true)
      |> Ash.Query.sort(:title)
      |> Ash.Query.set_context(@context)

    %{posts: page} =
      Author
      |> Ash.Query.filter(id == ^author.id)
      |> Ash.Query.load(posts: posts)
      |> Ash.read_one!()

    assert %Ash.Page.Offset{count: 3, rerun: {query, opts}} = page

    # A relationship load gets its count from the parent read.
    query =
      query
      |> Ash.Query.unset(:context)
      |> Ash.Query.set_context(Map.delete(query.context, :accessing_from))

    watch_queries()

    assert {:ok, %Ash.Page.Offset{count: 3, results: [%{title: "c"}]}} =
             TestRepo.transaction(fn -> Ash.page!(%{page | rerun: {query, opts}}, :next) end)

    queries = [assert_query("SELECT"), assert_query("SELECT")]
    assert Enum.all?(queries, &String.contains?(&1, "JOIN LATERAL"))
    assert Enum.any?(queries, &String.contains?(String.downcase(&1), "count("))
  end

  test "log: false suppresses query logging" do
    repo = start_supervised!({TestRepo, name: nil, pool_size: 1, log: :warning})
    TestRepo.put_dynamic_repo(repo)
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(repo)

    id = Ash.UUID.generate()
    query = Ash.Query.filter(Post, id == ^id)

    assert capture_log(fn -> assert [] = Ash.read!(query) end) =~ ~s(FROM "posts")

    quiet = Ash.Query.set_context(query, %{data_layer: %{repo_opts: [log: false]}})
    refute capture_log(fn -> assert [] = Ash.read!(quiet) end) =~ ~s(FROM "posts")
  end

  test "standalone calculations use the caller's repo options" do
    watch_queries(@default_event, nil)

    assert Ash.calculate!(Post, :start_of_day, data_layer?: true, context: @context) ==
             Ash.Expr.eval!(Ash.Expr.expr(start_of_day(now(), "EST")))

    assert assert_query("SELECT") =~ "(VALUES(1))"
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
    query = post |> post_query() |> Ash.Query.for_read(:read)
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

  test "atomic writes keep query repo options that the changeset does not set" do
    post = Ash.create!(Post, %{title: "before"})
    suppressed = %{data_layer: %{repo_opts: [telemetry_event: nil]}}
    context = %{data_layer: %{repo_opts: [telemetry_options: @metadata]}}
    watch_queries()

    assert %Ash.BulkResult{status: :success, records: [%{title: "after"}]} =
             post
             |> post_query()
             |> Ash.Query.for_read(:read)
             |> Ash.Query.set_context(suppressed)
             |> Ash.bulk_update(:update, %{title: "after"},
               context: context,
               strategy: :atomic,
               return_records?: true
             )

    refute_received {:query, _, _, _}
  end

  for strategy <- [:stream, :atomic_batches] do
    test "bulk writes with #{strategy} use repo options from the action context" do
      ids =
        for title <- ["a", "b"] do
          Ash.create!(Post, %{title: title}).id
        end

      query = Ash.Query.filter(Post, id in ^ids)
      write_count = unquote(if strategy == :stream, do: 2, else: 1)

      opts = [
        context: @context,
        strategy: unquote(strategy),
        allow_stream_with: :offset,
        return_records?: true,
        return_errors?: true
      ]

      watch_queries()

      assert %Ash.BulkResult{status: :success, records: [%{title: "after"}, %{title: "after"}]} =
               Ash.bulk_update(query, :update, %{title: "after"}, opts)

      for _ <- 1..write_count, do: assert_query("UPDATE")
      refute_received {:query, @custom_event, "UPDATE" <> _, _}

      assert %Ash.BulkResult{status: :success, records: [_, _]} =
               Ash.bulk_destroy(query, :destroy, %{}, opts)

      for _ <- 1..write_count, do: assert_query("DELETE")
      refute_received {:query, @custom_event, "DELETE" <> _, _}
    end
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

    member = Ash.create!(Member, %{id: 124, email: "one@example.com"})
    Ash.create!(Member, %{id: 125, email: "two@example.com"})
    watch_queries(event, ~s("member"), {__MODULE__, :member})

    assert :ok = Ash.destroy!(member, context: @context)
    assert_query("WITH", event)

    assert %Ash.BulkResult{status: :success} =
             Member
             |> Ash.Query.filter(id == 125)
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
      assert Exception.message(error) =~ "unknown options"

      assert {:error, error} = Ash.create(Post, %{title: "x"}, context: context)
      assert Exception.message(error) =~ "unknown options"
    end

    refute_received {:query, _, _, _}
  end

  test "changesets with different repo options cannot share one statement" do
    watch_queries()

    assert %Ash.BulkResult{status: :error, errors: errors} =
             Ash.bulk_create([%{title: "first"}, %{title: "second"}], Post, :create,
               return_errors?: true,
               transform_changeset: fn changeset ->
                 if Ash.Changeset.get_attribute(changeset, :title) == "first" do
                   Ash.Changeset.set_context(changeset, @context)
                 else
                   changeset
                 end
               end
             )

    assert %Ash.Error.Invalid{errors: [%Ash.Error.Changes.InvalidChanges{message: message}]} =
             Ash.Error.to_error_class(errors)

    assert message =~ "must use the same context.data_layer.repo_opts"
    refute_received {:query, _, _, _}
  end

  test "key order and repeated keys do not split a batch" do
    watch_queries()

    assert %Ash.BulkResult{status: :success, records: [_, _]} =
             Ash.bulk_create([%{title: "first"}, %{title: "second"}], Post, :create,
               return_records?: true,
               transform_changeset: fn changeset ->
                 opts =
                   case Ash.Changeset.get_attribute(changeset, :title) do
                     "first" ->
                       [log: false, telemetry_event: @custom_event]

                     "second" ->
                       [telemetry_event: @custom_event, log: false, telemetry_event: nil]
                   end

                 Ash.Changeset.set_context(changeset, %{data_layer: %{repo_opts: opts}})
               end
             )

    assert_received {:query, @custom_event, "INSERT" <> _, _}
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

    query
  end
end
