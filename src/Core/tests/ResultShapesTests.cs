using System.Text.Json.Nodes;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Output;

namespace MediaProcessing.Core.Tests;

public sealed class ResultShapesTests
{
    [Fact]
    public void RunSummary_serialises_to_the_golden_shape()
    {
        var summary = new RunSummary(2, 1, 0, 3, [new ErrorEntry("a.jpg", "convert", "boom")], ["x.jpg"]);

        AssertGolden(
            """
            {"schemaVersion":1,"delivered":2,"duplicates":1,"corrupt":0,"removed":3,
             "errors":[{"item":"a.jpg","step":"convert","message":"boom"}],"planned":["x.jpg"]}
            """,
            ResultShapes.RunSummaryJson(summary));
    }

    [Fact]
    public void DedupResult_serialises_to_the_golden_shape_and_keeps_only_the_failure_message()
    {
        var result = new DedupResult(
            ["k.jpg"],
            [new DuplicateMove("a.jpg", "b.jpg", "k.jpg") { Role = "near-duplicate" }],
            [new DuplicateFailure("c.jpg", new IOException("locked"))])
        {
            Related = [new RelatedFile("p.jpg", "o.jpg", "edit")],
        };

        AssertGolden(
            """
            {"schemaVersion":1,"kept":["k.jpg"],
             "moved":[{"from":"a.jpg","to":"b.jpg","duplicateOf":"k.jpg","role":"near-duplicate"}],
             "failed":[{"path":"c.jpg","error":"locked"}],
             "related":[{"path":"p.jpg","other":"o.jpg","role":"edit","group":null}]}
            """,
            ResultShapes.DedupResultJson(result));
    }

    private static void AssertGolden(string expected, JsonNode actual) =>
        Assert.True(JsonNode.DeepEquals(JsonNode.Parse(expected), actual), actual.ToJsonString());
}
