using System.Net;
using System.Security.Cryptography;

namespace MediaProcessing.Core.Models;

public sealed class ModelUnavailableException(string message, Exception? inner = null) : Exception(message, inner);
