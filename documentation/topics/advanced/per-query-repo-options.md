<!--
SPDX-FileCopyrightText: 2020 Zach Daniel

SPDX-License-Identifier: MIT
-->

# Per-Query Repo Options

Set `context.data_layer.repo_opts` on a query or changeset to pass options to
the Ecto repo calls AshPostgres makes for it. The supported options are the
[Ecto shared options](https://hexdocs.pm/ecto/Ecto.Repo.html#module-shared-options)
that control observability:

- `:telemetry_event` sets the query event name. Pass a list of atoms for a
  custom event, or `nil` or `false` to emit no event.
- `:telemetry_options` is passed to telemetry handlers as the event's
  `:options` metadata.
- `:log` sets the log level for the query, or `false` to disable logging.

```elixir
MyApp.Accounts.User
|> Ash.Query.set_context(%{
  data_layer: %{repo_opts: [telemetry_event: [:my_app, :sensitive, :query], log: false]}
})
|> Ash.read!()
```

Set them for every call to an action with the built-in `set_context`
preparation or change:

```elixir
read :read_sensitive do
  prepare set_context(%{data_layer: %{repo_opts: [log: false]}})
end

update :update_sensitive do
  change set_context(%{data_layer: %{repo_opts: [log: false]}})
end
```

Pass them to one call through the `:context` option, for example
`Ash.bulk_create(inputs, MyApp.Accounts.User, :create, context: %{data_layer: %{repo_opts: [log: false]}})`.

## Rules

- The value must be a keyword list of the options above. AshSql validates it
  with `Spark.Options`, so anything else is a `Spark.Options.ValidationError`,
  raised before the statement that would use the options runs. Earlier
  statements still run: a parent read completes before an invalid option on
  its related load is rejected.
- The tenant and the timeout come from Ash's own options, never from
  `repo_opts`.
- An update or destroy built from a query and a changeset uses the
  changeset's options when it has them, and the query's otherwise.
- A bulk action runs each batch as one statement, so every changeset in a
  batch must use the same options, in any order; a batch that mixes them is
  an error.
- A related load that runs its own query uses that query's options. To set
  them, use the destination action's preparation or the load's query; the
  parent query's options do not carry over. A count that Ash computes inside
  the parent's statement, such as a paginated load's count, runs with the
  parent's options.
- Transaction commands, tenant provisioning and migrations use the repo's own
  configuration.
