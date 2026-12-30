using MediaProcessing.Analysis;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Enrich;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Tests;

public sealed class LlmTests
{
    private readonly List<string> _warnings = [];
    private readonly IntegrationFiles _files;

    public LlmTests(IntegrationFiles files) => _files = files;

    private sealed class Fake(Func<CancellationToken, Task<string>> answer) : ILanguageModel
    {
        public List<string> Prompts { get; } = [];

        public Task<string> CompleteAsync(string prompt, CancellationToken cancellation)
        {
            Prompts.Add(prompt);
            return answer(cancellation);
        }

        public void Dispose()
        {
        }
    }

    private static MediaTags Tags(params (string Name, string Value)[] tags) =>
        new(tags.ToDictionary(t => t.Name, t => t.Value));

    private static MediaTags Known => Tags(("City", "Exeter"), ("Country", "England"), ("DateTimeOriginal", "2021:06:15 10:00:00"));

    private async Task<PendingMetadata> Enrich(ILanguageModel? model, MediaTags? tags = null, TimeSpan? perFile = null)
    {
        using var enricher = new LlmEnricher(
            _ => model is null ? throw new ModelUnavailableException("No file.") : Task.FromResult(model),
            _warnings.Add, LlmLimits.Default with { PerFile = perFile ?? TimeSpan.FromSeconds(30) });
        var pending = new PendingMetadata();
        await enricher.EnrichAsync(tags ?? Known, pending, CancellationToken.None);
        return pending;
    }

    [Fact]
    public async Task A_sure_answer_becomes_the_caption()
    {
        var model = new Fake(_ => Task.FromResult("""Sure: {"caption": "A day in Exeter.", "confidence": 0.9}"""));

        var pending = await Enrich(model);

        Assert.Equal("A day in Exeter.", pending.Values["XMP:Description"]);
        Assert.Contains("pipeline:ai-captioned", pending.Keywords);
        Assert.Contains("City: Exeter", Assert.Single(model.Prompts), StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("A day in Exeter.")]
    [InlineData("""{"caption": "x"}""")]
    [InlineData("""{"caption": "", "confidence": 1}""")]
    [InlineData("""{"caption": "x", "confidence": 0.4}""")]
    public async Task An_unusable_answer_writes_nothing_and_warns(string answer)
    {
        var pending = await Enrich(new Fake(_ => Task.FromResult(answer)));

        Assert.Empty(pending.Values);
        Assert.Empty(pending.Keywords);
        Assert.Single(_warnings);
    }

    [Fact]
    public async Task A_sure_answer_is_also_written_as_the_IPTC_caption()
    {
        var pending = await Enrich(new Fake(_ => Task.FromResult("""{"caption": "A day in Exeter.", "confidence": 0.9}""")));

        Assert.Equal("A day in Exeter.", pending.Values["IPTC:Caption-Abstract"]);
    }

    [Theory]
    [InlineData("Caption-Abstract")]
    [InlineData("Description")]
    public async Task A_file_with_a_caption_already_is_not_sent(string field)
    {
        var model = new Fake(_ => Task.FromResult(""));

        await Enrich(model, Tags(("City", "Exeter"), ("Country", "England"), (field, "mine")));

        Assert.Empty(model.Prompts);
    }

    [Fact]
    public async Task A_file_with_a_caption_queued_in_this_run_is_not_sent()
    {
        var model = new Fake(_ => Task.FromResult(""));
        using var enricher = new LlmEnricher(_ => Task.FromResult<ILanguageModel>(model), _warnings.Add, LlmLimits.Default);
        var pending = new PendingMetadata();
        pending.Set("XMP:Description", "already");

        await enricher.EnrichAsync(Known, pending, CancellationToken.None);

        Assert.Empty(model.Prompts);
    }

    [Fact]
    public async Task A_slow_or_missing_model_writes_nothing_and_warns()
    {
        var slow = await Enrich(
            new Fake(async token => { await Task.Delay(Timeout.Infinite, token); return ""; }),
            perFile: TimeSpan.FromMilliseconds(50));
        var missing = await Enrich(null);

        Assert.Empty(slow.Values);
        Assert.Empty(missing.Values);
        Assert.Equal(2, _warnings.Count);
    }

    [Fact]
    public async Task Captioned_or_unknown_files_are_not_sent()
    {
        var model = new Fake(_ => Task.FromResult(""));

        await Enrich(model, Tags(("City", "Exeter"), ("Country", "England"), ("Description", "mine")));
        await Enrich(model, Tags(("DateTimeOriginal", "2021:06:15 10:00:00")));

        Assert.Empty(model.Prompts);
    }

    // Runs the real model when MEDIAPROCESSING_TEST_LLM names a GGUF file; CI has none.
    [Fact]
    [Trait("Category", "Integration")]
    public async Task The_real_model_answers_in_the_form_asked_for()
    {
        _files.RequireData();
        var path = IntegrationFiles.RequireFile("MEDIAPROCESSING_TEST_LLM");

        using var model = LlamaModel.Load(path);

        var pending = await Enrich(model, perFile: TimeSpan.FromMinutes(5));

        Assert.Equal([], _warnings);
        Assert.Contains("Exeter", pending.Values["XMP:Description"], StringComparison.Ordinal);
    }
}
