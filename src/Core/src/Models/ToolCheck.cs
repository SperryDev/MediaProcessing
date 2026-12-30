using System.Text.RegularExpressions;

namespace MediaProcessing.Core.Models;

public sealed record ToolCheck(string Name, ToolState State, string Found, string Needed);
