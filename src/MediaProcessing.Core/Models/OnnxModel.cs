using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace MediaProcessing.Core.Models;

public sealed record Tensor(float[] Data, int[] Shape);

/// <summary>A model with one image input. Runs on the GPU through DirectML when asked, else on the CPU.</summary>
public interface IModel : IDisposable
{
    IReadOnlyList<Tensor> Run(float[] data, int[] shape);
}

public sealed class OnnxModel : IModel
{
    private readonly InferenceSession _session;

    private OnnxModel(InferenceSession session, bool usesGpu)
    {
        _session = session;
        UsesGpu = usesGpu;
    }

    public bool UsesGpu { get; }

    /// <param name="gpu">Attaches the GPU to the options; throws when there is none.</param>
    public static OnnxModel Load(string path, Action<SessionOptions>? gpu, Action<string> warn)
    {
        ArgumentNullException.ThrowIfNull(warn);
        if (gpu is not null)
        {
            try
            {
                using var options = new SessionOptions();
                // DirectML requires both.
                options.EnableMemoryPattern = false;
                options.ExecutionMode = ExecutionMode.ORT_SEQUENTIAL;
                gpu(options);
                return new OnnxModel(new InferenceSession(path, options), usesGpu: true);
            }
            catch (Exception ex) when (ex is OnnxRuntimeException or DllNotFoundException or EntryPointNotFoundException or InvalidOperationException)
            {
                warn($"The GPU cannot be used ({ex.Message}); '{System.IO.Path.GetFileName(path)}' runs on the CPU.");
            }
        }

        try
        {
            return new OnnxModel(new InferenceSession(path), usesGpu: false);
        }
        catch (OnnxRuntimeException ex)
        {
            throw new ModelUnavailableException($"'{path}' cannot be loaded: {ex.Message}", ex);
        }
    }

    public static Action<SessionOptions> DirectMl { get; } = options => options.AppendExecutionProvider_DML();

    public IReadOnlyList<Tensor> Run(float[] data, int[] shape)
    {
        var input = NamedOnnxValue.CreateFromTensor(_session.InputMetadata.Keys.First(), new DenseTensor<float>(data, shape));
        lock (_session)
        {
            using var results = _session.Run([input]);
            return [.. results.Select(r =>
            {
                var tensor = r.AsTensor<float>();
                return new Tensor([.. tensor], tensor.Dimensions.ToArray());
            })];
        }
    }

    public void Dispose() => _session.Dispose();
}
