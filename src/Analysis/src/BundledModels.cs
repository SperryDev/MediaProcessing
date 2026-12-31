namespace MediaProcessing.Analysis;

/// <summary>The models built into this assembly. The build adds them; a local build may have none.</summary>
public static class BundledModels
{
    public static bool Has(string name) =>
        typeof(BundledModels).Assembly.GetManifestResourceInfo(name + ".onnx") is not null;

    public static Stream? Open(string name) => typeof(BundledModels).Assembly.GetManifestResourceStream(name + ".onnx");
}
