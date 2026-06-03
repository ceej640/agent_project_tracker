---
name: project-tracker
description: Use when creating, updating, reviewing, relocating, or cleaning up reusable project code; when durable generated artifacts should remain discoverable; when a user asks to find prior project examples or capabilities; or when project provenance should be tracked with canonical YAML records.
---

# Project Tracker

Use this skill to keep a local project catalog current, searchable, and useful for future agents or maintainers.

## Tracker Layout

The tracker root is repository- or workspace-local and should be provided by the user, discovered from existing files, or inferred from the current workspace. Recommended layout:

```text
<tracker-root>/
  projects/*.yaml
  inbox/*.yaml
  templates/*.yaml
```

Canonical project records live in `projects/*.yaml`. Pending or uncertain roll-ups live in `inbox/*.yaml`. Do not treat generated indexes, dashboards, or reports as canonical; update YAML records first.

## Required Workflow

1. Before substantial project or analysis work, search existing tracker records for project IDs, aliases, code paths, artifact paths, session IDs, and thread names.
2. Decide whether the work crosses the tracker threshold below. Do not create a canonical record just because an agent thread exists.
3. If a matching record exists, use it as context and update it when intent, status, roots, entry points, outputs, dependencies, cleanup decisions, or provenance change.
4. If no matching record exists and the work crosses the threshold, create a new YAML record under `projects/`.
5. If the work is below threshold or uncertain, update an existing record or add a pending roll-up under `inbox/` instead of creating a canonical project.
6. Summarize session provenance concisely in `session_refs`; do not copy raw conversations into the tracker.
7. If the project has a local folder that may later be moved or discovered independently, add a local self-registration manifest such as `PROJECT_TRACKER.yaml` that points back to the canonical record.

## Tracker Threshold

Create or promote a canonical tracker record only when the work is likely to be useful as a future retrieval, reuse, provenance, or cleanup unit.

A work item crosses threshold if at least one is true:

- It creates or modifies a reusable tool, library, analysis pipeline, report generator, application, or workflow.
- It creates a durable analysis or research workstream with outputs that should be findable later.
- It changes code organization, dependencies, cleanup policy, or migration decisions.
- It is a multi-session or forked workstream with independent entry points, roots, lifecycle, or reuse value.
- It is legacy context, a dependency, or a data/artifact source that future agents might otherwise misclassify.

Do not create one record per prompt, thread, minor bug fix, benchmark run, report revision, generated output folder, or small variant. Attach those to an existing record through `session_refs`, aliases, artifact refs, cleanup notes, or a pending inbox roll-up.

Forks and variants get their own canonical records only when independently reusable or when they need separate cleanup/migration decisions. Otherwise, use `parent_record` or a local manifest with `registration_scope: child_of_parent`.

## Record Rules

- Use stable lowercase `id` values such as `image-registration-tool` or `model-order-study`.
- Required fields: `id`, `title`, `status`, `confidence`, `updated`, and `summary`.
- Common statuses: `active`, `stable`, `pending_triage`, `needs_cleanup`, `archived`, `legacy_context`.
- Common confidence values: `high`, `medium`, `low`.
- Use `pending_triage` and `confidence: low` for uncertain historical discoveries.
- Every threshold-crossing project should define `project_root` and `artifact_root`. Use `none` only when a root does not apply.
- Use `related_project_roots`, `source_roots`, or `related_artifact_roots` for secondary, fork, external-source, or historical roots.
- Only root fields should hold absolute locations. File references should be relative to `project_root`, `artifact_root`, or a related root.
- Put generated artifacts in typed relative fields instead of prose: `generated_data_refs`, `metadata_refs`, `figure_source_refs`, `figure_raster_refs`, `figure_vector_refs`, `report_refs`, `log_refs`, `validation_refs`, and `other_artifact_refs`.
- Include practical entry points and manual run commands when known.
- Add cleanup notes when generated outputs are mixed with code, code needs relocation, or a folder should not be deleted blindly.

## Roots And References

Use roots plus relative references so projects can move without rewriting every path.

```yaml
project_root: 'src/my_project'
related_project_roots:
artifact_root: '../artifacts/my_project'
related_artifact_roots:
code_refs:
  - 'run_analysis.py'
generated_data_refs:
  - 'runs/2026-06-02/summary.csv'
metadata_refs:
  - 'runs/2026-06-02/manifest.yaml'
report_refs:
  - 'reports/final_report.pdf'
```

Artifact categories:

- `generated_data_refs`: generated data such as MAT, CSV, XLSX, JSON, YAML, NPZ, HDF5, TIFF, or other data products.
- `metadata_refs`: manifests, provenance, checksums, run configs, sidecars, and reproducibility metadata.
- `figure_source_refs`: editable/raw figure files such as FIG or notebook-generated figure sources.
- `figure_raster_refs`: PNG, JPG, TIF, or other raster figure exports.
- `figure_vector_refs`: EPS, SVG, PDF, or other vector figure exports.
- `report_refs`: PDF, HTML, Markdown, TeX, DOCX, PPTX, or other report outputs.
- `log_refs`: stdout, stderr, job logs, benchmark logs, and trace logs.
- `validation_refs`: render checks, test results, comparison tables, screenshots, or validation summaries.
- `other_artifact_refs`: generated artifacts that do not fit the above categories.

If wildcard artifact refs are used, prefer folder-level summaries in generated views. Avoid listing hundreds of raw files in the YAML unless each file is individually important.

## Templates

Use `assets/templates/project_record.template.yaml` for canonical records.

Use `assets/templates/PROJECT_TRACKER.template.yaml` for optional local self-registration manifests stored inside a project or artifact root.

## Self-Registration Manifests

A local `PROJECT_TRACKER.yaml` manifest is not canonical. It is a pointer that helps a copied or relocated folder identify itself.

Use one when a project folder, artifact root, or child variant should be self-identifying. Keep it short and update the canonical record when the manifest changes.

Recommended manifest fields:

- `tracker_id`: canonical record ID.
- `title`: short project name.
- `canonical_record`: path or URL to the canonical YAML record.
- `registration_scope`: `canonical_project`, `child_of_parent`, `artifact_root`, `legacy_dependency`, or `source_root`.
- `project_role`: `code`, `code_hub`, `tool`, `variant`, `artifact_root`, `legacy_dependency`, `source_root`, or `mixed`.
- `status`: current status.
- `project_root`: project/code root relative to the workspace when possible.
- `artifact_root`: output/data/report root, or `none`.
- `entry_points`: key scripts, commands, notebooks, apps, or workflows.
- `last_reviewed`: ISO date.

## Coordination

When work creates durable generated outputs, keep reusable code separate from generated artifacts where practical. Record artifact roots, manifests, and report locations in the tracker so future agents can find them without searching entire disks or repositories.
