namespace MediaProcessing.Core.Services.Metadata;

/// <summary>Changes queued for one file, written once at the end of a run.</summary>
public sealed class PendingMetadata
{
    private readonly Dictionary<string, string> _values = new(StringComparer.Ordinal);
    private readonly List<string> _keywords = [];
    private readonly List<string> _people = [];
    private readonly List<string> _subjects = [];

    public IReadOnlyDictionary<string, string> Values => _values;
    public IReadOnlyList<string> Keywords => _keywords;
    public IReadOnlyList<string> PeopleInImage => _people;
    public IReadOnlyList<string> HierarchicalSubjects => _subjects;

    public void Set(string field, string value)
    {
        if (!MetadataFields.Approved.Contains(field))
        {
            throw new ArgumentException($"'{field}' is not an approved metadata field.", nameof(field));
        }

        _values[field] = value;
    }

    public void AddKeyword(string keyword) => Append(_keywords, keyword);
    public void AddPerson(string person) => Append(_people, person);
    public void AddHierarchicalSubject(string subject) => Append(_subjects, subject);

    private static void Append(List<string> list, string value)
    {
        if (!string.IsNullOrWhiteSpace(value) && !list.Contains(value))
        {
            list.Add(value);
        }
    }
}
