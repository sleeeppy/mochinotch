using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Mochinotch.Win;

public sealed record OutgoingEvent(
    string Tool,
    string Title,
    string Detail,
    string Kind,
    bool Success,
    string? Id,
    string? BundleID);

/// <param name="Reply">표준 출력에 낼 답. Cursor <c>{}</c>와 따로, Antigravity Stop은 <c>decision</c>이 꼭 있어야 한다.</param>
public sealed record RelayResult(bool AcknowledgeCursor, OutgoingEvent? Event, string? Reply = null);

/// <summary>
/// <c>Mochinotch --hook --source claude|cursor|codex|kiro|antigravity</c>.
/// 맥 앱의 hook 해석과 같다. 시스템 알림은 만들지 않는다.
/// </summary>
public static class HookRelay
{
    public static Action<IReadOnlyList<string>>? ChainRunner { get; set; }

    public static int Run(string[] args)
    {
        var options = Options.Parse(args);
        var argPayload = options.Positional.LastOrDefault() ?? "";
        var readsStdin = Console.IsInputRedirected && !(options.Source == "codex" && argPayload.Length > 0);
        var stdin = readsStdin ? Console.In.ReadToEnd() : "";
        var env = Environment.GetEnvironmentVariables()
            .Cast<System.Collections.DictionaryEntry>()
            .ToDictionary(entry => (string)entry.Key, entry => entry.Value?.ToString() ?? "", StringComparer.Ordinal);
        var result = Relay(options, stdin, env);
        if (result.Event != null) Post(result.Event);
        var reply = result.Reply ?? (result.AcknowledgeCursor ? "{}\n" : null);
        if (reply != null)
        {
            try
            {
                Console.Out.Write(reply);
                Console.Out.Flush();
            }
            catch
            {
                // 표준 출력이 없는 GUI 실행.
            }
        }
        return 0;
    }

    /// <summary>터미널이나 스크립트에서 <c>Mochinotch --notify</c>로 직접 알림을 보낸다.</summary>
    public static int Notify(string[] args)
    {
        var options = Options.Parse(args);
        if (options.Detail.Length == 0 && options.Positional.Count > 0)
            options.Detail = string.Join(" ", options.Positional);
        var env = Environment.GetEnvironmentVariables()
            .Cast<System.Collections.DictionaryEntry>()
            .ToDictionary(entry => (string)entry.Key, entry => entry.Value?.ToString() ?? "", StringComparer.Ordinal);
        var result = Relay(options, "", env);
        if (result.Event != null) Post(result.Event);
        return 0;
    }

