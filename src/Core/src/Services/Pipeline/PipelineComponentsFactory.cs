using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>Builds the component parts from the shared runner and ExifTool session.</summary>
public delegate IPipelineComponents PipelineComponentsFactory(
    Settings settings, IProcessRunner runner, ExifToolSession exiftool);
