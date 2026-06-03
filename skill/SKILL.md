---
name: project-tracker-records
description: >-
  Create and maintain Project Tracker YAML records to spec. Use whenever work in
  this repository should be catalogued in docs/project_tracker — covers the
  tracker threshold (when a workstream earns a canonical record vs. an inbox
  roll-up), the strict YAML subset, required/recommended fields, the
  rooted-relative-reference rule, the self-registration manifest, and
  regenerating the views afterward. docs/project_tracker/schema.md is the source
  of truth; this skill is the enforceable working policy.
---

# Project Tracker — record generation

A Claude Skill that keeps the project tracker consistent. Apply it when adding or
updating a tracked project so records match the format the generator expects.

## 1. Decide whether the work needs a record (the tracker threshold)

Create or promote a **canonical** record only when the work is likely to be a
future retrieval, reuse, or cleanup unit — at least one is true:

- it creates a reusable tool, library, pipeline, or report generator with an
  entry point a person or agent may run again;
- it creates a durable analysis workstream with outputs that must be findable;
- it changes code organization, dependencies, or cleanup/migration decisions;
- it is a multi-session / forked workstream with independent code paths;
- it is legacy context or a dependency future agents must not misclassify.

**Do not** create one canonical record per thread, prompt, bug fix, benchmark
run, report revision, or output folder. Attach those to an existing record via
`session_refs`, `cleanup_notes`, aliases, or a pending inbox roll-up. A
fork/variant gets its own canonical record only if independently reusable;
otherwise give it a local `PROJECT_TRACKER.yaml` with
`registration_scope: child_of_parent` pointing at the parent. When unsure, add a
pending record to `inbox/` rather than minting a canonical one.

## 2. Where records live

- Canonical: `docs/project_tracker/projects/<id>.yaml` (one file per record).
- Pending / un-triaged: `docs/project_tracker/inbox/<name>.yaml`.
- The file name matches the `id`. Never hand-edit generated files
  (`dashboard.html`, `PROJECT_INDEX.md`, `project_index.csv`,
  `coverage_report.md`).

## 3. YAML format — strict subset (the parser is intentionally small)

- Top-level scalars only: `key: value`.
- Top-level lists only:
  ```yaml
  tags:
    - phase-diversity
    - reports
  ```
- **No nested maps, no multi-line/blocked scalars, no inline `[...]`/`{...}`.**
- Wrap Windows paths in **single quotes**; escape an internal quote by doubling
  it (`''`).
- Keep every description on **one line**.
- List items are two spaces, a dash, a space: `  - value`.

## 4. Required fields (every record)

| field | rule |
|---|---|
| `id` | stable lowercase identifier, matches file name |
| `title` | human-readable name |
| `status` | one of `active`, `stable`, `pending_triage`, `needs_cleanup`, `archived`, `legacy_context` |
| `confidence` | one of `high`, `medium`, `low` |
| `updated` | ISO date (`YYYY-MM-DD`) the record was last reviewed |
| `summary` | one sentence, human |

## 5. Recommended fields (use what applies)

- Intent: `code_intent`.
- Roots: `project_root`, `related_project_roots`, `source_roots`,
  `artifact_root`, `related_artifact_roots`, `self_registration_paths`,
  `parent_record`.
- Discovery / labels: `tags`, `aliases`, `confirmed_code_paths`,
  `possible_code_paths`.
- Typed references (relative to a root): `code_refs`, `generated_data_refs`,
  `metadata_refs`, `figure_source_refs`, `figure_raster_refs`,
  `figure_vector_refs`, `report_refs`, `log_refs`, `validation_refs`,
  `other_artifact_refs`, `root_scripts`.
- Operation: `entry_points`, `manual_run_commands`, `expected_inputs`,
  `expected_outputs`, `dependencies`.
- History / lifecycle: `session_refs` (`date | id | thread | summary`),
  `cleanup_notes`, `related_records`.

## 6. Rooted relative references — the rule that keeps the tracker healthy

- **Only root fields** (`project_root`, `related_project_roots`,
  `source_roots`, `artifact_root`, `related_artifact_roots`) hold absolute or
  repo-rooted locations.
- **Every other reference is relative to one of those roots** — never absolute,
  never containing a drive letter, `\\…` UNC, or `%USERPROFILE%`.
- Repo-local roots are written **relative to the repository root**; generated
  output roots normally live under `E:\AgentSpace`.
- If a folder moves, **update the one root field** — do not rewrite every
  reference beneath it.

## 7. Self-registration manifest

A reusable folder that crosses the threshold carries a local
`PROJECT_TRACKER.yaml` (a pointer, not the canonical record, so the folder
identifies itself if copied/moved). Required keys: `tracker_id` (== canonical
`id`), `title`, `canonical_record`, `registration_scope`
(`canonical_project` | `child_of_parent` | `artifact_root` |
`legacy_dependency`), `project_role`, `status`, `project_root`, `artifact_root`,
`entry_points`, `last_reviewed`. List it in the record's
`self_registration_paths`.

## 8. After creating or editing a record — always

1. Set `updated` (and any `last_reviewed`) to today.
2. Validate without writing:
   `& .\docs\project_tracker\tools\Generate-TrackerViews.ps1 -CheckOnly`
   — fix any reported missing-field, duplicate-id, or relative-reference issue.
3. Regenerate the views:
   `& .\docs\project_tracker\tools\Generate-TrackerViews.ps1`

## 9. Minimal valid record (template)

```yaml
id: my-analysis-pipeline
title: My Analysis Pipeline
status: active
confidence: high
updated: 2026-01-01
summary: "One-sentence description of what this workstream is and why it matters."
code_intent: "What the code exists to do."
project_root: 'RelativeToRepoRoot\MyAnalysisPipeline'
artifact_root: 'E:\AgentSpace\MyAnalysisPipeline'
tags:
  - example
entry_points:
  - 'run_pipeline.m'
code_refs:
  - 'src\run_pipeline.m'
report_refs:
  - 'runs\2026-01-01\reports\summary.pdf'
session_refs:
  - '2026-01-01 | <session-id> | <thread name> | What happened in the session.'
```
