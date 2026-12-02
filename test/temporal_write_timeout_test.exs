# SPDX-FileCopyrightText: 2019 ash_postgres contributors <https://github.com/ash-project/ash_postgres/graphs/contributors>
#
# SPDX-License-Identifier: MIT

defmodule AshPostgres.TemporalWriteTimeoutTest do
  @moduledoc """
  A temporal destroy should run its SQL under the action timeout, like a non-temporal one.
  `disable_async?` keeps Ash from awaiting the action in a task, and the test repos'
  `prefer_transaction?: false` keeps it out of a transaction, so the only thing that can
  stop the statement is the timeout passed to the Repo call.
  """
  use AshPostgres.RepoCase, async: false

  require Ash.Expr
  import Ash.Expr

  alias AshPostgres.Test.Interest
  alias AshPostgres.Test.Temporal.Member

  @jan15 ~U[2026-01-15 00:00:00.000000Z]
  @feb1 ~U[2026-02-01 00:00:00.000000Z]

  setup do
    previous = Application.get_env(:ash, :disable_async?)
    Application.put_env(:ash, :disable_async?, true)

    on_exit(fn ->
      if is_nil(previous),
        do: Application.delete_env(:ash, :disable_async?),
        else: Application.put_env(:ash, :disable_async?, previous)
    end)

    :ok
  end

  defp slow(changeset) do
    Ash.Changeset.filter(changeset, expr(fragment("(SELECT true FROM pg_sleep(?))", 0.5)))
  end

  defp timed_destroy(changeset) do
    started = System.monotonic_time(:millisecond)

    result =
      try do
        Ash.destroy(changeset, timeout: 100)
      rescue
        e -> {:error, e}
      end

    {result, System.monotonic_time(:millisecond) - started}
  end

  test "non-temporal destroy stops at the action timeout" do
    interest = Ash.create!(Interest, %{name: "slow"})

    {result, elapsed} =
      interest
      |> Ash.Changeset.for_destroy(:destroy)
      |> slow()
      |> timed_destroy()

    IO.puts("non-temporal destroy, timeout: 100 -> #{inspect(result, limit: 3)} after #{elapsed}ms")
    assert {:error, _} = result
  end

  @tag :temporal
  @tag :postgres_18
  test "temporal destroy stops at the action timeout" do
    member = Ash.create!(Member, %{id: 1, email: "slow@example.com"}, as_of: @jan15)

    {result, elapsed} =
      member
      |> Ash.Changeset.for_destroy(:destroy, %{}, as_of: @feb1)
      |> slow()
      |> timed_destroy()

    IO.puts("temporal destroy, timeout: 100 -> #{inspect(result, limit: 3)} after #{elapsed}ms")
    assert {:error, _} = result
  end
end
