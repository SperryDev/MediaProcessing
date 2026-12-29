# C# version

- .NET 10, warnings are errors, package versions in `Directory.Packages.props`.
- Test: `dotnet test MediaProcessing.slnx`. Real-model tests run only when `MEDIAPROCESSING_TEST_MODELS`
  (folder of ONNX files) or `MEDIAPROCESSING_TEST_LLM` (GGUF file) is set.
- Behaviour that differs from the module goes in `docs/behaviour.md`; unverified or unfinished work in
  `docs/open-items.md`.
- Staging paths must stay short: ImageMagick fails past 260 characters.
- Model files are never committed; add downloads to `src/MediaProcessing.Analysis/models.json` with hash and licence.
