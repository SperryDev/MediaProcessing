using System.Text;

namespace MediaProcessing.Core.Services.Repair;

/// <summary>Names the type of a file from its first bytes. Unknown content gives null.</summary>
public static class ContentSniffer
{
    public static string? Extension(string path)
    {
        Span<byte> head = stackalloc byte[16];
        using var stream = File.OpenRead(path);
        head = head[..stream.ReadAtLeast(head, head.Length, throwOnEndOfStream: false)];

        if (head.StartsWith((ReadOnlySpan<byte>)[0xFF, 0xD8, 0xFF])) { return ".jpg"; }
        if (head.StartsWith((ReadOnlySpan<byte>)[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) { return ".png"; }
        if (head.Length >= 12 && head.StartsWith("RIFF"u8) && head[8..12].SequenceEqual("WEBP"u8)) { return ".webp"; }
        if (head.Length >= 12 && head.StartsWith("RIFF"u8) && head[8..12].SequenceEqual("AVI "u8)) { return ".avi"; }
        if (head.StartsWith("GIF8"u8)) { return ".gif"; }
        if (head.StartsWith("BM"u8)) { return ".bmp"; }
        if (head.StartsWith((ReadOnlySpan<byte>)[0x1A, 0x45, 0xDF, 0xA3])) { return ".mkv"; }
        if (head.StartsWith((ReadOnlySpan<byte>)[0xFF, 0x0A])) { return ".jxl"; }
        if (head.StartsWith((ReadOnlySpan<byte>)[0x00, 0x00, 0x00, 0x0C, 0x4A, 0x58, 0x4C, 0x20])) { return ".jxl"; }
        if (head.Length < 12 || !head[4..8].SequenceEqual("ftyp"u8)) { return null; }

        return Encoding.ASCII.GetString(head[8..12]) switch
        {
            "heic" or "heix" or "heim" or "heis" or "mif1" or "msf1" or "hevc" => ".heic",
            "avif" or "avis" => ".avif",
            "3gp4" or "3gp5" or "3gp6" or "3ge6" or "3gg6" => ".3gp",
            "qt  " => ".mov",
            "mp41" or "mp42" or "isom" or "iso2" or "avc1" or "M4V " => ".mp4",
            _ => null,
        };
    }
}
