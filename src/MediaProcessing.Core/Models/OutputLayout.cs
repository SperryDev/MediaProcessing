namespace MediaProcessing.Core.Models;

/// <summary>
/// How delivered files are arranged and which sidecars they get. ByMode keeps the source's folders.
/// </summary>
public enum OutputLayout { PhotoPrism, Flat, Lightroom, GooglePhotos, MicrosoftPhotos, ByMode, None }
