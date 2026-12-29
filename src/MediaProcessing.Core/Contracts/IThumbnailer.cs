namespace MediaProcessing.Core.Contracts;

/// <summary>Embeds a small preview in a staged file.</summary>
public interface IThumbnailer
{
    Task<bool> EmbedAsync(string path, CancellationToken cancellation);
}
