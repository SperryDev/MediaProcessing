using System.Runtime.InteropServices;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using Microsoft.Data.Sqlite;

namespace MediaProcessing.Core.Services.Storage;

/// <summary>
/// The state kept beside one destination: run progress, the move journal and the fingerprints of library files.
/// Holding an instance holds the destination lock.
/// </summary>
public sealed class LibraryStore : IDisposable
{
    public const string FolderName = ".mediaprocessing";

    private const string Schema = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE IF NOT EXISTS files (source TEXT PRIMARY KEY, size INTEGER NOT NULL, modified INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS steps (source TEXT NOT NULL, step TEXT NOT NULL, PRIMARY KEY (source, step));
        CREATE TABLE IF NOT EXISTS moves (source TEXT NOT NULL, target TEXT NOT NULL, PRIMARY KEY (source, target));
        CREATE TABLE IF NOT EXISTS library (path TEXT PRIMARY KEY, contentHash TEXT NOT NULL, perceptualHash INTEGER, histogram BLOB);
        CREATE INDEX IF NOT EXISTS libraryByContent ON library (contentHash);
        CREATE TABLE IF NOT EXISTS runs (id INTEGER PRIMARY KEY AUTOINCREMENT, optionsHash TEXT NOT NULL, status TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS jobs (id INTEGER PRIMARY KEY AUTOINCREMENT, payload TEXT NOT NULL, state TEXT NOT NULL);
        """;

    private readonly string _destination;
    private readonly FileStream _lock;
    private readonly SqliteConnection _connection;

    private LibraryStore(string destination, FileStream lockFile, SqliteConnection connection)
    {
        _destination = destination;
        _lock = lockFile;
        _connection = connection;
    }

    public static LibraryStore Open(string destination)
    {
        var root = Path.GetFullPath(destination);
        var folder = Directory.CreateDirectory(Path.Combine(root, FolderName)).FullName;
        FileStream lockFile;
        try
        {
            lockFile = new FileStream(Path.Combine(folder, "lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        }
        catch (IOException ex)
        {
            throw new DestinationLockedException(root, ex);
        }

        // Pooling is off so that disposing releases the database file.
        var connection = new SqliteConnection(new SqliteConnectionStringBuilder
        {
            DataSource = Path.Combine(folder, "library.db"),
            Pooling = false,
        }.ToString());
        var store = new LibraryStore(root, lockFile, connection);
        try
        {
            connection.Open();
            store.Execute(Schema);
            return store;
        }
        catch
        {
            store.Dispose();
            throw;
        }
    }

    public void Dispose()
    {
        _connection.Dispose();
        _lock.Dispose();
    }

    public void InTransaction(Action work)
    {
        ArgumentNullException.ThrowIfNull(work);
        Execute("BEGIN");
        try
        {
            work();
            Execute("COMMIT");
        }
        catch
        {
            Execute("ROLLBACK");
            throw;
        }
    }

    /// <summary>Registers a source file. A changed size or time forgets its finished steps.</summary>
    public void Track(string source, long size, DateTime modifiedUtc)
    {
        Execute(
            "DELETE FROM steps WHERE source = $s AND EXISTS "
            + "(SELECT 1 FROM files WHERE source = $s AND (size <> $size OR modified <> $modified))",
            ("$s", source), ("$size", size), ("$modified", modifiedUtc.Ticks));
        Execute(
            "INSERT OR REPLACE INTO files VALUES ($s, $size, $modified)",
            ("$s", source), ("$size", size), ("$modified", modifiedUtc.Ticks));
    }

    /// <summary>
    /// Starts a run record, or resumes the unfinished run with the same options. An unfinished run with other
    /// options blocks the start unless <paramref name="force"/> is set; forcing marks that run as replaced.
    /// </summary>
    public RunRecord BeginRun(string optionsHash, bool force)
    {
        var open = Runs().LastOrDefault(r => r.Status == "running");
        if (open is not null && open.OptionsHash == optionsHash)
        {
            return open;
        }

        if (open is not null)
        {
            if (!force)
            {
                throw new FatalRunException(
                    "An interrupted run with other options is still open in this folder. Run again with the same "
                    + "options to resume it, or add --force to replace it.");
            }

            Execute("UPDATE runs SET status = 'replaced' WHERE id = $id", ("$id", open.Id));
        }

        Execute("INSERT INTO runs (optionsHash, status) VALUES ($hash, 'running')", ("$hash", optionsHash));
        var id = (long)Scalar("SELECT last_insert_rowid()")!;
        return new RunRecord(id, optionsHash, "running");
    }

    /// <summary>Adds a job in the queued state and returns its id. Jobs are kept in order of their ids.</summary>
    public long EnqueueJob(string payload)
    {
        Execute("INSERT INTO jobs (payload, state) VALUES ($payload, 'queued')", ("$payload", payload));
        return (long)Scalar("SELECT last_insert_rowid()")!;
    }

    public void SetJobState(long id, string state) =>
        Execute("UPDATE jobs SET state = $state WHERE id = $id", ("$state", state), ("$id", id));

    /// <summary>A job left running by a stopped host goes back to queued, so it runs again once.</summary>
    public void ResetRunningJobs() => Execute("UPDATE jobs SET state = 'queued' WHERE state = 'running'");

    /// <summary>The source paths the library has tracked, for comparing with what is in a source folder.</summary>
    public IReadOnlySet<string> TrackedSources()
    {
        var sources = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        using var command = Command("SELECT source FROM files");
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            sources.Add(reader.GetString(0));
        }

        return sources;
    }

    public IReadOnlyList<JobRecord> Jobs()
    {
        var jobs = new List<JobRecord>();
        using var command = Command("SELECT id, payload, state FROM jobs ORDER BY id");
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            jobs.Add(new JobRecord(reader.GetInt64(0), reader.GetString(1), reader.GetString(2)));
        }

        return jobs;
    }

    public void FinishRun(long id) => Execute("UPDATE runs SET status = 'done' WHERE id = $id", ("$id", id));

    public IReadOnlyList<RunRecord> Runs()
    {
        var runs = new List<RunRecord>();
        using var command = Command("SELECT id, optionsHash, status FROM runs ORDER BY id");
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            runs.Add(new RunRecord(reader.GetInt64(0), reader.GetString(1), reader.GetString(2)));
        }

        return runs;
    }

    public void CompleteStep(string source, string step) =>
        Execute("INSERT OR IGNORE INTO steps VALUES ($s, $step)", ("$s", source), ("$step", step));

    public bool IsStepDone(string source, string step) =>
        Scalar("SELECT 1 FROM steps WHERE source = $s AND step = $step", ("$s", source), ("$step", step)) is not null;

    /// <summary>Moves a file, journaled so that <see cref="RecoverMoves"/> can finish it after a crash.</summary>
    public void Move(string from, string to)
    {
        if (File.Exists(to))
        {
            throw new IOException($"'{to}' already exists.");
        }

        PlanMove(from, to);
        Complete(from, to);
    }

    public void PlanMove(string from, string to) =>
        Execute("INSERT OR IGNORE INTO moves VALUES ($from, $to)", ("$from", from), ("$to", to));

    /// <summary>The moves planned but not finished, which a crash left. Reads only: no file or row is changed.</summary>
    public IReadOnlyList<PlannedMove> InterruptedMoves()
    {
        var planned = new List<PlannedMove>();
        using var command = Command("SELECT source, target FROM moves");
        using var reader = command.ExecuteReader();
        while (reader.Read())
        {
            planned.Add(new PlannedMove(reader.GetString(0), reader.GetString(1)));
        }

        return planned;
    }

    /// <summary>
    /// The interrupted moves whose target already exists, keyed by the target's content hash. Each target is read once.
    /// A file that arrived before a crash is adopted by <see cref="AdoptPendingMove"/> instead of being delivered again.
    /// </summary>
    public Dictionary<string, PlannedMove> PendingByContent()
    {
        var hasher = new FileHashFingerprinter();
        var byHash = new Dictionary<string, PlannedMove>(StringComparer.Ordinal);
        foreach (var move in InterruptedMoves().Where(m => File.Exists(m.To)))
        {
            byHash.TryAdd(hasher.Fingerprint(move.To).ContentHash, move);
        }

        return byHash;
    }

    /// <summary>Records a file that arrived before a crash, and finishes its planned move.</summary>
    public void AdoptPendingMove(PlannedMove move, string relativePath, Fingerprint fingerprint)
    {
        Add(relativePath, fingerprint);
        Forget(move.From, move.To);
    }

    /// <summary>Finishes a move planned with <see cref="PlanMove"/>, once the file is in place and recorded.</summary>
    public void FinishMove(string from, string to) => Forget(from, to);

    /// <summary>Records every file already in the destination. Files are only read.</summary>
    public int Rescan(IFileFingerprinter fingerprinter, CancellationToken cancellation = default)
    {
        ArgumentNullException.ThrowIfNull(fingerprinter);
        var count = 0;
        InTransaction(() =>
        {
            Execute("DELETE FROM library");
            foreach (var file in Directory.EnumerateFiles(_destination, "*", SearchOption.AllDirectories))
            {
                var relative = Path.GetRelativePath(_destination, file).Replace('\\', '/');
                if (relative.StartsWith(FolderName + "/", StringComparison.Ordinal))
                {
                    continue;
                }

                Add(relative, fingerprinter.Fingerprint(file, cancellation));
                count++;
            }
        });
        return count;
    }

    public void Add(string relativePath, Fingerprint fingerprint)
    {
        ArgumentNullException.ThrowIfNull(fingerprint);
        Execute(
            "INSERT OR REPLACE INTO library VALUES ($path, $hash, $perceptual, $histogram)",
            ("$path", relativePath),
            ("$hash", fingerprint.ContentHash),
            ("$perceptual", fingerprint.PerceptualHash is { } p ? unchecked((long)p) : DBNull.Value),
            ("$histogram", fingerprint.Histogram is { } h ? MemoryMarshal.AsBytes(h.AsSpan()).ToArray() : DBNull.Value));
    }

    public void Remove(string relativePath) =>
        Execute("DELETE FROM library WHERE path = $path", ("$path", relativePath));

    public IReadOnlyList<(string Path, Fingerprint Fingerprint)> Entries()
    {
        var paths = new List<string>();
        using (var command = Command("SELECT path FROM library ORDER BY path"))
        using (var reader = command.ExecuteReader())
        {
            while (reader.Read())
            {
                paths.Add(reader.GetString(0));
            }
        }

        return [.. paths.Select(p => (p, GetFingerprint(p)!))];
    }

    /// <summary>Names are compared without case, as the file system does.</summary>
    public bool IsNameReserved(string relativePath) =>
        Scalar("SELECT 1 FROM library WHERE path = $path COLLATE NOCASE", ("$path", relativePath)) is not null;

    public string? FindByContentHash(string contentHash) =>
        Scalar("SELECT path FROM library WHERE contentHash = $hash ORDER BY path LIMIT 1", ("$hash", contentHash)) as string;

    public Fingerprint? GetFingerprint(string relativePath)
    {
        using var command = Command(
            "SELECT contentHash, perceptualHash, histogram FROM library WHERE path = $path", ("$path", relativePath));
        using var reader = command.ExecuteReader();
        if (!reader.Read())
        {
            return null;
        }

        return new Fingerprint(
            reader.GetString(0),
            reader.IsDBNull(1) ? null : unchecked((ulong)reader.GetInt64(1)),
            reader.IsDBNull(2) ? null : MemoryMarshal.Cast<byte, float>((byte[])reader.GetValue(2)).ToArray());
    }

    private void Complete(string from, string to)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(to))!);
        File.Move(from, to, overwrite: false);
        Forget(from, to);
    }

    private void Forget(string from, string to) =>
        Execute("DELETE FROM moves WHERE source = $from AND target = $to", ("$from", from), ("$to", to));

    private SqliteCommand Command(string sql, params (string Name, object Value)[] parameters)
    {
        var command = _connection.CreateCommand();
#pragma warning disable CA2100 // Every statement is a constant in this class; values are parameters.
        command.CommandText = sql;
#pragma warning restore CA2100
        foreach (var (name, value) in parameters)
        {
            command.Parameters.AddWithValue(name, value);
        }

        return command;
    }

    private void Execute(string sql, params (string Name, object Value)[] parameters)
    {
        using var command = Command(sql, parameters);
        command.ExecuteNonQuery();
    }

    private object? Scalar(string sql, params (string Name, object Value)[] parameters)
    {
        using var command = Command(sql, parameters);
        return command.ExecuteScalar();
    }
}
