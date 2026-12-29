using System.Runtime.InteropServices;
using Microsoft.Data.Sqlite;

namespace MediaProcessing.Core.Models;

public sealed class DestinationLockedException(string destination, Exception inner)
    : IOException($"Another run is using '{destination}'.", inner);
