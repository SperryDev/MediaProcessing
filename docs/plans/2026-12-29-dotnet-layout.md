# Reorganize MediaProcessing into the standard .NET layout
State: implementing
Change: Sonnet review of the first draft, plus user answers: move Copilot files to Archive, declare package dependencies, AGPL-3.0.
Branch: feature/dotnet-layout
Worktree: D:\MediaProcessing\MediaProcessing-wt\dotnet-layout
Concurrency: d66c218c3fdd

## Units

### Unit 1: Baseline, solution by component and standards tests
Status: done
Review: model=sonnet prompt=16e36b5a3ec8
Sonnet review of the first draft; folded into this text: slnx rewrite moved here (was in a later unit, so tests could not pass); rules data-driven with negative cases; raw XML; baseline capture added.
Commit: 769ca01
Depends: none

Org.Product is MediaProcessing. Files: tests/MediaProcessing.Tests/ (new), src/MediaProcessing/ (empty packaging csproj), MediaProcessing.slnx, every csproj, Directory.Build.props (keeps TreatWarningsAsErrors), .gitignore.
Baseline, before any code moves, saved outside the repo in F:\scratch\layout-baseline: publish the current Cli win-x64 and record its file list; run a generated fixture with fixed settings and save an Export-Snapshot.ps1 output; one real-model run if the models are present; record the test count (362).
- [ ] Failing tests, reading raw csproj XML and skipping bin/obj: net10.0, Nullable and ImplicitUsings in each csproj; folder, project, assembly and root namespace match; at least one project found; every csproj on disk in the slnx exactly once; no folder repeats or is named src or tests; each folder holds that component's source and test project; product folder, Core, then alphabetical; IsPackable=false except the packaging project. Rules apply to whatever projects exist; each rule helper has a negative case
- [ ] Rewrite the slnx by component (MediaProcessing, Core, Cli) and add projects to it in the units that create them
- [ ] Done: all tests pass; baseline files exist

### Unit 2: Move the PowerShell module and Copilot files out of the repo
Status: done
Review: model=sonnet prompt=1af510bacb21
Sonnet review folded in: Copilot files moved too (user decision); copy and verify before git rm; link test excludes plans; module fallback text updated.
Commit: 5f14a06
Depends: 1

To D:\MediaProcessing\Archive: powershell/, .github/agents, .github/prompts, .github/copilot-*.md, .github/PROTECTED_FILES.md (user decisions). Files: tools/Invoke-Capture.ps1 (module path becomes a required parameter), README.md (module fallback is now the Archive), CLAUDE.md, docs/, .gitignore (drop powershell/ lines), D:\MediaProcessing\CLAUDE.md (lists Archive/; outside git).
- [ ] Failing test: no tracked file under powershell/ or the moved .github paths, and no Markdown path link to them (docs/plans excluded)
- [ ] Create Archive, refuse to overwrite, copy, compare file count and hashes, only then git rm. Ignored obj/ leftovers stay until asked
- [ ] Done: tests pass; Archive holds every moved file

### Unit 3: Safety nets before moving code
Status: done
Review: model=sonnet prompt=9434cc1f7a1a
Added from the Sonnet review: untested ONNX error catch, AI wiring and conversion calls get tests before code moves.
Commit: 2ae6ffd
Depends: 2

Tests only, plus the smallest extraction needed to test the wiring. Files: tests/MediaProcessing.Cli.Tests/ (new, takes CLI, golden and end-to-end pipeline tests, with fixtures and their None copy item), src/MediaProcessing.Cli/PipelineHandler.cs. TempFolder is shared by linked Compile Include; DiagnosticsTests is split.
- [ ] Add tests: a model that throws OnnxRuntimeException still delivers the file and records the error; default settings compose a non-null analyzer and caption writer (extract a composition method); a pipeline run converts a video and embeds a thumbnail
- [ ] Done: all tests pass; total count is 362 plus the new ones

### Unit 4: Core layout and one public type per file
Status: done
Review: model=sonnet prompt=ab22c3655d18
Sonnet review folded in: all areas placed, namespace table written first, stronger type test, namespace change stated for approval.
Commit: e331ce2
Depends: 3

Core has only Contracts/ (interfaces), Models/ (Settings, RunOptions, shared records), Services/<area>/ (Dedup, Diagnostics, Enrich, Geo, Input, Metadata, Output, Pipeline, Rename, Repair, Setup, Storage, Tools) and Extensions/ when it has content. Public namespaces become MediaProcessing.Core.Contracts, .Core.Models and .Core.Services.<area> (approving the plan approves this). Metadata, Input, Tools, Storage and Diagnostics stay in Core because several components use them. Areas that move to components later (Analysis, AI Models, Conversion, Exports) keep their place until their unit.
- [ ] Failing test (reflection or Roslyn, counting record, record struct, enum, delegate and nested public types as allowed only inside their owner; with a negative case): one top-level public type per file under src
- [ ] Write the old-to-new namespace table into docs/plans, then move and split; keep embedded LogicalName values
- [ ] Done: all tests pass with only usings edited

### Unit 5: Extract the Analysis component
Status: done
Review: model=sonnet prompt=f4d5ddb7c7da
Sonnet review folded in: OnnxRuntimeException wrapped in a Core exception, contracts named, Cli wired in the same unit, test split stated.
Commit: 43c57a6
Depends: 4

