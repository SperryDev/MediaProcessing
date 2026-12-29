using System.Diagnostics;
using System.Globalization;
using System.Text;

namespace MediaProcessing.Core.Models;

public sealed record ExifToolReply(string Output, string Errors);
