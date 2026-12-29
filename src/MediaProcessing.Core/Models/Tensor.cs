using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace MediaProcessing.Core.Models;

public sealed record Tensor(float[] Data, int[] Shape);
