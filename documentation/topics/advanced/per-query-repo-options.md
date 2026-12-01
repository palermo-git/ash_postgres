<!--
SPDX-FileCopyrightText: 2020 Zach Daniel

SPDX-License-Identifier: MIT
-->

# Per-Query Repo Options

Set `context.data_layer.repo_opts` on a query or changeset to control how
Ecto reports its SQL. For example, to label a query and pass metadata to its
telemetry handlers:

```elixir
MyApp.Accounts.User
|> Ash.Query.set_context(%{
  data_layer: %{
    repo_opts: [
      telemetry_event: [:my_app, :accounts, :query],
      telemetry_options: [operation: :list_users]
    ]
  }
})
|> Ash.read!()
```

`:telemetry_event` takes a non-empty list of atoms. Use `nil` or `false` to
turn off the event. `:telemetry_options` becomes the event's `:options`
metadata. `:log` sets the query's log level, and `log: false` turns off
query logging. Pass the same context to `Ash.calculate/3` for a standalone
SQL calculation.

To turn off both telemetry and query logging for an action, use the
`set_context` preparation on a read action or the `set_context` change on
a write action:

```elixir
read :read_sensitive do
  prepare set_context(%{data_layer: %{repo_opts: [telemetry_event: nil, log: false]}})
end
```

Use `repo_opts: nil` to supply no options. AshSql validates the keyword
list with `Spark.Options`. Invalid options come back as an Ash error
before the statement that would use them runs. The error message can
include the rejected value.

## Loading related records

A related load that runs its own query uses that query's options. Set them
on the query passed to the load or configure them on the relationship:

```elixir
has_many :posts, MyApp.Post,
  destination_attribute: :author_id,
  relationship_context: %{data_layer: %{repo_opts: [log: false]}}
```

SQL that runs as part of the parent query, such as the count for the
initial page of a related load, uses the parent's options.

## Bulk writes

Pass the options for bulk updates and destroys in the bulk action's
`context:`:

```elixir
Ash.bulk_update(query, :publish, %{},
  context: %{data_layer: %{repo_opts: [telemetry_event: [:my_app, :publish, :query]]}}
)
```

When a write uses both a query and a changeset, the changeset overrides
the query's options one key at a time. Every changeset written in one
statement must resolve to the same options. A temporal upsert call uses
one set for its shared catalog read and all its writes.

Tenant and timeout options come from Ash. Temporal writes use the repo's
own timeout. Transactions, tenant provisioning, and migrations use the
repo configuration.
