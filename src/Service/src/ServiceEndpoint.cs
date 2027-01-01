using System.Security.Cryptography;
using System.Text;

namespace MediaProcessing.Service;

/// <summary>The pipe a destination's service listens on. One name per destination, so two destinations never share a pipe.</summary>
internal static class ServiceEndpoint
{
    public static string PipeName(string destination)
    {
        var full = Path.GetFullPath(destination).ToLowerInvariant();
        return "MediaProcessing-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(full)))[..16];
    }
}
