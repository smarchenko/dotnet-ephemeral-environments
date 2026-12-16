using System.Diagnostics;
using System.Text.RegularExpressions;

namespace EphemeralEnvs.MigrationCheck;

/// <summary>What the working tree changed compared with the merge base of a git ref and HEAD.</summary>
internal static partial class GitChanges
{
    /// <summary>
    /// Committed and uncommitted changes plus untracked files, so a run before the commit sees them too.
    /// In CI the working tree is clean and this is the pull request's diff.
    /// </summary>
    public static IReadOnlyList<ChangedFile> Since(string repositoryRoot, string mergeBase) =>
        Parse(
            Git(repositoryRoot, "diff", "--name-status", "--no-renames", mergeBase),
            Git(repositoryRoot, "ls-files", "--others", "--exclude-standard"));

    public static string MergeBase(string repositoryRoot, string baseRef) =>
        Git(repositoryRoot, "merge-base", baseRef, "HEAD").Trim();

    public static string RepositoryRoot() => Git(Environment.CurrentDirectory, "rev-parse", "--show-toplevel").Trim();

    public static IReadOnlyList<ChangedFile> Parse(string nameStatus, string untracked) =>
        Lines(nameStatus)
            .Select(line => line.Split('\t'))
            .Select(parts => new ChangedFile(parts[0][0], parts[1]))
            .Concat(Lines(untracked).Select(path => new ChangedFile('A', path)))
            .ToList();

    /// <summary>The migration ids the Data project had at <paramref name="commit"/>.</summary>
    public static IReadOnlySet<string> MigrationIdsAt(string repositoryRoot, string commit) =>
        // git grep exits 1 when nothing matches: a base without migrations.
        MigrationIds(Git(
            repositoryRoot, emptyExitCode: 1, "grep", "-h", "-E", @"Migration(Attribute)?\(", commit, "--", PullRequestRules.DataProject));

    public static IReadOnlySet<string> MigrationIds(string grepOutput) =>
        MigrationAttributeText().Matches(grepOutput).Select(m => m.Groups["id"].Value).ToHashSet(StringComparer.Ordinal);

    /// <summary>
    /// Compiled migrations the base does not have, in the order they are applied. By id, not by file: a migration may
    /// sit in any folder and any file of the project.
    /// </summary>
    public static IReadOnlyList<string> NewMigrationIds(IEnumerable<string> compiled, IReadOnlySet<string> onBase) =>
        compiled.Where(id => !onBase.Contains(id)).Order(StringComparer.Ordinal).ToList();

    private static string[] Lines(string text) =>
        text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    private static string Git(string directory, params string[] arguments) => Git(directory, emptyExitCode: 0, arguments);

    private static string Git(string directory, int emptyExitCode, params string[] arguments)
    {
        var start = new ProcessStartInfo("git")
        {
            WorkingDirectory = directory,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
        };
        foreach (var argument in arguments)
        {
            start.ArgumentList.Add(argument);
        }

        using var process = Process.Start(start) ?? throw new InvalidOperationException("git did not start.");
        var error = process.StandardError.ReadToEndAsync();
        var output = process.StandardOutput.ReadToEnd();
        process.WaitForExit();

        return process.ExitCode == 0 || process.ExitCode == emptyExitCode
            ? output
            : throw new InvalidOperationException($"git {string.Join(' ', arguments)}: {error.Result.Trim()}");
    }

    [GeneratedRegex(@"Migration(?:Attribute)?\(""(?<id>\d{14}_\w+)""", RegexOptions.None, matchTimeoutMilliseconds: 1000)]
    private static partial Regex MigrationAttributeText();
}
