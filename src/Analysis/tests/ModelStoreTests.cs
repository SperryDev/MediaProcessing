using System.Net;
using System.Security.Cryptography;
using MediaProcessing.Analysis;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Tests;

public sealed class ModelStoreTests : IDisposable
{
    private static readonly byte[] Bytes = [1, 2, 3, 4, 5];
    private readonly TempFolder _temp = new();
    private readonly List<long?> _ranges = [];

    public void Dispose() => _temp.Dispose();

    private sealed class Reply(Func<HttpRequestMessage, HttpResponseMessage> answer) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(answer(request));
    }

    private ModelStore Store(HttpStatusCode status = HttpStatusCode.OK, byte[]? body = null, bool offline = false,
        Dictionary<string, string>? custom = null) =>
        new(
            [new ModelEntry("m", "m.onnx", new Uri("https://example.test/m.onnx"), Convert.ToHexStringLower(SHA256.HashData(Bytes)), "MIT")],
            _temp.Path, custom ?? [],
            offline ? null : new HttpClient(new Reply(r =>
            {
                _ranges.Add(r.Headers.Range?.Ranges.Single().From);
                return new HttpResponseMessage(status) { Content = new ByteArrayContent(body ?? Bytes) };
            })));

    private sealed class Silent : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            await Task.Delay(Timeout.Infinite, cancellationToken);
            return new HttpResponseMessage();
        }
    }

    [Fact]
    public async Task A_download_that_never_answers_is_given_up()
    {
        var store = new ModelStore(
            [new ModelEntry("m", "m.onnx", new Uri("https://example.test/m.onnx"), "00", "MIT")],
            _temp.Path, new Dictionary<string, string>(), new HttpClient(new Silent()), TimeSpan.FromMilliseconds(100));

        await Assert.ThrowsAsync<ModelUnavailableException>(() => Resolve(store));
    }

    [Fact]
    public void Each_model_has_its_own_wait_limit()
    {
        Assert.Equal(TimeSpan.FromSeconds(300), ModelStore.TimeLimitFor("nsfw"));
        Assert.Equal(TimeSpan.FromSeconds(300), ModelStore.TimeLimitFor("art"));
        Assert.Equal(TimeSpan.FromSeconds(300), ModelStore.TimeLimitFor("scene"));
        Assert.Equal(TimeSpan.FromSeconds(300), ModelStore.TimeLimitFor("outfit"));
        Assert.Equal(TimeSpan.FromSeconds(300), ModelStore.TimeLimitFor("face"));
        Assert.Equal(TimeSpan.FromSeconds(600), ModelStore.TimeLimitFor("onnxRuntime"));
        Assert.Equal(TimeSpan.FromSeconds(1800), ModelStore.TimeLimitFor("llm"));
    }

    private ModelStore Built(Dictionary<string, string>? custom = null) => new([], _temp.Path, custom ?? [], null);

    [Fact]
    public async Task A_built_model_is_used_from_the_model_folder()
    {
        var built = _temp.File("places365-resnet50.onnx", "x");

        Assert.Equal(built, await Built().ResolveAsync("scene", CancellationToken.None));
        Assert.True(Built().IsBuilt("scene"));
    }

    [Fact]
    public async Task A_model_that_is_not_built_yet_says_to_run_install()
    {
        var store = Built();

        Assert.False(store.IsBuilt("scene"));
        var error = await Assert.ThrowsAsync<ModelUnavailableException>(() => store.ResolveAsync("scene", CancellationToken.None));
        Assert.Contains("install", error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task A_path_set_by_the_user_wins_over_a_built_model()
    {
        _temp.File("places365-resnet50.onnx", "x");
        var own = _temp.File("own.onnx", "y");

        Assert.Equal(own, await Built(new() { ["scene"] = own }).ResolveAsync("scene", CancellationToken.None));
    }

    [Fact]
    public void No_model_is_embedded_in_the_assembly()
    {
        var names = typeof(ModelManifest).Assembly.GetManifestResourceNames();

        Assert.DoesNotContain(names, name => name.EndsWith(".onnx", StringComparison.Ordinal));
    }

    private static Task<string> Resolve(ModelStore store) => store.ResolveAsync("m", CancellationToken.None);

    [Fact]
    public async Task A_model_is_downloaded_once_and_then_used_offline()
    {
        var path = await Resolve(Store());

        Assert.Equal(Bytes, File.ReadAllBytes(path));
        Assert.Equal(path, await Resolve(Store(offline: true)));
    }

    [Theory]
    [InlineData(HttpStatusCode.OK, new byte[] { 9 })]
    [InlineData(HttpStatusCode.NotFound, new byte[] { 9 })]
    public async Task A_wrong_hash_or_failed_download_leaves_no_model(HttpStatusCode status, byte[] body)
    {
        await Assert.ThrowsAsync<ModelUnavailableException>(() => Resolve(Store(status, body)));
        Assert.False(File.Exists(Path.Combine(_temp.Path, "m.onnx")));
    }

    [Fact]
    public async Task A_download_that_does_not_match_its_hash_is_deleted_and_reported()
    {
        var error = await Assert.ThrowsAsync<ModelUnavailableException>(() => Resolve(Store(body: new byte[] { 9 })));

        Assert.Contains("does not match its hash", error.Message, StringComparison.Ordinal);
        Assert.False(File.Exists(Path.Combine(_temp.Path, "m.onnx.part")));
    }

    [Fact]
    public async Task An_interrupted_download_continues()
    {
        _temp.File("m.onnx.part", "\u0001\u0002");

        var path = await Resolve(Store(HttpStatusCode.PartialContent, [3, 4, 5]));

        Assert.Equal([2], _ranges);
        Assert.Equal(Bytes, File.ReadAllBytes(path));
    }

    [Fact]
    public async Task Offline_and_custom_paths()
    {
        await Assert.ThrowsAsync<ModelUnavailableException>(() => Resolve(Store(offline: true)));
        var mine = _temp.File("mine.onnx", "x");

        Assert.Equal(mine, await Resolve(Store(offline: true, custom: new() { ["m"] = mine })));
        await Assert.ThrowsAsync<ModelUnavailableException>(() => Resolve(Store(custom: new() { ["m"] = mine + "x" })));
    }

    // A model that returns its input, written by hand so that no download is needed.
    internal static byte[] IdentityModel()
    {
        static byte[] Field(int number, byte[] value) => [(byte)((number << 3) | 2), (byte)value.Length, .. value];
        static byte[] Number(int field, byte value) => [(byte)(field << 3), value];
        static byte[] Text(int number, string value) => Field(number, System.Text.Encoding.ASCII.GetBytes(value));
        static byte[] Value(string name) => [.. Text(1, name),
            .. Field(2, Field(1, [.. Number(1, 1), .. Field(2, [.. Field(1, Number(1, 1)), .. Field(1, Number(1, 3))])]))];
        var node = (byte[])[.. Text(1, "x"), .. Text(2, "y"), .. Text(4, "Identity")];
        var graph = (byte[])[.. Field(1, node), .. Text(2, "g"), .. Field(11, Value("x")), .. Field(12, Value("y"))];
        return [.. Number(1, 8), .. Field(7, graph), .. Field(8, Number(2, 13))];
    }

    [Fact]
    public void A_small_model_runs_on_the_cpu_when_there_is_no_gpu()
    {
        var path = Path.Combine(_temp.Path, "identity.onnx");
        File.WriteAllBytes(path, IdentityModel());
        var warnings = new List<string>();

        using var model = OnnxModel.Load(path, _ => throw new DllNotFoundException("no gpu"), warnings.Add);

        Assert.False(model.UsesGpu);
        Assert.Contains("CPU", Assert.Single(warnings), StringComparison.Ordinal);
        Assert.Equal([1f, 2f, 3f], Assert.Single(model.Run([1, 2, 3], [1, 3])).Data);
    }
}
