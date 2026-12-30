using System.Numerics;

namespace MediaProcessing.Core.Services.Dedup;

public static class Hamming
{
    public static int Distance(ulong a, ulong b) => BitOperations.PopCount(a ^ b);
}
