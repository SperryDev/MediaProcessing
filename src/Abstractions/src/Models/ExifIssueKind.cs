namespace MediaProcessing.Core.Models;

public enum ExifIssueKind
{
    Unparseable,
    DateDisagrees,
    OffsetDisagrees,
    Missing,
    OutOfRange,
    RefConflict,
    Incomplete,
}

