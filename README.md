# Project Tracker — usage guide

A local, single-file dashboard for browsing the projects, code, artifacts, and
Codex sessions catalogued in this tracker. The dashboard and the other views are
**generated** from the YAML records in `projects/` and `inbox/` — you never edit
the generated files by hand.

```
docs/project_tracker/
├─ dashboard.html          ← open this (the front-end)
├─ PROJECT_INDEX.md        ← generated table view
├─ project_index.csv       ← generated spreadsheet view
├─ coverage_report.md      ← generated hygiene report
├─ projects/*.yaml         ← canonical records  (edit these)
├─ inbox/*.yaml            ← pending / un-triaged records  (edit these)
├─ schema.md               ← field reference for the YAML
├─ skill/SKILL.md          ← Claude skill that enforces record generation
└─ tools/
   ├─ Generate-TrackerViews.ps1   ← rebuilds all views from YAML
   └─ Repair-TrackerLinks.ps1     ← finds & fixes broken path references
```

---

## Opening the dashboard

Double-click **`dashboard.html`**, or open it in any browser. It is fully
self-contained (no server, no internet needed) and reads its data from a block
embedded at generation time. Because it runs from `file://`, the path links open
your local folders and files directly in Explorer / the OS.

> Re-run the generator (below) whenever you change a YAML record — the dashboard
> shows a snapshot from the last build, not live data.

### Browsing

- **Search** (top bar, or press `/`) matches titles, ids, paths, sessions, tags,
  aliases, and every resolved link.
- **Status strip** across the top shows counts per status; click any tile to
  filter to that status (click again to clear). The red **Broken links** tile
  opens the triage view (below).
- **Confidence** and **Tag** filters live above the project list.
- **Sort** by recently updated, status, title, or broken-link count.
- Click a **project in the left list** to open its full detail on the right:
  locations, code, artifacts & outputs, workflow, sessions, and cleanup notes.
  Use **↑ / ↓** to move through the list.
- Every path shows a **copy button**; broken paths are tinted red and marked
  *missing on disk*.

### Light / dark theme

The **sun/moon button** (top right) toggles light and dark. With no choice saved
it follows your operating-system setting; once you click it, your preference is
remembered on that machine.

---

## Broken links & repository health (triage)

Open triage from the **activity icon** (top right) or the **Broken links** tile.

**Broken links tab** — every record with a path that no longer exists, grouped by
project. A path breaks most often because a **root folder moved**; fixing the one
root re-resolves all the references beneath it. Each group offers:

- **Copy repair command** — runs the repair script for that record (see below).
- **Copy YAML path** — the source record to edit by hand.
- **Open project** — jump to that record in the dashboard.
- A **manual-fix** note naming the exact field(s) to change.

**Repository health tab** — at-a-glance hygiene from the last generation:
untracked repo / AgentSpace folders, untracked root scripts, relative-reference
issues, self-registration issues, unlinked Codex sessions, and **stale records**
(not reviewed in 90+ days). Issue details are listed below the counters.

---

## Fixing broken links

### Option A — automatic (recommended first)

From the repository root, in PowerShell:

```powershell
# Report every broken root + suggested replacement folders (dry run, no changes)
& .\docs\project_tracker\tools\Repair-TrackerLinks.ps1

# Limit to one record
& .\docs\project_tracker\tools\Repair-TrackerLinks.ps1 -Id my-project

# Apply fixes where exactly one matching folder is found
& .\docs\project_tracker\tools\Repair-TrackerLinks.ps1 -Id my-project -Apply
```

The script resolves each record's **root** fields (`project_root`,
`artifact_root`, `related_project_roots`, `related_artifact_roots`,
`source_roots`), flags the missing ones, and fuzzy-searches the repository and
`E:\AgentSpace` for a folder of the same name. With `-Apply` it rewrites the YAML
only when there is a single confident candidate; otherwise it lists the options
for you to choose.

### Option B — manual override (the fallback)

If the folder moved somewhere the search can't find it, or you simply know the
correct path, set the field directly:

```powershell
& .\docs\project_tracker\tools\Repair-TrackerLinks.ps1 `
    -Id my-project -Field artifact_root -NewPath 'E:\AgentSpace\<new-folder-name>' -Apply
```

Or just open the record's `.yaml` (the triage view shows you which file and
field) and edit the root value yourself. Keep Windows paths in single quotes, and
only **root** fields hold absolute/relative locations — the references inside a
record are always relative to a root, so you rarely touch them.

> **Tip:** if a reference is broken but its root is fine, the file or folder was
> moved or deleted. Update the reference, or remove it if the output is gone.

After any fix, **regenerate** (below) so the dashboard and reports refresh.

---

## Regenerating the views

```powershell
& .\docs\project_tracker\tools\Generate-TrackerViews.ps1
```

This rebuilds `dashboard.html`, `PROJECT_INDEX.md`, `project_index.csv`, and
`coverage_report.md` from the YAML records, re-checks which paths exist on disk,
and refreshes the health counters. Use `-CheckOnly` to validate the records and
print the coverage summary without writing any files.

---

## Adding or editing a record

Edit (or add) a `*.yaml` file in `projects/` (canonical) or `inbox/` (pending),
following `schema.md`. Required fields: `id`, `title`, `status`, `confidence`,
`updated`, `summary`. Keep root folders in the root fields and everything else
relative to them, then regenerate.

---

## Claude skill (automated record generation)

A **Claude skill** for enforcing generation of the YAML records is included under
`skill/SKILL.md`. It encodes the schema, the "tracker threshold" (when a
workstream deserves a canonical record versus an inbox roll-up), the
rooted-relative-reference rules, and the self-registration manifest — so the
agent maintains the catalog consistently instead of guessing the format. (The
equivalent OpenAI Codex skill already lives in your Codex configuration.)
