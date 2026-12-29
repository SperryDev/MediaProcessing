using System.Diagnostics;
using System.Text.Json;
using MediaProcessing.Core.Metadata;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Analysis;

public interface ILanguageModel : IDisposable
{
    Task<string> CompleteAsync(string prompt, CancellationToken cancellation);
}

public sealed record LlmLimits(double MinimumConfidence, TimeSpan PerFile, TimeSpan PerRun)
{
    public static LlmLimits Default { get; } = new(0.7, TimeSpan.FromMinutes(2), TimeSpan.FromMinutes(30));
}

/// <summary>
/// Writes a caption from facts already known about a file: date, place, scene and people. The model sees no
/// pixels. A file with a caption, or with fewer than two facts besides its date, is left alone. When the answer
/// is unusable nothing is written.
/// </summary>
public sealed class LlmEnricher(
    Func<CancellationToken, Task<ILanguageModel>> load, Action<string> warn, LlmLimits limits) : IDisposable
{
    private readonly Stopwatch _spent = new();
    private ILanguageModel? _model;
    private bool _stopped;

    public async Task EnrichAsync(MediaTags tags, PendingMetadata pending, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(pending);
        if (_stopped || tags.Find("Description") is not null || tags.Find("Caption-Abstract") is not null
            || pending.Values.ContainsKey("XMP:Description"))
        {
            return;
        }

        var facts = Facts(tags, pending);
        if (facts.Count < 2)
        {
            return;
        }

        if (_spent.Elapsed >= limits.PerRun)
        {
            Stop("The time budget for captions is used up; the remaining files get none.");
            return;
        }

        if (_model is null)
        {
            try
            {
                _model = await load(cancellation).ConfigureAwait(false);
            }
            catch (ModelUnavailableException ex)
            {
                Stop($"Captions are skipped. {ex.Message}");
                return;
            }
        }

        var date = tags.Find("DateTimeOriginal");
        var prompt = "Write one short factual photo caption using only these facts. Do not invent anything.\n"
            + (date is null ? "" : $"Taken: {date}\n") + string.Join("\n", facts)
            + "\nAnswer with JSON only: {\"caption\": \"...\", \"confidence\": number from 0 to 1}";
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        limit.CancelAfter(limits.PerFile);
        _spent.Start();
        try
        {
            var answer = await _model.CompleteAsync(prompt, limit.Token).WaitAsync(limit.Token).ConfigureAwait(false);
            if (Read(answer) is not { } result)
            {
                warn("The caption model gave an unreadable answer; nothing was written.");
            }
            else if (result.Confidence < limits.MinimumConfidence)
            {
                warn("The caption model was unsure; nothing was written.");
            }
            else
            {
                pending.Set("XMP:Description", result.Caption);
                pending.Set("IPTC:Caption-Abstract", result.Caption);
                pending.AddKeyword("pipeline:ai-captioned");
            }
        }
        catch (OperationCanceledException) when (!cancellation.IsCancellationRequested)
        {
            // A model that overran may still be busy, so it is not asked again.
            Stop("The caption model took too long; no more captions are written in this run.");
        }
        finally
        {
            _spent.Stop();
        }
    }

    public void Dispose()
    {
        if (!_stopped)
        {
            _model?.Dispose();
        }
    }

    private void Stop(string why)
    {
        _stopped = true;
        warn(why);
    }

    private static List<string> Facts(MediaTags tags, PendingMetadata pending)
    {
        var facts = new List<string>();
        foreach (var (field, name) in new[] { ("IPTC:City", "City"), ("IPTC:Country-PrimaryLocationName", "Country") })
        {
            if ((pending.Values.GetValueOrDefault(field) ?? tags.Find(name)) is { } value)
            {
                facts.Add($"{name}: {value}");
            }
        }

        facts.AddRange(pending.Keywords.Where(k => k.StartsWith("scene:", StringComparison.Ordinal))
            .Select(k => "Scene: " + k["scene:".Length..]));
        if (tags.Find("PersonInImage") is { } people)
        {
            facts.Add("People: " + people);
        }

        return facts;
    }

    private static (string Caption, double Confidence)? Read(string answer)
    {
        var (start, end) = (answer.IndexOf('{', StringComparison.Ordinal), answer.IndexOf('}', StringComparison.Ordinal));
        if (start < 0 || end < start)
        {
            return null;
        }

        try
        {
            using var json = JsonDocument.Parse(answer[start..(end + 1)]);
            return json.RootElement.TryGetProperty("caption", out var caption) && caption.ValueKind == JsonValueKind.String
                && caption.GetString()!.Trim() is { Length: > 0 and <= 300 } text
                && json.RootElement.TryGetProperty("confidence", out var confidence)
                && confidence.ValueKind == JsonValueKind.Number
                ? (text, confidence.GetDouble())
                : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
