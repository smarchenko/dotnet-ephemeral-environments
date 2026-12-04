using System.Diagnostics;
using System.Text.RegularExpressions;

namespace EphemeralEnvs.MigrationCheck;

/// <summary>What the working tree changed compared with the merge base of a git ref and HEAD.</summary>
internal static partial class GitChanges
{
    /// <summary>
    /// Committed and uncommitted changes plus untracked files, so a run before the commit sees the new migration too.
    /// In CI the working tree is clean and this is the pull request's diff.
    /// </summary>
    public static IReadOnlyList<ChangedFile> Since(string repositoryRoot, string baseRef)
    {
        var mergeBase = Git(repositoryRoot, "merge-base", baseRef, "HEAD").Trim();
        return Parse(
            Git(repositoryRoot, "diff", "--name-status", "--no-renames", mergeBase),
            Git(repositoryRoot, "ls-files", "--others", "--exclude-standard"));
    }

    public static string RepositoryRoot() => Git(Environment.CurrentDirectory, "rev-parse", "--show-toplevel").Trim();

    public static IReadOnlyList<ChangedFile> Parse(string nameStatus, string untracked) =>
        Lines(nameStatus)
            .Select(line => line.Split('\t'))
            .Select(parts => new ChangedFile(parts[0][0], parts[1]))
            .Concat(Lines(untracked).Select(path => new ChangedFile('A', path)))
            .ToList();

    /// <summary>Ids of the added migrations, in the order they are applied.</summary>
    public static IReadOnlyList<string> NewMigrationIds(IReadOnlyList<ChangedFile> changes) =>
        changes
            .Where(c => c.Status == 'A' && c.Path.StartsWith(PullRequestRules.MigrationsFolder, StringComparison.Ordinal))
            .Select(c => MigrationFile().Match(c.Path[PullRequestRules.MigrationsFolder.Length..]))
            .Where(m => m.Success)
            .Select(m => m.Groups[1].Value)
            .Order(StringComparer.Ordinal)
            .ToList();

    private static string[] Lines(string text) =>
        text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    private static string Git(string directory, params string[] arguments)
    {
        var start = new ProcessStartInfo("git")
        {
            WorkingDirectory = directory,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        foreach (var argument in arguments)
        {
            start.ArgumentList.Add(argument);
        }

        using var process = Process.Start(start) ?? throw new InvalidOperationException("git did not start.");
        var error = process.StandardError.ReadToEndAsync();
        var output = process.StandardOutput.ReadToEnd();
        process.WaitForExit();

        return process.ExitCode == 0
            ? output
            : throw new InvalidOperationException($"git {string.Join(' ', arguments)}: {error.Result.Trim()}");
    }

    // 14-digit timestamp, name, .cs; not the .Designer.cs next to it.
    [GeneratedRegex(@"^(\d{14}_\w+)\.cs$")]
    private static partial Regex MigrationFile();
}
