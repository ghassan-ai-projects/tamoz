# ADR-065 — A runtime may declare one schema-checked result a read-only turn ends with

**Status:** Accepted 2026-12-07
**Date:** 2026-12-07
**Tier:** F
**Implementation:** Complete — the real-model check is recorded in the Studio requests bar (C1)
**Relates to:** [ADR-048](./adr-048-tamoz-owns-the-model-boundary-one-digest-bound-openai-compatible-transport.md) (the tool schemas a provider must accept), [ADR-058](./adr-058-domain-knowledge-is-digest-pinned-data-never-code.md) (the caller's shape arrives as data)

An operator may declare, in the runtime's configuration, one kind of structured result and its JSON Schema; a read-only turn with probes may end by returning one, and Tamoz stores it only when it meets the schema.

## Context

A program on the agent node (Agent Studio) needs the answer to some requests as a document it can render, not as prose. The findings report already ends a read-only turn with a checked document, but its shape is Tamoz's own. Letting the caller's shape into Tamoz's code would break ADR-058; letting the model return free JSON would put unchecked documents in the record.

## Decision

- **One kind per runtime, as data.** `config.yaml` `harness.result` gives a name, when to return one, and a schema file inside the runtime directory (at most 64 KiB).
- **A provider-safe schema subset.** `Harness::ResultKind` accepts only `type`, `properties`, `required`, `items`, `enum`, `description`, `minimum`, `maximum`, `minItems`, `maxItems`, `maxLength` and `additionalProperties: false`, with an object at the root. Anything else is refused at startup.
- **Offered where the findings report is.** The tool `return_<name>` takes a summary and the document, on a read-only turn with probes, as the last call of its step.
- **Checked before it is kept.** The document is validated with `json_schemer`; a failing one goes back to the model with the errors and is never stored. An accepted one becomes the turn's verification: `answer` is the summary, `result` is `{kind, document, schema_digest}`, the terminal reason `returned_result`.

## Consequences

A caller gets a document in its own shape through `tamoz result`, and Tamoz carries none of that shape. **Cost:** one kind per runtime; a schema needing `oneOf`, `$ref` or patterns must be flattened; the check proves shape, never that the content is true.

## Invariants

- 35 — capability authority is local, intersected, and content-addressed.

## Threat model

**Asset:** the stored record of a turn's answer. **Adversary:** a model returning malformed or oversized output; a configuration pointing outside the runtime.

| Threat | Mitigation |
|---|---|
| A malformed document is stored | Validated before acceptance; refused back to the model |
| A schema a provider rejects stops every turn | The subset is checked at startup |
| The schema file is read from elsewhere | The path must resolve inside the runtime directory; 64 KiB cap |

**Residual risk:** a document that meets its schema can still be wrong; the caller reads it as the model's claim, with the evidence the turn gathered.

## History

- 2026-12-07: decided by the owner (Agent Studio request TZ-6, "views ship").
