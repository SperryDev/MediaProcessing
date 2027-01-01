using System.Security.Cryptography;
using System.Text;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>Identifies a run by the options that change what it writes. Perf, dry run and force do not.</summary>
internal static class RunIdentity
{
    public static string Of(RunOptions options)
    {
        var text = $"{Path.GetFullPath(options.Source)}\u001f{Path.GetFullPath(options.Destination)}\u001f"
            + $"{options.Pipeline}\u001f{options.Step}\u001f{options.GalleryName}\u001f{options.GalleryPath}\u001f"
            + $"{options.Originals}";
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));
    }
}