    public static RelayResult Relay(Options options, string stdin, IReadOnlyDictionary<string, string> env)
    {
        var argPayload = options.Positional.LastOrDefault() ?? "";
        if (options.Chain.Length > 0)
            RunChain(options.Chain, argPayload);

        var bundle = options.Bundle;
        if (bundle.Length == 0)
            bundle = TerminalBundle(env);

        var stdinEvent = Object(stdin);
        var argEvent = Object(argPayload);
        var fromCursor = stdinEvent.ContainsKey("cursor_version")
            || (stdinEvent.ContainsKey("conversation_id") && !stdinEvent.ContainsKey("session_id"));
        var source = options.Source;
        if (source == "claude" && fromCursor)
            source = "cursor";

        var tool = options.Tool;
        var title = options.Title;
        var detail = options.Detail;
        var kind = options.Kind;
        string? dedupe = null;

        switch (source)
        {
            case "claude":
                if (tool.Length == 0) tool = "claude";
                switch (Str(stdinEvent, "hook_event_name"))
                {
                    case "PermissionRequest":
                        if (kind.Length == 0) kind = "needsInput";
                        if (title.Length == 0) title = "Claude 확인 필요";
                        if (detail.Length == 0) detail = WaitingDetail(stdinEvent);
                        break;
                    case "PreToolUse":
                        if (!IsUserQuestion(Str(stdinEvent, "tool_name")))
                            return new RelayResult(false, null);
                        if (kind.Length == 0) kind = "needsInput";
                        if (title.Length == 0) title = "Claude 확인 필요";
                        if (detail.Length == 0) detail = QuestionDetail(stdinEvent);
                        break;
                    case "Notification":
                        var type = Str(stdinEvent, "notification_type");
                        var asks = new[] { "agent_needs_input", "elicitation_dialog", "elicitation_url_dialog" };
                        if (!asks.Contains(type)) return new RelayResult(false, null);
                        if (kind.Length == 0) kind = "needsInput";
                        if (title.Length == 0) title = NonEmpty(Str(stdinEvent, "title")) ?? "Claude 확인 필요";
                        if (detail.Length == 0) detail = FirstLine(Str(stdinEvent, "message"));
                        break;
                    case "StopFailure":
                        if (kind.Length == 0) kind = "failed";
                        if (title.Length == 0) title = "Claude Code 실패";
                        break;
                    default:
                        if (kind.Length == 0) kind = "completed";
                        if (title.Length == 0) title = "Claude Code 작업 완료";
                        if (detail.Length == 0) detail = FolderName(Str(stdinEvent, "cwd"));
                        break;
                }
                break;
            case "cursor":
                if (tool.Length == 0) tool = "cursor";
                var eventName = Str(stdinEvent, "hook_event_name");
                if (eventName is "beforeShellExecution" or "beforeMCPExecution")
                    return new RelayResult(false, null);
                if (eventName == "preToolUse")
                {
                    if (!IsUserQuestion(Str(stdinEvent, "tool_name")))
                        return new RelayResult(false, null);
                    if (kind.Length == 0) kind = "needsInput";
                    if (title.Length == 0) title = "Cursor 확인 필요";
                    if (detail.Length == 0) detail = QuestionDetail(stdinEvent);
                    var id = Str(stdinEvent, "tool_use_id").Split('\n')[0];
                    if (id.Length > 0) dedupe = "cursor-ask:" + id;
                }
                else if (eventName == "postToolUse")
                {
                    if (!IsUserQuestion(Str(stdinEvent, "tool_name")))
                        return new RelayResult(false, null);
                    kind = "resolved";
                }
                else
                {
                    var status = (Str(stdinEvent, "status").Length == 0 ? "completed" : Str(stdinEvent, "status")).ToLowerInvariant();
                    if (status == "error")
                    {
                        if (kind.Length == 0) kind = "failed";
                        if (title.Length == 0) title = "Cursor 작업 실패";
                    }
                    else if (status is "aborted" or "cancelled" or "canceled")
                    {
                        if (kind.Length == 0) kind = "cancelled";
                        if (title.Length == 0) title = "Cursor 작업 중단";
                    }
                    else
                    {
                        if (kind.Length == 0) kind = "completed";
                        if (title.Length == 0) title = "Cursor 작업 완료";
                    }
                    if (detail.Length == 0 && stdinEvent.TryGetValue("workspace_roots", out var roots) && roots.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var root in roots.EnumerateArray())
                        {
                            detail = FolderName(root.ValueKind == JsonValueKind.String ? root.GetString() ?? "" : root.ToString());
                            break;
                        }
                    }
                }
                break;
            case "kiro":
                if (tool.Length == 0) tool = "kiro";
                if (kind.Length == 0) kind = "completed";
                if (title.Length == 0) title = "Kiro 작업 완료";
                if (detail.Length == 0) detail = FolderName(Str(stdinEvent, "cwd"));
                break;
            case "antigravity":
                // Stop만 연결한다. 이벤트 이름은 본문에 없다.
                var stop = AntigravityNoticeOf(stdinEvent);
                if (tool.Length == 0) tool = "antigravity";
                if (kind.Length == 0) kind = stop.Kind;
                if (title.Length == 0) title = stop.Title;
                if (detail.Length == 0) detail = stop.Detail;
                if (dedupe == null) dedupe = stop.Dedupe;
                break;
            case "codex":
                var codex = argEvent.Count > 0 ? argEvent : stdinEvent;
                var notice = CodexNoticeOf(codex);
                if (notice == null) return new RelayResult(false, null);
                if (tool.Length == 0) tool = "codex";
                if (kind.Length == 0) kind = notice.Value.Kind;
                if (title.Length == 0) title = notice.Value.Title;
                if (detail.Length == 0) detail = notice.Value.Detail;
                if (dedupe == null) dedupe = notice.Value.Dedupe;
                break;
            default:
                if (tool.Length == 0) tool = "custom";
                if (kind.Length == 0) kind = options.Success == false ? "failed" : "completed";
                if (title.Length == 0) title = "작업 완료";
                break;
        }

