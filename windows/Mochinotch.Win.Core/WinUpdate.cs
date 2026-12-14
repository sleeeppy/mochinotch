using System.Text.Json;

namespace Mochinotch.Win;

public sealed record WinRelease(string Version, string Page, string? Download, string? FileName, string? Sha256, string Notes = "");

/// <summary>
/// GitHub 최신 릴리즈에서 윈도우 설치 파일만 고른다.
/// 맥용 dmg는 받지 않는다. 자산 이름에 win이나 setup이 들어가고 exe, msi, zip인 파일을 쓴다.
/// 설치 프로그램으로 깔았으면 Setup을, portable exe로 쓰고 있으면 portable exe를 먼저 고른다.
/// </summary>
public static class WinUpdate
{
    /// <summary>설치 프로그램이 지운 프로그램 목록에 올린 Uninstall.exe가 옆에 있으면 설치본이다.</summary>
    public const string UninstallerName = "Uninstall.exe";

    public static bool IsInstalled(string? processPath)
    {
        if (string.IsNullOrWhiteSpace(processPath)) return false;
        var directory = Path.GetDirectoryName(processPath);
        return !string.IsNullOrEmpty(directory) && File.Exists(Path.Combine(directory, UninstallerName));
    }

    public static bool IsInstaller(string fileName)
    {
        var name = Path.GetFileName(fileName).ToLowerInvariant();
        return name.EndsWith(".msi") || name.Contains("setup") || name.Contains("install");
    }

    public static bool IsMacOnlyTag(string tag)
    {
        var lower = tag.Trim().ToLowerInvariant();
        return lower.StartsWith("mac-", StringComparison.Ordinal) || lower.StartsWith("macos-", StringComparison.Ordinal);
    }

    public static string StripTagPrefix(string tag)
    {
        var value = tag.Trim();
        var lower = value.ToLowerInvariant();
        foreach (var prefix in new[] { "macos-", "mac-", "windows-", "win-" })
        {
            if (lower.StartsWith(prefix, StringComparison.Ordinal))
            {
                value = value[prefix.Length..];
                break;
            }
        }
        return value.TrimStart('v', 'V');
    }

