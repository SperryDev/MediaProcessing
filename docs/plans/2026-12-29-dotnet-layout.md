# Reorganize MediaProcessing into the standard .NET layout
State: draft

## Units

### Unit 1: Repo-standards tests and build settings
Status: pending

Org.Product is MediaProcessing (no org prefix). Files: tests/MediaProcessing.Tests/ (new), Directory.Build.props, every csproj, version.json, .gitignore, .gitattributes, MediaProcessing.slnx.
- [ ] Failing test: each csproj declares TargetFramework net10.0, Nullable and ImplicitUsings; folder, project, assembly and root namespace names match; every csproj on disk is in the slnx exactly once; no solution folder repeats or is named src or tests; non-packaging projects set IsPackable=false
- [ ] Make the csproj and props changes; version.json releases from main only
- [ ] Done: new tests and the existing 362 pass

### Unit 2: Move the PowerShell module out of the repo
Status: pending

Move powershell/ to D:\MediaProcessing\Archive\powershell (user decision). Files: tools/Invoke-Capture.ps1 (module path becomes a required parameter), README.md, CLAUDE.md, docs/, .gitignore, D:\MediaProcessing\CLAUDE.md (lists Archive/).
- [ ] Failing test: the repo has no powershell/ folder and no tracked path or doc link into it
- [ ] Copy to Archive, compare file count and hashes, then remove from the repo
- [ ] Done: tests pass; Archive holds every moved file

### Unit 3: Core layout and one public type per file
Status: pending

Core gets Contracts/, Models/, Services/<area>/, Extensions/. Namespaces follow folders, so public namespaces change (MediaProcessing.Core.X becomes Core.Contracts, Core.Models or Core.Services.X). AI model loading leaves Models/ for Analysis in unit 4. Metadata, Input, Tools, Storage and Diagnostics stay in Core because several components use them.
- [ ] Failing test: each .cs file under src declares at most one public type; Core has only those four top folders
- [ ] Move and split the files; no behaviour change
- [ ] Done: all tests pass with no test logic edited, only usings

### Unit 4: Extract the Analysis component
Status: pending

New src/MediaProcessing.Analysis (detectors, image analyzer, LLM, ONNX model loading and manifest, LLamaSharp and OnnxRuntime packages) and tests/MediaProcessing.Analysis.Tests. The pipeline in Core reaches it only through interfaces in Core/Contracts. Component holds its Adapter, Formatter and Variant types where it has them; no empty placeholder types.
- [ ] Failing test: component projects reference Core only; Core references no component and no LLamaSharp or OnnxRuntime
- [ ] Move code and its tests; embedded models.json and places365.txt move with it
- [ ] Done: all tests pass

### Unit 5: Extract the Conversion component
Status: pending

New src/MediaProcessing.Conversion (media converter, thumbnailer) and tests/MediaProcessing.Conversion.Tests; interfaces in Core/Contracts.
- [ ] Failing test: the unit 4 reference rules also cover Conversion, and Core has no conversion types
- [ ] Move code and tests
- [ ] Done: all tests pass

### Unit 6: Extract the Exports component
Status: pending

New src/MediaProcessing.Exports (Instagram, Snapchat, TikTok imports) and tests/MediaProcessing.Exports.Tests; interfaces and shared import models in Core.
- [ ] Failing test: the reference rules also cover Exports, and Core has no export importer types
- [ ] Move code and tests
- [ ] Done: all tests pass

### Unit 7: Cli composition and solution order
Status: pending

Cli is the program, not a library component: it is the one project that references every component and wires the contracts. New tests/MediaProcessing.Cli.Tests takes the CLI and end-to-end pipeline tests. Slnx folders: MediaProcessing, Core, then Analysis, Cli, Conversion, Exports, each with its source and test project, forward slashes.
- [ ] Failing test: slnx folder names and order; each folder holds that component's source and test project
- [ ] Wire Cli, move the tests, rewrite the slnx
- [ ] Done: all tests pass; a published Cli runs doctor and a fixture run as before

### Unit 8: Packaging project
Status: pending

src/MediaProcessing has no code. It references Core and the components with PrivateAssets=all, sets SuppressDependenciesWhenPacking and copies their DLLs into lib/ with a custom pack target. Known effect: the package then declares no third-party dependencies, so a consumer must add LLamaSharp, OnnxRuntime, MetadataExtractor, GeoTimeZone and Sqlite itself.
- [ ] Failing test: pack the project and check lib/net10.0 holds every Core and component DLL, and the nuspec lists no dependencies
- [ ] Implement the pack target
- [ ] Done: dotnet pack succeeds and the test passes

### Unit 9: CI and README
Status: pending

Files: .github/workflows/ci.yml, README.md, docs/.
- [ ] Failing test: ci.yml runs on pull_request and pushes to main, checks out with fetch-depth 0, restores, builds Release, tests, packs, uploads the package and a published win-x64 Cli, and publishes to GitHub Packages only on main pushes
- [ ] Write ci.yml; README with package table, how it works, usage, build, test, branches, publishing
- [ ] Done: build, tests and pack succeed locally

### Unit 10: Publish, branches and protection
Status: pending

Needs the user's answers: commit author for the public repo, then go-ahead to push and to change repository settings. Public content gets a personal-data scan first.
- [ ] Scan the tree and history for personal data
- [ ] Push main; create dev and wip from it
- [ ] Protect main and dev: PRs only, CI required, no force push (ask before changing settings)
- [ ] Done: CI is green on GitHub and the package appears in GitHub Packages
