using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace MediaProcessing.Core.Models;

/// <summary>A model with one image input. Runs on the GPU through DirectML when asked, else on the CPU.</summary>
public interface IModel : IDisposable
{
    IReadOnlyList<Tensor> Run(float[] data, int[] shape);
}
