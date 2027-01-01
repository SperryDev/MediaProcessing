using System.Runtime.InteropServices;

namespace MediaProcessing.Core.Models;

public sealed class DestinationLockedException(string destination, Exception inner)
    : IOException($"Another run is using '{destination}'.", inner);
