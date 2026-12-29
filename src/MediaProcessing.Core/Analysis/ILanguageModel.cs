using System.Diagnostics;
using System.Text.Json;

namespace MediaProcessing.Core.Analysis;

public interface ILanguageModel : IDisposable
{
    Task<string> CompleteAsync(string prompt, CancellationToken cancellation);
}
