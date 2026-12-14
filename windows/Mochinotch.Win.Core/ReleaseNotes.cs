using System.Text.Json;
using System.Text.RegularExpressions;

namespace Mochinotch.Win;

public enum ReleaseNoteKind
{
    Heading,
    Paragraph,
    Bullet,
}

public sealed record ReleaseNoteBlock(ReleaseNoteKind Kind, string Text)
{
    static readonly Regex HtmlComment = new(@"<!--[\s\S]*?-->", RegexOptions.Compiled);
    static readonly Regex HtmlTag = new(@"<[^>]+>", RegexOptions.Compiled);
    static readonly Regex MarkdownImage = new(@"!\[[^\]]*\]\([^)]*\)", RegexOptions.Compiled);
    static readonly Regex HeadingLine = new(@"^#{1,6}\s+(.+)$", RegexOptions.Compiled);
    static readonly Regex BulletLine = new(@"^(?:[-*+]|\d+[.)])\s+(.+)$", RegexOptions.Compiled);

    /// <summary>
    /// GitHub 릴리즈 본문(마크다운)을 패치 노트 화면에 그릴 덩어리로 나눈다.
    /// 표(파일 해시 등), 그림, HTML 주석은 뺀다.
    /// </summary>
    public static List<ReleaseNoteBlock> Parse(string? markdown)
    {
        if (string.IsNullOrWhiteSpace(markdown)) return [];
        var text = markdown.Replace("\r\n", "\n");
        text = HtmlComment.Replace(text, "");
        text = HtmlTag.Replace(text, "");
        text = MarkdownImage.Replace(text, "");

        var blocks = new List<ReleaseNoteBlock>();
        var paragraph = new List<string>();
        string? bullet = null;

        void Flush()
        {
            if (bullet != null)
            {
                blocks.Add(new ReleaseNoteBlock(ReleaseNoteKind.Bullet, bullet));
                bullet = null;
            }
            if (paragraph.Count > 0)
            {
                blocks.Add(new ReleaseNoteBlock(ReleaseNoteKind.Paragraph, string.Join(" ", paragraph)));
                paragraph.Clear();
            }
        }

        foreach (var raw in text.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0)
            {
                Flush();
                continue;
            }
            if (line.StartsWith('|') || line.StartsWith("---", StringComparison.Ordinal)
                || line.StartsWith("***", StringComparison.Ordinal) || line.StartsWith("```", StringComparison.Ordinal))
            {
                Flush();
                continue;
            }
            var heading = HeadingLine.Match(line);
            if (heading.Success)
            {
                Flush();
                var title = heading.Groups[1].Value.Trim().Trim('#', ' ');
                if (title.Length > 0)
                    blocks.Add(new ReleaseNoteBlock(ReleaseNoteKind.Heading, title));
                continue;
            }
            var item = BulletLine.Match(line);
            if (item.Success)
            {
                Flush();
                bullet = item.Groups[1].Value.Trim();
                continue;
            }
            if (bullet != null && (raw.StartsWith(' ') || raw.StartsWith('\t')))
            {
                bullet = bullet + " " + line;
                continue;
            }
            if (bullet != null) Flush();
            paragraph.Add(line);
        }
        Flush();
        return blocks;
    }
}

public sealed record PendingReleaseNotes(string Version, string? Previous, string Body, string? Page)
{
    public static string PathName { get; set; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        "Mochinotch",
        "pending-release-notes.json");

    public static void Save(WinRelease release, string? previousVersion)
    {
        if (string.IsNullOrWhiteSpace(release.Version)) return;
        try
        {
            var prev = string.IsNullOrWhiteSpace(previousVersion) || previousVersion == release.Version
                ? null
                : previousVersion;
            var payload = new PendingReleaseNotes(release.Version, prev, release.Notes, release.Page);
            var directory = Path.GetDirectoryName(PathName)!;
            Directory.CreateDirectory(directory);
            File.WriteAllText(PathName, JsonSerializer.Serialize(payload));
        }
        catch
        {
            // 패치 노트 저장에 실패해도 업데이트는 그대로 진행한다.
        }
    }

    /// <summary>방금 인앱 업데이트로 올라온 버전과 같을 때만 꺼내고 파일을 지운다.</summary>
    public static PendingReleaseNotes? TakeFor(string currentVersion)
    {
        try
        {
            if (!File.Exists(PathName)) return null;
            var stored = JsonSerializer.Deserialize<PendingReleaseNotes>(File.ReadAllText(PathName));
            try { File.Delete(PathName); } catch { }
            if (stored == null || !string.Equals(stored.Version, currentVersion, StringComparison.OrdinalIgnoreCase))
                return null;
            return stored;
        }
        catch
        {
            try { File.Delete(PathName); } catch { }
            return null;
        }
    }
}