New src/MediaProcessing.Analysis and tests/MediaProcessing.Analysis.Tests: detectors, image analyzer, caption writer, LLM, ONNX model store and manifest, LLamaSharp and OnnxRuntime packages, embedded models.json and places365.txt. Core/Contracts gets the analyzer and caption interfaces and ModelUnavailableException; model failures (OnnxRuntimeException) are wrapped in a Core exception so the pipeline behaves as before. Cli references and wires it in this unit. AiSettingsTests stays in Core tests.
- [ ] Failing tests: component projects reference Core only; Core references no component and no LLamaSharp or OnnxRuntime
- [ ] Move code and tests
- [ ] Done: all tests pass, including the composition and failing-model tests

### Unit 6: Extract the Conversion component
Status: done
Review: model=sonnet prompt=64af993f9453
Sonnet review folded in: shared records stay in Core, required factories keep per-chunk lifetime, banned type names listed.
Commit: 46266ec
Depends: 5

New src/MediaProcessing.Conversion (MediaConverter, Thumbnailer) and tests project. ConversionOptions, ConversionResult and ConversionOutcome stay in Core/Models; Core/Contracts gets the converter and thumbnailer interfaces; PipelineServices takes required factories that keep the per-chunk lifetime. Cli wires it.
- [ ] Failing test: Core has no type named MediaConverter or Thumbnailer
- [ ] Move code and tests
- [ ] Done: all tests pass, including the convert-and-thumbnail pipeline test

### Unit 7: Extract the Exports component
Status: done
Review: model=sonnet prompt=acd34929d5ed
Sonnet review folded in: Json helper moves with Exports, one contract for three importer signatures, baseline comparison of output and native files.
Commit: 175053f
Depends: 6

New src/MediaProcessing.Exports (Instagram, Snapchat, TikTok importers and the internal Json helper) and tests project. ImportInfo, ImportPlan and ImportItem stay in Core/Models. One contract in Core/Contracts covers the three differing signatures (input: source folder, gallery, download handler, wait, cache, known set; async), and PipelineServices requires it. Cli wires it.
- [ ] Failing test: Core has no importer type; default composition supplies all three importers
- [ ] Move code and tests
- [ ] Compare with the unit 1 baseline: snapshot output identical, published file list has the same native files (onnxruntime, DirectML, llama), one real-model run if models are present
- [ ] Done: all tests pass; differences from the baseline are none or explained

### Unit 8: Packaging project
Status: done
Review: model=sonnet prompt=8ebc7fe87b1f
Sonnet review folded in: dependencies declared (user decision), exact DLL set, fresh pack folder, consumer smoke test.
Commit: ae61607
Depends: 7

src/MediaProcessing has no code. It references Core, Analysis, Conversion and Exports with PrivateAssets=all and copies their DLLs into lib/net10.0 with a custom pack target; third-party dependencies are declared in the package (user decision, differs from the spec's SuppressDependenciesWhenPacking). IncludeBuildOutput=false. Cli is the program and is not in the package.
- [ ] Failing test: pack to a fresh temp folder; lib/net10.0 holds exactly the four DLLs; the nuspec lists every third-party dependency and no MediaProcessing project
- [ ] Smoke test: restore the package from a local feed into a scratch console app and call into each component
- [ ] Done: dotnet pack succeeds with no warnings and both tests pass

### Unit 9: CI, README and licence
Status: done
Review: model=sonnet prompt=2d3fa2b0e8c2
Sonnet review folded in: packages write permission, choco step kept, YAML parsed; AGPL-3.0 licence added (user decision).
Commit: b1bb324
Depends: 8

Files: .github/workflows/ci.yml, README.md (also the package readme), LICENSE (AGPL-3.0, standard text from the SPDX list; downloading it needs the user's yes), package licence expression, docs/.
- [ ] Failing test parsing ci.yml per step and order: pull_request and pushes to main; fetch-depth 0; keeps the choco install of exiftool, ffmpeg, imagemagick; restore, build Release, test, pack, upload package and published win-x64 Cli; publish to GitHub Packages with packages: write, only on main pushes, with --skip-duplicate
- [ ] Write ci.yml, README (package table, how it works, usage, build, test, branches, publishing), LICENSE
- [ ] Done: build, tests and pack succeed locally

### Unit 10: Publish, branches and protection
Status: in progress
Review: model=sonnet prompt=f97f50151bec
Sonnet review folded in: history scan, merge before push, protection after first CI run, explicit approvals.
Depends: 9

Needs the user: commit author for the public repo (Richard@SperryFamily.net is on the existing commits), explicit yes for the first push, and for changing repository settings. SperryDev/MediaProcessing exists, is public and empty.
- [ ] Scan all history, not just the tree, for personal data (powershell/ stays in history unless rewritten: offer a single fresh commit, with a git bundle backup first)
- [ ] Merge feature/dotnet-layout locally; add the remote; push main once, create dev and wip
- [ ] After CI has run once, protect main and dev: PRs only, build-test required, no force push, merge commits allowed
- [ ] Done: CI is green on GitHub and the package appears in GitHub Packages
