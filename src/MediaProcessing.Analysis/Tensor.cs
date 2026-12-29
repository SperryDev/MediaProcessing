using Microsoft.ML.OnnxRuntime;
using Microsoft.ML.OnnxRuntime.Tensors;

namespace MediaProcessing.Analysis;

public sealed record Tensor(float[] Data, int[] Shape);
