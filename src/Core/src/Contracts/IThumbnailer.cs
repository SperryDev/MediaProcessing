namespace MediaProcessing.Core.Contracts;

/// <summary>Embeds a small preview in a staged file.</summary>
public interface IThumbnailer
{
    /// <returns>False when a file that takes a preview did not get one.</returns>
    Task<bool> EmbedAsync(string path, CancellationToken cancellation);
}
