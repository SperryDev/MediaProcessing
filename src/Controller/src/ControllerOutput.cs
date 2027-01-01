using MediaProcessing.Core.Models;

namespace MediaProcessing.Controller;

/// <summary>Where the controller sends what it reports. A view supplies these; the controller never writes to a console.</summary>
public sealed record ControllerOutput(
    Action<string> Line,
    Action<string> ErrorLine,
    Func<IReadOnlyList<string>, OriginalsPolicy, bool?>? AskAboutZips = null);
