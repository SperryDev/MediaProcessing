using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using MediaProcessing.Core.Exports;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Models;

public sealed record EnrichInput(MediaTags Tags, string FileName, bool IsVideo, Place? Place, CaptureDate? Date);
