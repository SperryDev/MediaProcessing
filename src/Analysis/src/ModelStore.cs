using System.Net;
using System.Security.Cryptography;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Analysis;

/// <summary>
/// Finds a model: a path the user set, else a model built into the model folder by the install, else a verified copy
/// in the model folder, else a download. A downloaded file gets its final name only after its hash matches; an
/// interrupted download continues where it stopped.
/// </summary>
public sealed class ModelStore(
    IReadOnlyList<ModelEntry> manifest, string folder, IReadOnlyDictionary<string, string> customPaths,
    HttpClient? http, TimeSpan? timeout = null)
{
    // Models the install builds from published weights (tools/New-ArtModel.ps1, tools/New-SceneModel.ps1).
    private static readonly Dictionary<string, string> BuiltFiles = new()
    {
        ["art"] = "art-classifier.onnx",
        ["scene"] = "places365-resnet50.onnx",
    };

    public static string? BuiltFileName(string name) => BuiltFiles.GetValueOrDefault(name);

    public bool IsBuilt(string name) => BuiltFileName(name) is { } file && File.Exists(Path.Combine(folder, file));

    // The language model is several gigabytes; the ONNX Runtime package is large; the others are small.
    public static TimeSpan TimeLimitFor(string name) => name switch
    {
        "llm" => TimeSpan.FromMinutes(30),
        "onnxRuntime" => TimeSpan.FromMinutes(10),
        _ => TimeSpan.FromMinutes(5),
    };

    private TimeSpan Limit(string name) => timeout ?? TimeLimitFor(name);

    public async Task<string> ResolveAsync(string name, CancellationToken cancellation)
    {
        if (customPaths.TryGetValue(name, out var custom))
        {
            return File.Exists(custom)
                ? custom
                : throw new ModelUnavailableException($"The path set for model '{name}' does not exist: {custom}");
        }

        if (BuiltFiles.TryGetValue(name, out var builtFile))
        {
            var built = Path.Combine(folder, builtFile);
            return File.Exists(built)
                ? built
                : throw new ModelUnavailableException($"Model '{name}' is not built yet. Run 'MediaProcessing.Cli install'.");
        }

        var entry = manifest.FirstOrDefault(e => e.Name == name)
            ?? throw new ModelUnavailableException($"Model '{name}' is not downloaded. Set its path under 'modelPaths'.");
        var target = Path.Combine(folder, entry.File);
        if (File.Exists(target))
        {
            if (await HashAsync(target, cancellation).ConfigureAwait(false) == entry.Sha256)
            {
                return target;
            }

            File.Delete(target);
        }

        if (http is null)
        {
            throw new ModelUnavailableException($"Model '{name}' is not on this computer and downloads are off.");
        }

        Directory.CreateDirectory(folder);
        var part = target + ".part";
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        limited.CancelAfter(Limit(name));
        try
        {
            await DownloadAsync(entry.Url, part, limited.Token).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException
            || (ex is OperationCanceledException && !cancellation.IsCancellationRequested))
        {
            throw new ModelUnavailableException($"Model '{name}' could not be downloaded: {ex.Message}", ex);
        }

        if (await HashAsync(part, cancellation).ConfigureAwait(false) != entry.Sha256)
        {
            File.Delete(part);
            throw new ModelUnavailableException($"The download of model '{name}' does not match its hash.");
        }

        File.Move(part, target, overwrite: true);
        return target;
    }

    private async Task DownloadAsync(Uri url, string part, CancellationToken cancellation)
    {
        var have = File.Exists(part) ? new FileInfo(part).Length : 0;
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        if (have > 0)
        {
            request.Headers.Range = new(have, null);
        }

        using var response = await http!.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellation)
            .ConfigureAwait(false);
        // The partial file already holds everything; the hash check decides.
        if (response.StatusCode == HttpStatusCode.RequestedRangeNotSatisfiable && have > 0)
        {
            return;
        }

        response.EnsureSuccessStatusCode();
        var output = new FileStream(part, response.StatusCode == HttpStatusCode.PartialContent ? FileMode.Append : FileMode.Create);
        await using (output.ConfigureAwait(false))
        {
            await response.Content.CopyToAsync(output, cancellation).ConfigureAwait(false);
        }
    }

    private static async Task<string> HashAsync(string path, CancellationToken cancellation)
    {
        var stream = File.OpenRead(path);
        await using (stream.ConfigureAwait(false))
        {
            return Convert.ToHexStringLower(await SHA256.HashDataAsync(stream, cancellation).ConfigureAwait(false));
        }
    }
}
