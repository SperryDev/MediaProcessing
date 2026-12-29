using System.Text;
using LLama;
using LLama.Common;
using LLama.Native;
using LLama.Sampling;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Analysis;

/// <summary>A GGUF chat model run by llama.cpp, on the GPU through Vulkan when it can.</summary>
public sealed class LlamaModel : ILanguageModel
{
    private readonly LLamaWeights _weights;
    private readonly StatelessExecutor _executor;

    private LlamaModel(LLamaWeights weights, ModelParams parameters)
    {
        _weights = weights;
        _executor = new StatelessExecutor(weights, parameters);
    }

    public static LlamaModel Load(string path, int gpuLayers = 99)
    {
        // llama.cpp otherwise writes hundreds of its own lines to the console.
        NativeLogConfig.llama_log_set(static (_, _) => { });
        var parameters = new ModelParams(path) { ContextSize = 2048, GpuLayerCount = gpuLayers };
        try
        {
            return new LlamaModel(LLamaWeights.LoadFromFile(parameters), parameters);
        }
        catch (Exception ex) when (ex is LLama.Exceptions.LoadWeightsFailedException or TypeInitializationException or DllNotFoundException)
        {
            // Too little video memory is the usual reason, so the processor is tried before giving up.
            return gpuLayers > 0 ? Load(path, 0) : throw new ModelUnavailableException($"'{path}' cannot be loaded: {ex.Message}", ex);
        }
    }

    public async Task<string> CompleteAsync(string prompt, CancellationToken cancellation)
    {
        var settings = new InferenceParams
        {
            MaxTokens = 120,
            AntiPrompts = ["<|end|>", "<|user|>"],
            SamplingPipeline = new DefaultSamplingPipeline { Temperature = 0.1f },
        };
        var answer = new StringBuilder();
        // Phi-3.5's chat form.
        await foreach (var piece in _executor.InferAsync($"<|user|>\n{prompt}<|end|>\n<|assistant|>\n", settings, cancellation)
            .ConfigureAwait(false))
        {
            answer.Append(piece);
        }

        return answer.ToString();
    }

    public void Dispose() => _weights.Dispose();
}
