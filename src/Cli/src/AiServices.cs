using MediaProcessing.Analysis;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli;

/// <summary>The analyzer and caption writer that the settings ask for.</summary>
internal sealed class AiServices : IDisposable
{
    private readonly ImageAnalyzer _analyzer;
    private readonly LlmEnricher _captions;

    public AiServices(
        Settings settings, IProcessRunner runner, string defaultModelFolder, HttpClient? download, Action<string> warn)
    {
        var store = new ModelStore(
            ModelManifest.Shipped(), settings.ModelFolder ?? defaultModelFolder, FileNames(settings), download);
        // Scene is built by the install, not downloaded: without a path or a built model it is not asked for.
        // Art is downloaded on first use, so it is always asked for.
        _captions = new LlmEnricher(
            async token => LlamaModel.Load(await store.ResolveAsync("llm", token).ConfigureAwait(false)),
            warn, LlmLimits.Default);
        var wanted = settings.Ai.Where(a => a is not "scene"
            || settings.ModelPaths.ContainsKey(a) || store.IsBuilt(a)).ToList();
        _analyzer = new ImageAnalyzer(
            runner, wanted,
            async (name, token) => OnnxModel.Load(
                await store.ResolveAsync(name == "face" ? "face-detection" : name, token).ConfigureAwait(false),
                OnnxModel.DirectMl, warn),
            warn, settings.AiThresholds);
        Analyzer = wanted.Count > 0 ? _analyzer : null;
        Captions = settings.Ai.Contains("llm") ? _captions : null;
    }

    public ImageAnalyzer? Analyzer { get; }

    public LlmEnricher? Captions { get; }

    public void Dispose()
    {
        _analyzer.Dispose();
        _captions.Dispose();
    }

    private static Dictionary<string, string> FileNames(Settings settings) => settings.ModelPaths.ToDictionary(
        p => p.Key == "face" ? "face-detection" : p.Key, p => p.Value);
}
