# ADR-004: Separation of ETS Computed Properties (`.Types.ps1xml`) and Presentation (`.Format.ps1xml`)

- **Status:** Accepted
- **Related Requirements:** `FR-05`, `FR-07`, `NFR-08`

---

## Context

`Get-AwakeStatus` returns a `PSAwake.Status` object consumed in two distinct ways:

1. **Interactive CLI & Prompt Display:** Users want a concise 7-column table (`awakestatus`), a detailed list (`awakestatus | Format-List`), and a ready-to-print `[AWAKE]` / `[AWAKE+DISP]` prompt badge in `$PROFILE`.
2. **Automation & Scripting:** Scripts inspect properties such as `(Get-AwakeStatus).IsAnyAwake`, `(Get-AwakeStatus).RemainingFormatted`, or `Get-AwakeStatus | Select-Object Summary`.

If display strings like `RemainingFormatted` or `PromptBadge` are calculated only inside `.Format.ps1xml` `ScriptBlock` columns, they exist solely during console rendering and cannot be queried programmatically by scripts or `$PROFILE` functions.

---

## Decision

Split metadata responsibilities cleanly between PowerShell's Extended Type System and Formatting layers:

1. **`PSAwake.Types.ps1xml` (Data & Computed Model):**
   - Defines `AliasProperty` shortcuts (`Active`, `Mode`, `Depth`).
   - Defines `ScriptProperty` computed members (`IsAnyAwake`, `IsIndefinite`, `RemainingFormatted`, `PromptBadge`) using `InvariantCulture` formatting.
   - Defines the `Summary` `PropertySet` for `Select-Object -Property Summary`.
2. **`PSAwake.Format.ps1xml` (Pure Presentation Layer):**
   - Defines `PSAwake.Status.TableView` (referencing `RemainingFormatted` and formatting null placeholders as `-`) and `PSAwake.Status.ListView`.

---

## Consequences

`Elapsed` is sampled by `Get-AwakeStatus` with `Remaining`, rather than computed later by a type script property.

- **Positive:** `$PROFILE` prompt wrappers (`$st.PromptBadge`), automated scripts (`$st.IsAnyAwake`), and `Format-Table` views all share a single source of truth without duplicating formatting logic inside `Get-AwakeStatus`.
- **Requirement:** Tests and installer reloads that re-import `PSAwake` in the same session remove stale `PSAwake.Status` `TypeData` (`Remove-TypeData`) before `Import-Module -Force` so updated ETS definitions apply cleanly across both PowerShell 5.1 and 7+.
