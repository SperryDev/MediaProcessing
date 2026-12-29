# CLAUDE.md Context Reduction Design

**Date:** 2026-05-31  
**Goal:** Reduce tokens loaded on every Claude Code conversation by extracting pure reference sections from CLAUDE.md into on-demand files under `docs/claude/`.

---

## Problem

CLAUDE.md is 488 lines and is injected in full into every conversation context. A significant portion is pure reference material (function signatures, field lists) that is only needed occasionally — not on every edit. Keeping it all inline wastes ~200-230 lines of context on every session.

## Approach: Hybrid A+C Extraction

Keep high-signal **behavioral** sections inline (they actively prevent mistakes on every edit). Extract pure **reference lookup** sections to `docs/claude/` files, read on demand.

---

## What Moves Out

| Section | Destination file | Approx lines |
|---|---|---|
| Shared helper functions (full signatures + descriptions) | `docs/claude/helper-reference.md` | ~120 |
| Metadata field list (all tags, formats, write rules) | `docs/claude/metadata-fields.md` | ~80 |
| `-DestDir` routing convention (full detail) | `docs/claude/dest-dir-convention.md` | ~20 |
| `Get-MediaSource` detection patterns | `docs/claude/media-source-detection.md` | ~10 |

Each extracted section is replaced in CLAUDE.md with a 1-2 line pointer:

> `## Shared helper functions — see [docs/claude/helper-reference.md](docs/claude/helper-reference.md). Do not re-implement these — read the file before writing any new logic.`

---

## What Stays Inline

These sections are behavioral constraints that shape every edit and must be loaded upfront:

- PowerShell gotchas (failure triage, 18+ entries)
- Orchestrator pattern + finally block template
- Step logging contract (FunctionStart, FunctionSummary, mandatory events)
- Testing rules (Pester v5, CWD, cleanup, duplicate-name rule, file size limit)
- Required conventions (write path, exiftool, ffmpeg, SOLID, dot-sourcing, RAM disk)
- Architecture, commands, plans conventions
- Downstream consumers (PhotoPrism, Microsoft Photos, Lightroom)
- Scale requirement

---

## File Structure

```
docs/
  claude/
    helper-reference.md         # Full helper function signatures by category
    metadata-fields.md          # All exiftool field names, formats, write rules
    dest-dir-convention.md      # -DestDir routing rules for converters + orchestrators
    media-source-detection.md   # Get-MediaSource covered sources + detection notes
```

---

## Expected Outcome

CLAUDE.md shrinks from ~488 lines to ~250-260 lines (~45% reduction). Reference files are read on demand when I need specific function signatures or field names.

---

## Implementation Steps

1. Create `docs/claude/helper-reference.md` — copy the full "Shared helper functions" section
2. Create `docs/claude/metadata-fields.md` — copy the full metadata field list + format rules
3. Create `docs/claude/dest-dir-convention.md` — copy the `-DestDir` convention section
4. Create `docs/claude/media-source-detection.md` — copy the `Get-MediaSource` patterns section
5. Edit CLAUDE.md — replace each extracted section with a short pointer
6. Verify line count reduction
