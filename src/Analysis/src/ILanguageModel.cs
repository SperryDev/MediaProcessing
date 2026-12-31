using System.Diagnostics;
using System.Text.Json;

namespace MediaProcessing.Analysis;

public interface ILanguageModel : IDisposable
{
    Task<string> CompleteAsync(string prompt, CancellationToken cancellation);
}