    public static WinRelease? FromLatest(string json, string localVersion, bool arm = false, bool installed = false)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            return FromReleaseElement(document.RootElement, localVersion, arm, installed);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>
    /// 릴리즈 목록에서 Windows 패키지가 포함된 최신 정식 릴리즈만 고른다.
    /// <c>mac-v*</c> 태그나 Windows 파일이 없는 macOS 전용 릴리즈는 건너뛴다.
    /// </summary>
    public static WinRelease? FromReleases(string json, string localVersion, bool arm = false, bool installed = false)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.ValueKind != JsonValueKind.Array)
                return FromReleaseElement(document.RootElement, localVersion, arm, installed);

            WinRelease? best = null;
            SemVersion bestVersion = default;
            foreach (var item in document.RootElement.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                if (item.TryGetProperty("draft", out var draft) && draft.ValueKind == JsonValueKind.True) continue;
                if (item.TryGetProperty("prerelease", out var pre) && pre.ValueKind == JsonValueKind.True) continue;
                var candidate = FromReleaseElement(item, localVersion, arm, installed);
                if (candidate == null) continue;
                var tag = item.TryGetProperty("tag_name", out var tagVal) ? tagVal.GetString() ?? "" : candidate.Version;
                if (!TryParseVersion(tag, out var parsed)) continue;
                if (best == null || CompareVersions(parsed, bestVersion) > 0)
                {
                    best = candidate;
                    bestVersion = parsed;
                }
            }
            return best;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    static WinRelease? FromReleaseElement(JsonElement root, string localVersion, bool arm, bool installed)
    {
        if (root.ValueKind != JsonValueKind.Object) return null;
        var tag = root.TryGetProperty("tag_name", out var tagValue) ? tagValue.GetString() ?? "" : "";
        if (IsMacOnlyTag(tag)) return null;
        if (!Newer(tag, localVersion)) return null;
        if (!root.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array) return null;
        var chosen = Choose(assets, arm, installed);
        if (chosen == null) return null;
        var page = PageOf(root) ?? "https://github.com/sleeeppy/mochinotch/releases/latest";
        var notes = root.TryGetProperty("body", out var bodyValue) ? bodyValue.GetString() ?? "" : "";
        var version = StripTagPrefix(tag);
        var dash = version.IndexOfAny(['-', '+']);
        if (dash > 0) version = version[..dash];
        return new WinRelease(version, page, chosen.Value.Url, chosen.Value.Name, chosen.Value.Sha256, notes);
    }

    public static bool Newer(string tag, string local)
        => TryParseVersion(tag, out var remote) && TryParseVersion(local, out var here) && CompareVersions(remote, here) > 0;

    readonly record struct SemVersion(int[] Numbers, string[] Prerelease);

    static bool TryParseVersion(string text, out SemVersion version)
    {
        version = default;
        var clean = StripTagPrefix(text);
        if (clean.Length == 0) return false;
        var plus = clean.IndexOf('+');
        if (plus >= 0) clean = clean[..plus];
        var dash = clean.IndexOf('-');
        var core = dash >= 0 ? clean[..dash] : clean;
        var preText = dash >= 0 ? clean[(dash + 1)..] : "";
        if (core.Length == 0) return false;
        var parts = core.Split('.', StringSplitOptions.RemoveEmptyEntries);
        var numbers = new List<int>(parts.Length);
        foreach (var part in parts)
        {
            var digits = new string(part.TakeWhile(char.IsDigit).ToArray());
            if (digits.Length == 0 || !int.TryParse(digits, out var number)) return false;
            numbers.Add(number);
        }
        if (numbers.Count == 0) return false;
        var prerelease = preText.Length > 0
            ? preText.Split('.', StringSplitOptions.RemoveEmptyEntries)
            : Array.Empty<string>();
        version = new SemVersion(numbers.ToArray(), prerelease);
        return true;
    }

    static int CompareVersions(SemVersion left, SemVersion right)
    {
        var count = Math.Max(left.Numbers.Length, right.Numbers.Length);
        for (var index = 0; index < count; index++)
        {
            var a = index < left.Numbers.Length ? left.Numbers[index] : 0;
            var b = index < right.Numbers.Length ? right.Numbers[index] : 0;
            if (a != b) return a.CompareTo(b);
        }
        if (left.Prerelease.Length == 0 && right.Prerelease.Length == 0) return 0;
        if (left.Prerelease.Length == 0) return 1;
        if (right.Prerelease.Length == 0) return -1;
        var identifiers = Math.Max(left.Prerelease.Length, right.Prerelease.Length);
        for (var index = 0; index < identifiers; index++)
        {
            if (index >= left.Prerelease.Length) return -1;
            if (index >= right.Prerelease.Length) return 1;
            var a = left.Prerelease[index];
            var b = right.Prerelease[index];
            var aNum = int.TryParse(a, out var aInt);
            var bNum = int.TryParse(b, out var bInt);
            if (aNum && bNum)
            {
                if (aInt != bInt) return aInt.CompareTo(bInt);
            }
            else if (aNum != bNum)
            {
                return aNum ? -1 : 1;
            }
            else
            {
                var diff = string.CompareOrdinal(a, b);
                if (diff != 0) return diff;
            }
        }
        return 0;
    }

    static (string Url, string Name, string? Sha256)? Choose(JsonElement assets, bool arm, bool installed)
    {
        (string Url, string Name, string? Sha256, int Score)? best = null;
        foreach (var asset in assets.EnumerateArray())
        {
            var name = asset.TryGetProperty("name", out var nameValue) ? nameValue.GetString() ?? "" : "";
            var lowered = name.ToLowerInvariant();
            if (!IsWindowsPackage(lowered)) continue;
            var url = AssetUrl(asset);
            if (url == null) continue;
            var score = ScoreOf(lowered, arm, installed);
            if (best == null || score > best.Value.Score)
                best = (url, name, Digest(asset), score);
        }
        return best == null ? null : (best.Value.Url, best.Value.Name, best.Value.Sha256);
    }

    static bool IsWindowsPackage(string name)
    {
        if (!(name.Contains("win") || name.Contains("setup"))) return false;
        return name.EndsWith(".exe") || name.EndsWith(".msi") || name.EndsWith(".zip");
    }

    static int ScoreOf(string name, bool arm, bool installed)
    {
        var score = name.EndsWith(".exe") ? 30 : name.EndsWith(".msi") ? 20 : 10;
        score += IsInstaller(name) == installed ? 100 : 0;
        if (name.Contains("mochinotch")) score += 20;
        var wantsArm = name.Contains("arm64") || name.Contains("aarch64");
        var wantsIntel = name.Contains("x64") || name.Contains("win64") || name.Contains("x86_64");
        if (arm && wantsArm) score += 40;
        if (!arm && wantsIntel) score += 40;
        if (arm && wantsIntel) score -= 40;
        if (!arm && wantsArm) score -= 40;
        return score;
    }

    /// <summary>releases/download는 한국 엣지에서 504가 난다. 자산 API 주소를 먼저 쓴다.</summary>
    static string? AssetUrl(JsonElement asset)
    {
        foreach (var key in new[] { "url", "browser_download_url" })
        {
            if (!asset.TryGetProperty(key, out var value)) continue;
            var raw = value.GetString();
            if (Allowed(raw)) return raw;
        }
        return null;
    }

    static string? Digest(JsonElement asset)
    {
        if (!asset.TryGetProperty("digest", out var digestValue)) return null;
        var text = (digestValue.GetString() ?? "").Trim().ToLowerInvariant();
        if (!text.StartsWith("sha256:", StringComparison.Ordinal)) return null;
        var hex = text["sha256:".Length..];
        return hex.Length == 64 && hex.All(Uri.IsHexDigit) ? hex : null;
    }

    static string? PageOf(JsonElement root)
    {
        var raw = root.TryGetProperty("html_url", out var page) ? page.GetString() : null;
        if (raw == null || !Uri.TryCreate(raw, UriKind.Absolute, out var uri)) return null;
        if (uri.Scheme != "https" || !string.Equals(uri.Host, "github.com", StringComparison.OrdinalIgnoreCase))
            return null;
        return uri.AbsoluteUri;
    }

    /// <summary>업데이트가 덮어쓸 파일. 받아 둔 이름이 달라도 지금 실행 중인 exe를 바꾼다.</summary>
    public static string InstallTarget(string? processPath, string baseDirectory)
    {
        if (!string.IsNullOrWhiteSpace(processPath)) return processPath;
        var directory = baseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        return Path.Combine(directory, "Mochinotch.exe");
    }

    /// <summary>실행 중인 파일이 잠겨 있으므로, 앱이 꺼진 뒤에 같은 경로로 덮어쓰고 다시 연다.</summary>
    public static string SwapScript(int processId, string staged, string destination)
        => $$"""
            Wait-Process -Id {{processId}} -ErrorAction SilentlyContinue
            for ($i = 0; $i -lt 10; $i++) {
                Start-Sleep -Milliseconds 400
                try {
                    Copy-Item -LiteralPath {{Quote(staged)}} -Destination {{Quote(destination)}} -Force -ErrorAction Stop
                    break
                } catch {
                }
            }
            Start-Process -FilePath {{Quote(destination)}}
            """;

    public static bool CanReplace(string destination)
    {
        try
        {
            var directory = Path.GetDirectoryName(destination);
            if (string.IsNullOrEmpty(directory) || !Directory.Exists(directory)) return false;
            var probe = Path.Combine(directory, ".mochinotch-write-" + Environment.ProcessId);
            using var stream = new FileStream(probe, FileMode.Create, FileAccess.Write, FileShare.None, 1, FileOptions.DeleteOnClose);
            return stream.CanWrite;
        }
        catch (Exception)
        {
            return false;
        }
    }

    static string Quote(string path) => "'" + path.Replace("'", "''") + "'";

    public static bool IsAllowedDownload(string? raw)
    {
        if (raw == null || !Uri.TryCreate(raw, UriKind.Absolute, out var uri)) return false;
        if (!string.Equals(uri.Scheme, "https", StringComparison.OrdinalIgnoreCase)) return false;
        var host = uri.Host.ToLowerInvariant();
        return host == "github.com" || host.EndsWith(".github.com")
            || host == "githubusercontent.com" || host.EndsWith(".githubusercontent.com");
    }

    static bool Allowed(string? raw) => IsAllowedDownload(raw);
}
