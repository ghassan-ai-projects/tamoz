# Machine outputs

The JSON documents below, and every worker event line, name their shape in a
`schema` field: `tamoz.<name>.v<N>`. A program
reading them checks `schema` first. Before 1.0 any release may raise `N`
(ADR-059); there is no compatibility shim.

| `schema` | Printed by |
|---|---|
| `tamoz.queue_add.v1` | `queue add --json`: `thread`, `request_id`, `status` (the request's state; an earlier request under the same id keeps its own) |
| `tamoz.queue_list.v1` | `queue list --json`: `pending` |
| `tamoz.request_changes.v1` | `queue changes --json`: `changes` (`cursor`, `thread`, `request_id`, `status`, `at_ms`), `next` |
| `tamoz.request_cancel.v1` | `queue cancel --json`: `thread`, `request_id`, `cancel_request_id`, `status` |
| `tamoz.request_result.v1` | `result --json`: `state`, `reason`, `answer`, `report`, `result`, `usage`, `checkpoint_id`, `digest` |
| `tamoz.status.v1` | `status --json`: `drained`, `pending_work`, `paused_approvals`, `blocked_effects`, … |
| `tamoz.session_status.v1` | each entry of `status --json` `session_status` |
| `tamoz.backup.v1` | `backup --json`: `destination`, `bytes`, `pages`, `store_schema_version`, `created_at_ms` |
| `tamoz.worker_event.v1` | each line the worker writes: `event`, `ts`, and the event's fields |
| `tamoz.event.v1` | each line of a one-shot run with `--json` |
| `tamoz.scheduled_work.v1` | `status --json` `scheduled_work` |

`result`'s `digest` is `Tamoz::Core.digest("tamoz.request_result.v1\n", body)`
over the document without `schema` and `digest`. `state` is `queued`,
`running`, `paused` or `ended`; `reason` is set once it has ended
(`answered`, `reported`, `returned_result`, `cancelled_by_user`,
`budget_exhausted`, `failed`, …). A request paused for an approval continues
under the decision's own request id; `result` for the original id follows it to
its outcome, while `queue changes` lists the decision request under its own id.
`usage.tool_calls` counts every tool call the model made, refused ones included.
