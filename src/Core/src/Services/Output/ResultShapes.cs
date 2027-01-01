using System.Text.Json.Nodes;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Output;

/// <summary>
/// The JSON shape of run and dedup results, for a service, MCP or the CLI. Names are explicit and do not follow the
/// record members, so renaming a member does not change the output. <see cref="SchemaVersion"/> changes with any
/// field change. An exception is written as its message only: exception objects do not serialise.
/// </summary>
public static class ResultShapes
{
    public const int SchemaVersion = 1;

    public static JsonObject RunSummaryJson(RunSummary summary) => new()
    {
        ["schemaVersion"] = SchemaVersion,
        ["delivered"] = summary.Delivered,
        ["duplicates"] = summary.Duplicates,
        ["corrupt"] = summary.Corrupt,
        ["removed"] = summary.Removed,
        ["errors"] = new JsonArray(summary.Errors.Select(e => (JsonNode)new JsonObject
        {
            ["item"] = e.Item,
            ["step"] = e.Step,
            ["message"] = e.Message,
        }).ToArray()),
        ["planned"] = new JsonArray(summary.Planned.Select(p => (JsonNode)p).ToArray()),
    };

    public static JsonObject DedupResultJson(DedupResult result) => new()
    {
        ["schemaVersion"] = SchemaVersion,
        ["kept"] = new JsonArray(result.Kept.Select(k => (JsonNode)k).ToArray()),
        ["moved"] = new JsonArray(result.Moved.Select(m => (JsonNode)new JsonObject
        {
            ["from"] = m.From,
            ["to"] = m.To,
            ["duplicateOf"] = m.DuplicateOf,
            ["role"] = m.Role,
        }).ToArray()),
        ["failed"] = new JsonArray(result.Failed.Select(f => (JsonNode)new JsonObject
        {
            ["path"] = f.Path,
            ["error"] = f.Error.Message,
        }).ToArray()),
        ["related"] = new JsonArray(result.Related.Select(r => (JsonNode)new JsonObject
        {
            ["path"] = r.Path,
            ["other"] = r.Other,
            ["role"] = r.Role,
            ["group"] = r.Group,
        }).ToArray()),
    };
}