        if (options.Success == true && kind.Length == 0) kind = "completed";
        if (options.Success == false) kind = "failed";
        if (kind.Length == 0) kind = "completed";

        if (dedupe == null && source == "cursor" && kind is not ("needsInput" or "resolved"))
        {
            var generation = Str(stdinEvent, "generation_id");
            if (generation.Length > 0) dedupe = "cursor:" + generation;
        }

        var outgoing = new OutgoingEvent(tool, title, detail, kind, kind != "failed", dedupe, bundle.Length == 0 ? null : bundle);
        var acknowledge = source == "cursor" && kind is not ("needsInput" or "resolved");
        // "continue"만 아니면 그대로 멈춘다.
        return new RelayResult(acknowledge, outgoing, source == "antigravity" ? "{\"decision\":\"\"}\n" : null);
    }

    /// <summary>환경 변수와 부모 프로세스에서 CLI가 실행된 터미널 창을 식별한다.</summary>
    public static string TerminalBundle(IReadOnlyDictionary<string, string> env)
    {
        if (env.TryGetValue("WT_SESSION", out var wt) && wt.Length > 0)
            return ForegroundAgent.WinProcessPrefix + "WindowsTerminal";
        if (env.TryGetValue("ConEmuPID", out var conEmu) && conEmu.Length > 0)
            return ForegroundAgent.WinProcessPrefix + "ConEmu64";
        if (env.TryGetValue("TERM_PROGRAM", out var program) && program.Length > 0)
        {
            var win = program.ToLowerInvariant() switch
            {
                "vscode" => ForegroundAgent.WinProcessPrefix + "Code",
                "wezterm" => ForegroundAgent.WinProcessPrefix + "wezterm-gui",
                "alacritty" => ForegroundAgent.WinProcessPrefix + "alacritty",
                "tabby" => ForegroundAgent.WinProcessPrefix + "Tabby",
                "hyper" => ForegroundAgent.WinProcessPrefix + "Hyper",
                "mintty" => ForegroundAgent.WinProcessPrefix + "mintty",
                "ghostty" when OperatingSystem.IsWindows() => ForegroundAgent.WinProcessPrefix + "ghostty",
                _ => "",
            };
            if (win.Length > 0) return win;
            var mac = program switch
            {
                "Apple_Terminal" => "com.apple.Terminal",
                "iTerm.app" => "com.googlecode.iterm2",
                "ghostty" => "com.mitchellh.ghostty",
                "WarpTerminal" => "dev.warp.Warp-Stable",
                _ => "",
            };
            if (mac.Length > 0) return mac;
        }
        if (env.TryGetValue("KITTY_WINDOW_ID", out var kitty) && kitty.Length > 0)
            return ForegroundAgent.WinProcessPrefix + "kitty";
        if (env.TryGetValue("__CFBundleIdentifier", out var hosting) && hosting.Length > 0)
            return hosting;
        if (OperatingSystem.IsWindows() && ForegroundAgent.DetectParentTerminal() is { } parent)
            return ForegroundAgent.WinProcessPrefix + parent;
        return "";
    }

    public static void Post(OutgoingEvent outgoing)
    {
        var token = EventToken.Current();
        if (token == null) return;
        var payload = new Dictionary<string, object?>
        {
            ["tool"] = outgoing.Tool,
            ["title"] = outgoing.Title,
            ["detail"] = outgoing.Detail,
            ["kind"] = outgoing.Kind,
            ["success"] = outgoing.Success,
        };
        if (outgoing.Id != null) payload["id"] = outgoing.Id;
        if (outgoing.BundleID != null) payload["bundleID"] = outgoing.BundleID;
        try
        {
            using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(1.5) };
            using var request = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{EventEndpoint.Port}/event");
            request.Headers.TryAddWithoutValidation(EventEndpoint.Header, token);
            request.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
            client.Send(request);
        }
        catch
        {
            // 앱이 꺼져 있으면 조용히 끝난다.
        }
    }

    static void RunChain(string raw, string extra)
    {
        List<string>? command;
        try
        {
            command = JsonSerializer.Deserialize<List<string>>(raw);
        }
        catch
        {
            return;
        }
        if (command == null || command.Count == 0) return;
        if (extra.Length > 0) command.Add(extra);
        if (ChainRunner != null)
        {
            ChainRunner(command);
            return;
        }
        try
        {
            var start = new ProcessStartInfo(command[0])
            {
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            foreach (var argument in command.Skip(1))
                start.ArgumentList.Add(argument);
            Process.Start(start);
        }
        catch
        {
            // 이전 notify가 없어도 우리 알림은 보낸다.
        }
    }

    static bool IsUserQuestion(string name)
    {
        var normalized = name.ToLowerInvariant().Replace("_", "");
        return normalized is "askquestion" or "askuserquestion";
    }

    static string QuestionDetail(Dictionary<string, JsonElement> ev)
    {
        var input = Child(ev, "tool_input");
        var title = FirstLine(NonEmpty(Str(input, "title")) ?? Str(input, "prompt"));
        return title.Length == 0 ? "답변을 기다리고 있어요" : title;
    }

    /// <summary>Codex hook이 노치에 올릴 내용. 올릴 게 없으면 null.</summary>
    readonly record struct CodexNotice(string Kind, string Title, string Detail, string? Dedupe);

    /// <summary><c>terminationReason</c>은 <c>model_stop</c>, <c>max_steps_exceeded</c>, <c>error</c> 같은 값이 온다.</summary>
    static CodexNotice AntigravityNoticeOf(Dictionary<string, JsonElement> ev)
    {
        var reason = Str(ev, "terminationReason").ToLowerInvariant();
        var error = Str(ev, "error").Trim();
        var folder = "";
        if (ev.TryGetValue("workspacePaths", out var paths) && paths.ValueKind == JsonValueKind.Array)
        {
            foreach (var path in paths.EnumerateArray())
            {
                if (path.ValueKind == JsonValueKind.String) folder = FolderName(path.GetString() ?? "");
                break;
            }
        }
        var conversation = Str(ev, "conversationId");
        var execution = ev.TryGetValue("executionNum", out var num) ? num.ToString() : "";
        var dedupe = conversation.Length > 0 ? $"antigravity:{conversation}:{execution}" : null;
        if (reason.Contains("cancel") || reason.Contains("abort") || reason.Contains("interrupt"))
            return new CodexNotice("cancelled", "Antigravity 작업 중단", folder, dedupe);
        if (error.Length > 0 || reason.Contains("error") || reason.Contains("exceeded"))
            return new CodexNotice("failed", "Antigravity 작업 실패", error.Length > 0 ? FirstLine(error) : folder, dedupe);
        return new CodexNotice("completed", "Antigravity 작업 완료", folder, dedupe);
    }

    static CodexNotice? CodexNoticeOf(Dictionary<string, JsonElement> ev)
    {
        var type = Str(ev, "type");
        if (Str(ev, "hook_event_name") == "PermissionRequest") return null;
        if (type == "agent-turn-complete")
        {
            if (IsInternalPrompt(ev)) return null;
            var preview = CompletionPreview(Str(ev, "last-assistant-message"));
            if (preview is null) return null;
            var turn = Str(ev, "turn-id");
            var detail = FirstLine(preview);
            if (detail.Length == 0) detail = FolderName(Str(ev, "cwd"));
            return new CodexNotice("completed", "Codex 작업 완료", detail, turn.Length > 0 ? "codex:" + turn : null);
        }
        return null;
    }

    /// <summary>숨은 작업 결과는 null, 커밋·PR 초안은 제목, 일반 답변은 원문을 돌려준다.</summary>
    static string? CompletionPreview(string text)
    {
        if (!text.TrimStart().StartsWith('{')) return text;
        var obj = Object(text);
        if (obj.Count == 0) return text;
        if (obj.Keys.All(key => key is "suggestions" or "exclude" or "risk_level" or "user_authorization" or "outcome" or "rationale"))
            return null;
        // T3가 다른 에이전트를 쓸 때도 Codex로 만드는 스레드 제목·받아쓰기 정리·PR 리뷰 가이드 결과.
        if (obj.Count == 2 && obj.ContainsKey("title") && obj.ContainsKey("needsRefinement")) return null;
        if (obj.Count == 1 && obj.TryGetValue("transcription", out var transcript) && transcript.ValueKind == JsonValueKind.String)
            return null;
        if (obj.Count == 1 && obj.TryGetValue("stops", out var stops) && IsReviewGuideStops(stops))
            return null;
        if (!obj.TryGetValue("body", out var body) || body.ValueKind != JsonValueKind.String) return text;
        if (obj.Count == 2 && obj.TryGetValue("title", out var title) && title.ValueKind == JsonValueKind.String)
            return title.GetString();
        if (obj.TryGetValue("subject", out var subject) && subject.ValueKind == JsonValueKind.String
            && (obj.Count == 2 || (obj.Count == 3 && obj.TryGetValue("branch", out var branch) && branch.ValueKind == JsonValueKind.String)))
            return subject.GetString();
        return text;
    }

    static bool IsReviewGuideStops(JsonElement stops)
    {
        if (stops.ValueKind != JsonValueKind.Array || stops.GetArrayLength() == 0) return false;
        foreach (var stop in stops.EnumerateArray())
        {
            if (stop.ValueKind != JsonValueKind.Object) return false;
            if (!stop.TryGetProperty("order", out _)
                || !stop.TryGetProperty("title", out var title) || title.ValueKind != JsonValueKind.String
                || !stop.TryGetProperty("summary", out var summary) || summary.ValueKind != JsonValueKind.String)
                return false;
        }
        return true;
    }

    static bool IsInternalPrompt(Dictionary<string, JsonElement> ev)
    {
        if (!ev.TryGetValue("input-messages", out var inputs) || inputs.ValueKind != JsonValueKind.Array) return false;
        foreach (var item in inputs.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.String) continue;
            var text = (item.GetString() ?? "").Replace("\r\n", "\n", StringComparison.Ordinal).Replace('\r', '\n');
            var body = StripLeadingImageAttachments(text);
            if (body.StartsWith("You write concise git commit messages.\n", StringComparison.Ordinal)
                || body.StartsWith("You write source control change request content.\n", StringComparison.Ordinal)
                // T3가 어떤 에이전트를 쓰든 Codex로 돌리는 제목·브랜치·리뷰 가이드·받아쓰기 정리 작업.
                || body.StartsWith("Generate a title that will help the user recognize this T3 Code thread", StringComparison.Ordinal)
                || body.StartsWith("Regenerate the title for an existing T3 Code thread", StringComparison.Ordinal)
                || body.StartsWith("You generate concise git branch names.\n", StringComparison.Ordinal)
                || body.StartsWith("You prepare a guided tour of change request #", StringComparison.Ordinal)
                || body.StartsWith("The following is the Codex agent history whose request action you are assessing.", StringComparison.Ordinal)
                || body.StartsWith("The following is the Codex agent history added since your last approval assessment.", StringComparison.Ordinal)
                || (text.Contains("\n<transcript>\n", StringComparison.Ordinal) && text.Contains("\n<composer_before>\n", StringComparison.Ordinal))
                || text.Contains("Use your image generation tool", StringComparison.Ordinal)
                || text.Contains("Do NOT draw it with code", StringComparison.Ordinal)
                || text.Contains("APPROVAL REQUEST", StringComparison.Ordinal)
                || text.Contains("planned coding-agent action", StringComparison.Ordinal))
                return true;
        }
        return false;
    }

    /// <summary>`--image` 첨부가 앞에 붙은 내부 프롬프트도 첫 문장으로 알아본다.</summary>
    static string StripLeadingImageAttachments(string text)
    {
        var span = text.AsSpan();
        while (true)
        {
            while (span.Length > 0 && span[0] is ' ' or '\t' or '\n')
                span = span[1..];
            if (span.StartsWith("<image ", StringComparison.Ordinal))
            {
                var close = span.IndexOf("</image>", StringComparison.Ordinal);
                if (close >= 0)
                {
                    span = span[(close + "</image>".Length)..];
                    continue;
                }
            }
            if (span.StartsWith("Codex could not read the local image ", StringComparison.Ordinal))
            {
                var newline = span.IndexOf('\n');
                span = newline >= 0 ? span[(newline + 1)..] : ReadOnlySpan<char>.Empty;
                continue;
            }
            return span.ToString();
        }
    }

    static string WaitingDetail(Dictionary<string, JsonElement> ev)
        => IsUserQuestion(Str(ev, "tool_name")) ? QuestionDetail(ev) : PermissionDetail(ev);

    static string PermissionDetail(Dictionary<string, JsonElement> ev)
    {
        var name = Str(ev, "tool_name");
        var input = Child(ev, "tool_input");
        var summary = FirstLine(NonEmpty(Str(input, "command")) ?? NonEmpty(Str(input, "file_path")) ?? Str(input, "description"));
        if (name.Length == 0) return summary;
        if (summary.Length == 0) return name;
        var line = $"{name} · {summary}";
        return line.Length <= 90 ? line : line[..90];
    }

    static string FirstLine(string text, int limit = 90)
    {
        var trimmed = text.Trim();
        if (trimmed.Length == 0) return "";
        var line = trimmed.Split('\n', '\r')[0].Trim();
        return line.Length <= limit ? line : line[..limit];
    }

    static string FolderName(string path)
    {
        if (path.Length == 0) return "";
        return Path.GetFileName(path.TrimEnd('\\', '/'));
    }

    static string? NonEmpty(string text) => text.Length == 0 ? null : text;

    static Dictionary<string, JsonElement> Object(string json)
    {
        if (string.IsNullOrWhiteSpace(json)) return new();
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (doc.RootElement.ValueKind != JsonValueKind.Object) return new();
            return doc.RootElement.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.Clone());
        }
        catch
        {
            return new();
        }
    }

    static Dictionary<string, JsonElement> Child(Dictionary<string, JsonElement> obj, string key)
    {
        if (!obj.TryGetValue(key, out var value) || value.ValueKind != JsonValueKind.Object) return new();
        return value.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.Clone());
    }

    static string Str(Dictionary<string, JsonElement> obj, string key)
    {
        if (!obj.TryGetValue(key, out var value) || value.ValueKind != JsonValueKind.String) return "";
        return value.GetString() ?? "";
    }

    public sealed class Options
    {
        public string Source { get; set; } = "";
        public string Tool { get; set; } = "";
        public string Title { get; set; } = "";
        public string Detail { get; set; } = "";
        public string Kind { get; set; } = "";
        public bool? Success { get; set; }
        public string Bundle { get; set; } = "";
        public string Chain { get; set; } = "";
        public List<string> Positional { get; } = [];

        public static Options Parse(string[] args)
        {
            var options = new Options();
            for (var index = 0; index < args.Length; index++)
            {
                string Value() => ++index < args.Length ? args[index] : "";
                switch (args[index])
                {
                    case "--source": options.Source = Value(); break;
                    case "--tool": options.Tool = Value(); break;
                    case "--title": options.Title = Value(); break;
                    case "--detail": options.Detail = Value(); break;
                    case "--kind": options.Kind = Value(); break;
                    case "--bundle-id": options.Bundle = Value(); break;
                    case "--success": options.Success = true; break;
                    case "--failure":
                        options.Success = false;
                        if (options.Kind.Length == 0) options.Kind = "failed";
                        break;
                    case "--needs-input": options.Kind = "needsInput"; break;
                    case "--chain": options.Chain = Value(); break;
                    case "--":
                        options.Positional.AddRange(args[(index + 1)..]);
                        index = args.Length;
                        break;
                    default:
                        options.Positional.Add(args[index]);
                        break;
                }
            }
            return options;
        }
    }
}
