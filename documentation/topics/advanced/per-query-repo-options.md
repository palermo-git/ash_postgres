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
  custom event, or `nil` to emit no event.
- `:telemetry_options` adds metadata to the event's `:options` field.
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

- The value must be a keyword list of the options above, each given at most
  once. Anything else returns an error before any SQL runs.
- The tenant and the timeout come from Ash's own options, never from
  `repo_opts`.
- An update or destroy built from a query and a changeset uses the
  changeset's options when it has them, and the query's otherwise.
- A bulk action runs each batch as one statement with the options of the
  batch's first changeset.
- A related load runs its own query and uses that query's options. To set
  them, use the destination action's preparation or the load's query; the
  parent query's options do not carry over.
- Transaction commands, tenant provisioning and migrations use the repo's own
  configuration.
