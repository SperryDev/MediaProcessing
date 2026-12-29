# MediaProcessing

## Layout

- `src/MediaProcessing.Core`: `Contracts/`, `Models/`, `Services/<area>/`. `Analysis`, `Conversion` and `Exports` are
  component projects that reference Core only; `Cli` composes them.
- `src/MediaProcessing` builds the one NuGet package and holds no code. A new third-party package in a component is
  also declared there.
- Tests are in `tests/<project>.Tests`; `tests/MediaProcessing.Tests` holds the repository rules (layout, solution,
  package, CI).
- One top-level type per file. Ask before deleting files or changing public namespaces.

## Branches

`main` is released code, `dev` integrates, `wip` collects finished branches. `dev` and `main` change by pull request.

## Rules

- .NET 10, warnings are errors, package versions in `Directory.Packages.props`.
- Test: `dotnet test MediaProcessing.slnx`. Real-model tests run only when `MEDIAPROCESSING_TEST_MODELS`
  (folder of ONNX files) or `MEDIAPROCESSING_TEST_LLM` (GGUF file) is set.
- Behaviour that differs from the module goes in `docs/behaviour.md`; unverified or unfinished work in
  `docs/open-items.md`.
- Staging paths must stay short: ImageMagick fails past 260 characters.
- Model files are never committed; add downloads to `src/MediaProcessing.Analysis/models.json` with hash and licence.
