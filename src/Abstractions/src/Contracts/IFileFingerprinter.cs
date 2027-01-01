using System.Security.Cryptography;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Contracts;

public interface IFileFingerprinter
{
    Fingerprint Fingerprint(string path, CancellationToken cancellation);
}
