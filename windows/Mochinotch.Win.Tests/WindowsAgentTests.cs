using System.Net;
using System.Text;
using System.Text.Json;
using Xunit;

namespace Mochinotch.Win.Tests;

public class EdgeMotionTests
{
    [Fact]
    public void Pour_reaches_the_bottom_and_then_the_light_fades()
    {
        Assert.Equal(0, EdgeMotion.Level(0), 3);
        Assert.True(EdgeMotion.Level(1.74) > 0.95);
        Assert.True(EdgeMotion.Swell(1.45) > 0.99);
        var (progress, front) = EdgeMotion.Pour(EdgeMotion.PourDuration);
        Assert.Equal(1, progress, 3);
        Assert.Equal(0, front, 3);
        Assert.True(EdgeMotion.Pour(0.2).Front > 0);
        Assert.True(EdgeMotion.Level(EdgeMotion.Duration) < 0.01);
        Assert.True(EdgeMotion.WindowOpacity(0.12) > 0.95);
    }

    [Fact]
    public void Streak_travels_from_the_left()
    {
        var early = EdgeMotion.Streak(0.1);
        var later = EdgeMotion.Streak(0.4);
        Assert.True(later.Head > early.Head);
    }
}

public class EdgeFrameTests
{
    [Fact]
    public void Same_aspect_grows_the_band_with_resolution()
    {
        var hd = EdgeFrame.Measure(1920, 1080);
        var uhd = EdgeFrame.Measure(3840, 2160);
        Assert.Equal(hd.BandY / 1080, uhd.BandY / 2160, 3);
        Assert.True(uhd.BandY > hd.BandY * 1.9);
        Assert.True(uhd.BandX > hd.BandX * 1.9);
    }

    [Fact]
    public void Ultrawide_sides_stay_near_the_shorter_side()
    {
        var normal = EdgeFrame.Measure(2560, 1440);
        var ultra = EdgeFrame.Measure(5120, 1440);
        Assert.True(ultra.BandY < normal.BandY);
        Assert.True(ultra.BandX < normal.BandX * 1.15);
        Assert.True(ultra.BandX / 5120 < normal.BandX / 2560);
    }

    [Fact]
    public void Portrait_uses_a_different_fraction_than_landscape()
    {
        var landscape = EdgeFrame.Measure(1920, 1080);
        var portrait = EdgeFrame.Measure(1080, 1920);
        Assert.NotEqual(Math.Round(landscape.BandY / 1080, 3), Math.Round(portrait.BandY / 1920, 3));
        Assert.True(portrait.BandX / 1080 > landscape.BandX / 1920);
    }

    [Fact]
    public void Pour_reaches_the_far_corner_on_every_aspect()
    {
        foreach (var (width, height) in new[] { (1920d, 1080d), (5120d, 1440d), (1080d, 1920d), (1600d, 1200d) })
        {
            Assert.Equal(0, EdgeFrame.Span(width / 2, 0, width, height), 3);
            Assert.Equal(1, EdgeFrame.Span(0, height, width, height), 2);
            Assert.Equal(1, EdgeFrame.Span(width, height, width, height), 2);
        }
    }
}

public class IslandModelTests
{
    [Fact]
    public void Completed_agent_stays_on_the_left_and_plays_the_edge()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Tool = "cursor", Kind = "completed", Title = "Cursor 작업 완료", Detail = "app" }, 0);
        Assert.Equal(Presentation.Idle, model.Presentation);
        Assert.Single(model.Toasts(0));
        Assert.True(model.EdgeVisible);
        Assert.Equal(2.2, model.EdgeRim);
        model.Tick(1);
        Assert.True(model.EdgeStrength > 0.5);
        Assert.Single(model.Toasts(1));
        model.Tick(6);
        Assert.Equal(Presentation.Idle, model.Presentation);
        Assert.False(model.EdgeVisible);
        Assert.Single(model.Toasts(6));
        var icons = model.LeftIcons();
        Assert.Single(icons);
        Assert.Equal(AgentTool.Cursor, icons[0].Tool);
        model.NoteForeground(AgentTool.Cursor, 7);
        Assert.Empty(model.Toasts(7));
        Assert.Empty(model.LeftIcons());
    }

    [Fact]
    public void Confirm_stays_open_and_does_not_light_the_edge()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Tool = "claude", Kind = "needsInput", Title = "Claude 확인 필요" }, 0);
        Assert.False(model.EdgeVisible);
        Assert.Equal(Presentation.Idle, model.Presentation);
        model.Tick(20);
        var toasts = model.Toasts(20);
        Assert.Single(toasts);
        Assert.Equal(AgentOutcome.NeedsInput, toasts[0].Outcome);
    }

    [Fact]
    public void Cancelled_work_does_not_stay_or_glow()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Tool = "cursor", Kind = "cancelled" }, 0);
        Assert.False(model.EdgeVisible);
        Assert.Empty(model.Toasts(0));
        model.Tick(4);
        Assert.Empty(model.Toasts(4));
        Assert.Empty(model.LeftIcons());
    }

    [Fact]
    public void Failed_work_does_not_overlay()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Tool = "cursor", Kind = "failed" }, 0);
        Assert.False(model.EdgeVisible);
        Assert.Empty(model.Toasts(0));
    }

    [Fact]
    public void Duplicate_hook_is_one_notice()
    {
        var model = new IslandModel(persist: false);
        var incoming = new IncomingEvent { Id = "cursor:1", Tool = "cursor", Kind = "completed" };
        model.Ingest(incoming, 0);
        model.Ingest(incoming, 1);
        Assert.Single(model.Notes);
    }

    [Fact]
    public void Open_question_toast_survives_a_later_completion()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Id = "toast:1", Tool = "cursor", Kind = "needsInput" }, 0);
        model.Ingest(new IncomingEvent { Tool = "cursor", Kind = "completed" }, 3);
        Assert.Equal(AgentOutcome.NeedsInput, model.Toasts(3)[0].Outcome);
        model.NoteForeground(AgentTool.Cursor, 4);
        Assert.Empty(model.Toasts(4));
    }

    [Fact]
    public void Hook_question_closes_when_the_work_finishes()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Tool = "claude", Kind = "needsInput" }, 0);
        model.Ingest(new IncomingEvent { Tool = "claude", Kind = "completed" }, 3);
        Assert.DoesNotContain(model.Notes, note => note.Outcome == AgentOutcome.NeedsInput);
    }

    [Fact]
    public void Resolved_question_closes()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Tool = "cursor", Kind = "needsInput" }, 0);
        model.Ingest(new IncomingEvent { Tool = "cursor", Kind = "resolved" }, 1);
        Assert.Empty(model.Notes);
        Assert.Equal(Presentation.Idle, model.Presentation);
    }

    [Fact]
    public void Agents_grow_the_pill_to_the_left_only()
    {
        var idle = IslandMetrics.Resolve(Presentation.Idle, 0, 0, false);
        var agents = IslandMetrics.Resolve(Presentation.Idle, 2, 0, false);
        Assert.Equal(160, idle.Width);
        Assert.True(agents.Width > idle.Width);
        Assert.True(agents.Shift < 0);
        Assert.Equal(32, agents.Height);
    }

    [Fact]
    public void Focusing_the_agent_tucks_its_icon()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Tool = "codex", Kind = "completed" }, 0);
        model.Tick(6);
        model.NoteForeground(AgentTool.Codex, 6);
        Assert.Empty(model.LeftIcons());
    }

    [Fact]
    public void Update_events_are_ignored()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Kind = "update", Title = "9.9.9" }, 0);
        Assert.Empty(model.Notes);
    }
}

public class WinUpdateTests
{
    const string Page = "https://github.com/sleeeppy/mochinotch/releases/tag/v0.9.0";
    const string Exe = "https://github.com/sleeeppy/mochinotch/releases/download/v0.9.0/Mochinotch-win-x64.exe";
    const string Api = "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/1";

    [Fact]
    public void Newer_windows_asset_is_offered()
    {
        var release = WinUpdate.FromLatest(ReleaseJson("v0.9.0", includeWindows: true), "0.6.12");
        Assert.Equal("0.9.0", release?.Version);
        Assert.Equal(Api, release?.Download);
        Assert.Equal("Mochinotch-win-x64.exe", release?.FileName);
        Assert.Equal(Page, release?.Page);
    }

    [Fact]
    public void Mac_only_release_is_not_a_windows_update()
    {
        Assert.Null(WinUpdate.FromLatest(ReleaseJson("v0.9.0", includeWindows: false), "0.6.12"));
    }

    [Fact]
    public void Same_or_older_release_is_ignored()
    {
        Assert.Null(WinUpdate.FromLatest(ReleaseJson("v0.6.12", includeWindows: true), "0.6.12"));
        Assert.Null(WinUpdate.FromLatest(ReleaseJson("v0.6.1", includeWindows: true), "0.6.12"));
    }

    [Fact]
    public void Prerelease_versions_order_below_the_final_release()
    {
        Assert.True(WinUpdate.Newer("v0.6.18-rc1", "0.6.17"));
        Assert.True(WinUpdate.Newer("v0.6.18", "0.6.18-rc1"));
        Assert.False(WinUpdate.Newer("v0.6.18-rc1", "0.6.18"));
        Assert.True(WinUpdate.Newer("v0.6.18-rc.2", "0.6.18-rc.1"));
    }

    [Fact]
    public void Allowed_download_hosts_are_restricted_to_github_https()
    {
        Assert.True(WinUpdate.IsAllowedDownload("https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/1"));
        Assert.True(WinUpdate.IsAllowedDownload("https://release-assets.githubusercontent.com/file.exe"));
        Assert.False(WinUpdate.IsAllowedDownload("http://github.com/sleeeppy/mochinotch/releases/download/v1/app.exe"));
        Assert.False(WinUpdate.IsAllowedDownload("https://evil.example/app.exe"));
    }

    [Fact]
    public void Download_outside_github_is_rejected()
    {
        var json = """
            {"tag_name":"v1.0.0","html_url":"https://github.com/sleeeppy/mochinotch/releases/tag/v1.0.0",
             "assets":[{"name":"Mochinotch-win-x64.exe","browser_download_url":"https://evil.example/app.exe"}]}
            """;
        Assert.Null(WinUpdate.FromLatest(json, "0.6.12"));
    }

    [Fact]
    public void Installed_copy_prefers_the_setup_and_portable_copy_prefers_the_exe()
    {
        var json = $$"""
            {"tag_name":"v0.9.0","html_url":"{{Page}}","assets":[
              {"name":"Mochinotch-win-x64.exe","url":"{{Api}}"},
              {"name":"Mochinotch-win-x64-setup.exe","url":"https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/2"}
            ]}
            """;
        Assert.Equal("Mochinotch-win-x64.exe", WinUpdate.FromLatest(json, "0.8.0")?.FileName);
        Assert.Equal("Mochinotch-win-x64-setup.exe", WinUpdate.FromLatest(json, "0.8.0", installed: true)?.FileName);
    }

    [Fact]
    public void Setup_alone_is_offered_to_portable_copies()
    {
        var json = $$"""
            {"tag_name":"v0.9.0","html_url":"{{Page}}","assets":[
              {"name":"Mochinotch.dmg","url":"https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/3"},
              {"name":"Mochinotch-win-x64-setup.exe","url":"{{Api}}"}
            ]}
            """;
        Assert.Equal("Mochinotch-win-x64-setup.exe", WinUpdate.FromLatest(json, "0.8.0")?.FileName);
    }

    [Fact]
    public void Uninstaller_next_to_the_exe_marks_an_installed_copy()
    {
        var directory = Directory.CreateTempSubdirectory("mn-installed").FullName;
        try
        {
            var exe = Path.Combine(directory, "Mochinotch.exe");
            Assert.False(WinUpdate.IsInstalled(exe));
            File.WriteAllText(Path.Combine(directory, WinUpdate.UninstallerName), "");
            Assert.True(WinUpdate.IsInstalled(exe));
            Assert.False(WinUpdate.IsInstalled(null));
        }
        finally
        {
            Directory.Delete(directory, true);
        }
    }

    [Fact]
    public void Install_target_is_the_running_executable()
    {
        var running = Path.Combine("C", "Apps", "Mochinotch-win-x64.exe");
        Assert.Equal(running, WinUpdate.InstallTarget(running, Path.Combine("C", "Apps")));
    }

    [Fact]
    public void Install_target_falls_back_when_the_process_path_is_missing()
    {
        var directory = Path.Combine("C", "Apps");
        Assert.Equal(
            Path.Combine(directory, "Mochinotch.exe"),
            WinUpdate.InstallTarget("  ", directory + Path.DirectorySeparatorChar));
    }

    [Fact]
    public void Swap_script_replaces_the_running_file_and_starts_it_again()
    {
        var destination = Path.Combine("D", "Apps", "Mochinotch-win-x64.exe");
        var staged = Path.Combine("C", "temp", "new.exe");
        var script = WinUpdate.SwapScript(42, staged, destination);
        Assert.Contains("Wait-Process -Id 42", script);
        Assert.Contains($"-Destination '{destination}'", script);
        Assert.Contains($"-FilePath '{destination}'", script);
        Assert.DoesNotContain("Mochinotch.exe", script);
    }

    [Fact]
    public void Swap_script_escapes_quotes()
    {
        var destination = Path.Combine("C", "O'Brien", "Mochinotch.exe");
        var script = WinUpdate.SwapScript(1, destination, destination);
        Assert.Contains($"'{destination.Replace("'", "''")}'", script);
    }

    [Fact]
    public void A_writable_folder_can_be_replaced()
    {
        var directory = Directory.CreateTempSubdirectory("mn-update").FullName;
        try
        {
            Assert.True(WinUpdate.CanReplace(Path.Combine(directory, "Mochinotch-win-x64.exe")));
            Assert.False(WinUpdate.CanReplace(Path.Combine(directory, "missing", "app.exe")));
        }
        finally
        {
            Directory.Delete(directory, true);
        }
    }

    static string ReleaseJson(string tag, bool includeWindows)
    {
        var windows = includeWindows
            ? $$""",{"name":"Mochinotch-win-x64.exe","url":"{{Api}}","browser_download_url":"{{Exe}}","digest":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}"""
            : "";
        return $$"""
            {"tag_name":"{{tag}}","html_url":"{{Page}}","assets":[
              {"name":"Mochinotch.dmg","browser_download_url":"https://github.com/sleeeppy/mochinotch/releases/download/{{tag}}/Mochinotch.dmg"}{{windows}}
            ]}
            """;
    }
}

public class AgentNoticeTests
{
    [Fact]
    public void Cursor_input_needed_toast_is_a_confirmation()
    {
        var incoming = AgentNotices.Interpret(
            "Anysphere.Cursor",
            "Input needed • \"배포할까요?\"",
            "Open Cursor to answer the agent's questions.");
        Assert.Equal("cursor", incoming?.Tool);
        Assert.Equal("needsInput", incoming?.Kind);
        Assert.Equal("배포할까요?", incoming?.Detail);
    }

    [Fact]
    public void Cursor_done_toast_is_left_to_the_hook()
    {
        Assert.Null(AgentNotices.Interpret("Anysphere.Cursor", "Done • Win branch deployment", "Open Cursor to view the agent's output."));
    }

    [Fact]
    public void Other_apps_are_ignored()
    {
        Assert.Null(AgentNotices.Interpret("Microsoft.Todos", "Input needed • 오늘", ""));
    }
}

public class HookRelayTests
{
    [Fact]
    public void Claude_stop_is_a_completion()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "claude"]),
            """{"hook_event_name":"Stop","cwd":"/work/mochinotch"}""",
            new Dictionary<string, string>());
        Assert.NotNull(result.Event);
        Assert.Equal("claude", result.Event.Tool);
        Assert.Equal("completed", result.Event.Kind);
        Assert.Equal("mochinotch", result.Event.Detail);
        Assert.False(result.AcknowledgeCursor);
    }

    [Fact]
    public void Antigravity_stop_is_a_completion_and_replies_with_a_decision()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "antigravity"]),
            """{"terminationReason":"model_stop","error":"","fullyIdle":true,"conversationId":"c1","executionNum":2,"workspacePaths":["/work/mochinotch"]}""",
            new Dictionary<string, string>());
        Assert.NotNull(result.Event);
        Assert.Equal("antigravity", result.Event.Tool);
        Assert.Equal("completed", result.Event.Kind);
        Assert.Equal("mochinotch", result.Event.Detail);
        Assert.Equal("antigravity:c1:2", result.Event.Id);
        Assert.Equal("{\"decision\":\"\"}\n", result.Reply);
        Assert.False(result.AcknowledgeCursor);
    }

    [Fact]
    public void Antigravity_error_stop_is_a_failure()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "antigravity"]),
            """{"terminationReason":"error","error":"quota exceeded"}""",
            new Dictionary<string, string>());
        Assert.Equal("failed", result.Event?.Kind);
        Assert.Equal("quota exceeded", result.Event?.Detail);
    }

    [Fact]
    public void Claude_notification_that_is_not_a_question_is_dropped()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "claude"]),
            """{"hook_event_name":"Notification","notification_type":"permission_prompt"}""",
            new Dictionary<string, string>());
        Assert.Null(result.Event);
    }

    [Fact]
    public void Claude_question_asks_for_confirmation()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "claude"]),
            """{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"title":"배포할까요?"}}""",
            new Dictionary<string, string>());
        Assert.Equal("needsInput", result.Event?.Kind);
        Assert.Equal("배포할까요?", result.Event?.Detail);
    }

    [Fact]
    public void Cursor_stop_acknowledges_and_dedupes()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "cursor"]),
            """{"hook_event_name":"stop","status":"completed","generation_id":"gen-1","workspace_roots":["/work/app"]}""",
            new Dictionary<string, string>());
        Assert.True(result.AcknowledgeCursor);
        Assert.Equal("cursor", result.Event?.Tool);
        Assert.Equal("cursor:gen-1", result.Event?.Id);
        Assert.Equal("app", result.Event?.Detail);
    }

    [Fact]
    public void Cursor_shell_approval_is_not_an_agent_notice()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "cursor"]),
            """{"hook_event_name":"beforeShellExecution"}""",
            new Dictionary<string, string>());
        Assert.Null(result.Event);
        Assert.False(result.AcknowledgeCursor);
    }

    [Fact]
    public void Codex_turn_completes_once()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"type":"agent-turn-complete","turn-id":"t1","cwd":"/tmp/demo"}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Equal("completed", result.Event?.Kind);
        Assert.Equal("codex:t1", result.Event?.Id);
        Assert.Equal("demo", result.Event?.Detail);
    }

    [Fact]
    public void Codex_subagent_permission_stays_quiet()
    {
        var child = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"hook_event_name":"PermissionRequest","tool_name":"Bash","agent_id":"child-thread","tool_input":{"command":"ls"}}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Null(child.Event);
        var blank = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"hook_event_name":"PermissionRequest","tool_name":"Bash","agent_id":"","tool_input":{"command":"ls"}}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Null(blank.Event);
    }

    [Fact]
    public void Codex_permission_checks_are_silent_and_only_finished_turns_notify()
    {
        var ask = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls"}}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Null(ask.Event);
        var empty = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"hook_event_name":"PermissionRequest"}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Null(empty.Event);
        var start = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"type":"agent-turn-start"}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Null(start.Event);
        var blank = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", "{}"]),
            "",
            new Dictionary<string, string>());
        Assert.Null(blank.Event);
        var suggestions = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"type":"agent-turn-complete","last-assistant-message":"{\"suggestions\":[]}"}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Null(suggestions.Event);
        var exclude = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"type":"agent-turn-complete","last-assistant-message":"{\"exclude\":[]}"}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Null(exclude.Event);
        var picture = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "codex", """{"type":"agent-turn-complete","input-messages":["Use your image generation tool to create this image. Do NOT draw it with code."],"last-assistant-message":"이미지를 저장했습니다."}"""]),
            "",
            new Dictionary<string, string>());
        Assert.Null(picture.Event);
    }

    [Theory]
    [InlineData("You write concise git commit messages.", """{"subject":"Fix shelf","body":"- Refresh demo"}""")]
    [InlineData("You write concise git commit messages.", """{"branch":"fix/shelf","body":"","subject":"Fix shelf"}""")]
    [InlineData("You write source control change request content.", """{"title":"Fix shelf","body":"## Summary\n- Refresh demo"}""")]
    public void Codex_drafts_show_the_heading_only_for_user_turns(string prompt, string draft)
    {
        var turn = new Dictionary<string, object> { ["type"] = "agent-turn-complete", ["last-assistant-message"] = draft };
        var options = HookRelay.Options.Parse(["--source", "codex"]);
        var env = new Dictionary<string, string>();
        Assert.Equal("Fix shelf", HookRelay.Relay(options, JsonSerializer.Serialize(turn), env).Event?.Detail);
        turn["input-messages"] = new[] { prompt + "\nReturn a JSON object with keys:" };
        Assert.Null(HookRelay.Relay(options, JsonSerializer.Serialize(turn), env).Event);
    }

    [Theory]
    [InlineData("Generate a title that will help the user recognize this T3 Code thread weeks later.\nReturn JSON", "결과")]
    [InlineData("Regenerate the title for an existing T3 Code thread so the user can recognize it weeks later.", "결과")]
    [InlineData("You generate concise git branch names.\nReturn a JSON object with key: branch.", "결과")]
    [InlineData("You prepare a guided tour of change request #12 for a maintainer.", "결과")]
    [InlineData("Clean this speech-to-text transcript.\n\n<transcript>\n안녕\n</transcript>\n\nUse it.\n<composer_before>\n\n</composer_before>", "결과")]
    [InlineData("<image name=[Image #1] path=\"/tmp/shot.png\">\n\n</image>\nYou generate concise git branch names.\nReturn a JSON object with key: branch.", "결과")]
    [InlineData("<image name=[Image #1] path=\"/tmp/shot.png\">\n\n</image>\nCodex could not read the local image at `-`: No such file\nGenerate a title that will help the user recognize this T3 Code thread weeks later.", "결과")]
    [InlineData("You write concise git commit messages.\r\nReturn a JSON object with keys:", "결과")]
    [InlineData("Clean this speech-to-text transcript.\r\n\r\n<transcript>\r\n안녕\r\n</transcript>\r\n<composer_before>\r\n\r\n</composer_before>", "결과")]
    [InlineData("The following is the Codex agent history whose request action you are assessing.", "")]
    [InlineData("The following is the Codex agent history added since your last approval assessment.", "")]
    [InlineData("", "{\"title\":\"모델을 기본값으로 설정하기\",\"needsRefinement\":true}")]
    [InlineData("", "{\"transcription\":\"정리된 문장\"}")]
    [InlineData("", "{\"stops\":[{\"order\":1,\"title\":\"요약\",\"summary\":\"변경 요약\"}]}")]
    public void T3_background_codex_turns_are_silent(string prompt, string answer)
    {
        var turn = new Dictionary<string, object> { ["type"] = "agent-turn-complete", ["last-assistant-message"] = answer };
        if (prompt.Length > 0) turn["input-messages"] = new[] { prompt };
        var result = HookRelay.Relay(HookRelay.Options.Parse(["--source", "codex"]), JsonSerializer.Serialize(turn), new Dictionary<string, string>());
        Assert.Null(result.Event);
    }

    [Fact]
    public void Codex_user_json_outputs_are_not_hidden()
    {
        var options = HookRelay.Options.Parse(["--source", "codex"]);
        var env = new Dictionary<string, string>();
        var plain = HookRelay.Relay(options, """{"type":"agent-turn-complete","last-assistant-message":"{\"path\":\"src/app.ts\"}"}""", env);
        Assert.Equal("""{"path":"src/app.ts"}""", plain.Event?.Detail);
        var stops = HookRelay.Relay(options, """{"type":"agent-turn-complete","last-assistant-message":"{\"stops\":[\"a\",\"b\"]}"}""", env);
        Assert.Equal("""{"stops":["a","b"]}""", stops.Event?.Detail);
    }

    [Fact]
    public void Claude_hook_from_cursor_is_cursor()
    {
        var result = HookRelay.Relay(
            HookRelay.Options.Parse(["--source", "claude"]),
            """{"hook_event_name":"Stop","cursor_version":"1.0","cwd":"/work/app"}""",
            new Dictionary<string, string>());
        Assert.Equal("cursor", result.Event?.Tool);
        Assert.True(result.AcknowledgeCursor);
    }
}

public class HookInstallerTests
{
    [Fact]
    public void Cursor_hooks_are_agent_events_only()
    {
        var home = TempHome();
        var exe = @"C:\Mochinotch\Mochinotch.exe";
        var changed = HookInstaller.Install(home, exe, [HookTool.Cursor]);
        Assert.Contains(HookTool.Cursor, changed.Changed);
        var text = File.ReadAllText(Path.Combine(home, ".cursor", "hooks.json"));
        Assert.Contains("--hook --source cursor", text);
        Assert.Contains("AskQuestion|AskUserQuestion", text);
        Assert.DoesNotContain("toast", text, StringComparison.OrdinalIgnoreCase);
        Assert.False(HookInstaller.Install(home, exe, [HookTool.Cursor]).Changed.Contains(HookTool.Cursor) && !text.Contains(exe));
        Assert.True(HookInstaller.IsConnected(home, HookTool.Cursor, exe));
        var moved = @"D:\Apps\Mochinotch.exe";
        Assert.False(HookInstaller.IsConnected(home, HookTool.Cursor, moved));
        Assert.Contains(HookTool.Cursor, HookInstaller.Install(home, moved, [HookTool.Cursor]).Changed);
        Assert.True(HookInstaller.IsConnected(home, HookTool.Cursor, moved));
        var updated = File.ReadAllText(Path.Combine(home, ".cursor", "hooks.json"));
        Assert.Contains(moved.Replace("\\", "\\\\"), updated);
        Assert.DoesNotContain(exe.Replace("\\", "\\\\"), updated);
    }

    [Fact]
    public void Remove_takes_out_only_our_hooks_and_keeps_the_rest()
    {
        var home = TempHome();
        var exe = @"C:\Users\me\AppData\Local\Programs\Mochinotch\Mochinotch.exe";
        Directory.CreateDirectory(Path.Combine(home, ".claude"));
        File.WriteAllText(Path.Combine(home, ".claude", "settings.json"), """
            {"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}
            """);
        Directory.CreateDirectory(Path.Combine(home, ".codex"));
        File.WriteAllText(Path.Combine(home, ".codex", "config.toml"), "model = \"o3\"\n\n[tui]\nx = 1\n");
        HookInstaller.Install(home, exe, [HookTool.Claude, HookTool.Cursor, HookTool.Kiro, HookTool.Codex, HookTool.Antigravity]);

        var result = HookInstaller.Remove(home);

        Assert.Empty(result.Failures);
        Assert.Equal(5, result.Changed.Count);
        var claude = File.ReadAllText(Path.Combine(home, ".claude", "settings.json"));
        Assert.Contains("say done", claude);
        Assert.Contains("\"model\": \"opus\"", claude);
        Assert.DoesNotContain("--hook", claude);
        Assert.DoesNotContain("PermissionRequest", claude);
        Assert.DoesNotContain("--hook", File.ReadAllText(Path.Combine(home, ".cursor", "hooks.json")));
        Assert.False(File.Exists(Path.Combine(home, ".kiro", "hooks", "mochinotch.json")));
        Assert.Equal("{}\n", File.ReadAllText(Path.Combine(home, ".gemini", "config", "hooks.json")));
        Assert.Equal("model = \"o3\"\n\n[tui]\nx = 1\n", File.ReadAllText(Path.Combine(home, ".codex", "config.toml")));
        foreach (var tool in Enum.GetValues<HookTool>())
            Assert.False(HookInstaller.IsConnected(home, tool, ""));
        Assert.Empty(HookInstaller.Remove(home).Changed);
    }

    [Fact]
    public void Remove_restores_the_codex_notify_we_chained()
    {
        var home = TempHome();
        Directory.CreateDirectory(Path.Combine(home, ".codex"));
        var path = Path.Combine(home, ".codex", "config.toml");
        File.WriteAllText(path, "notify = [\"python3\", \"notify.py\"]\n");
        HookInstaller.Install(home, @"C:\Mochinotch\Mochinotch.exe", [HookTool.Codex]);
        Assert.Contains("--chain", File.ReadAllText(path));

        HookInstaller.Remove(home);

        Assert.Equal("notify = [\"python3\", \"notify.py\"]\n", File.ReadAllText(path));
    }

    [Fact]
    public void Remove_keeps_other_antigravity_entries()
    {
        var home = TempHome();
        var path = Path.Combine(home, ".gemini", "config", "hooks.json");
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, """{"other":{"Stop":[{"type":"command","command":"echo hi"}]}}""");
        HookInstaller.Install(home, @"C:\Mochinotch\Mochinotch.exe", [HookTool.Antigravity]);

        HookInstaller.Remove(home);

        var text = File.ReadAllText(path);
        Assert.Contains("echo hi", text);
        Assert.DoesNotContain("mochinotch", text, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Relink_moves_only_tools_already_connected_elsewhere()
    {
        var home = TempHome();
        var portable = @"C:\Users\me\Downloads\Mochinotch-win-x64.exe";
        var installed = @"C:\Users\me\AppData\Local\Programs\Mochinotch\Mochinotch.exe";
        HookInstaller.Install(home, portable, [HookTool.Cursor]);
        Directory.CreateDirectory(Path.Combine(home, ".claude"));
        var result = HookInstaller.Relink(home, installed);
        Assert.Equal([HookTool.Cursor], result.Changed);
        Assert.True(HookInstaller.IsConnected(home, HookTool.Cursor, installed));
        Assert.False(File.Exists(Path.Combine(home, ".claude", "settings.json")));
        Assert.Empty(HookInstaller.Relink(home, installed).Changed);
    }

    [Theory]
    [InlineData(@"C:\Users\me\AppData\Local\Programs\Mochinotch\Mochinotch.exe", "C:/Users/me/AppData/Local/Programs/Mochinotch/Mochinotch.exe --hook --source claude")]
    [InlineData(@"C:\Users\모찌\Mochinotch.exe", "C:/Users/모찌/Mochinotch.exe --hook --source claude")]
    [InlineData(@"C:\Users\my name\Mochinotch.exe", "\"C:/Users/my name/Mochinotch.exe\" --hook --source claude")]
    [InlineData(@"C:\Apps(x64)\Mochinotch.exe", "\"C:/Apps(x64)/Mochinotch.exe\" --hook --source claude")]
    public void Claude_command_survives_git_bash(string exe, string expected)
        => Assert.Equal(expected, HookInstaller.Command(exe, "claude"));

    [Fact]
    public void Relink_repairs_claude_hooks_written_with_backslashes()
    {
        var home = TempHome();
        var exe = @"C:\Users\me\AppData\Local\Programs\Mochinotch\Mochinotch.exe";
        var path = Path.Combine(home, ".claude", "settings.json");
        HookInstaller.Install(home, exe, [HookTool.Claude]);
        var repaired = File.ReadAllText(path);
        File.WriteAllText(path, repaired.Replace(exe.Replace('\\', '/'), exe.Replace("\\", "\\\\")));
        Assert.False(HookInstaller.IsConnected(home, HookTool.Claude, exe));

        Assert.Equal([HookTool.Claude], HookInstaller.Relink(home, exe).Changed);
        Assert.Equal(repaired, File.ReadAllText(path));
        Assert.True(HookInstaller.IsConnected(home, HookTool.Claude, exe));
        Assert.Empty(HookInstaller.Relink(home, exe).Changed);
    }

    [Fact]
    public void Claude_question_hook_has_a_matcher()
    {
        var home = TempHome();
        HookInstaller.Install(home, "/Applications/Mochinotch", [HookTool.Claude]);
        var text = File.ReadAllText(Path.Combine(home, ".claude", "settings.json"));
        Assert.Contains("AskUserQuestion", text);
        Assert.Contains("--source claude", text);
        Assert.True(HookInstaller.IsConnected(home, HookTool.Claude, "/Applications/Mochinotch"));
    }

    [Fact]
    public void Codex_notify_chains_the_previous_command()
    {
        var home = TempHome();
        Directory.CreateDirectory(Path.Combine(home, ".codex"));
        File.WriteAllText(Path.Combine(home, ".codex", "config.toml"), "notify = [\"old-notify\"]\n\n[model]\nname = \"keep\"\n");
        HookInstaller.Install(home, "C:/Mochinotch.exe", [HookTool.Codex]);
        var text = File.ReadAllText(Path.Combine(home, ".codex", "config.toml"));
        Assert.Contains("C:/Mochinotch.exe", text);
        Assert.Contains("--hook", text);
        Assert.Contains("--chain", text);
        Assert.Contains("old-notify", text);
        Assert.Contains("[model]", text);
        Assert.False(File.Exists(Path.Combine(home, ".codex", "hooks.json")));
        Assert.True(HookInstaller.IsConnected(home, HookTool.Codex, "C:/Mochinotch.exe"));
        Assert.False(HookInstaller.IsConnected(home, HookTool.Codex, "D:/Moved/Mochinotch.exe"));
    }

    [Fact]
    public void Codex_notify_preserves_outer_wrapper_and_other_hook_flags()
    {
        var home = TempHome();
        Directory.CreateDirectory(Path.Combine(home, ".codex"));
        var wrapped = "notify = [\"wrapper.exe\", \"turn-ended\", \"--previous-notify\", \"[\\\"C:/Mochinotch.exe\\\",\\\"--hook\\\"]\"]\n";
        File.WriteAllText(Path.Combine(home, ".codex", "config.toml"), wrapped);
        HookInstaller.Install(home, "C:/Mochinotch.exe", [HookTool.Codex]);
        Assert.Equal(wrapped, File.ReadAllText(Path.Combine(home, ".codex", "config.toml")));

        var home2 = TempHome();
        Directory.CreateDirectory(Path.Combine(home2, ".codex"));
        File.WriteAllText(Path.Combine(home2, ".codex", "config.toml"), "notify = [\"other-tool.exe\", \"--hook\"]\n");
        HookInstaller.Install(home2, "C:/Mochinotch.exe", [HookTool.Codex]);
        var chained = File.ReadAllText(Path.Combine(home2, ".codex", "config.toml"));
        Assert.Contains("--chain", chained);
        Assert.Contains("other-tool.exe", chained);
    }

    [Fact]
    public void Codex_install_handles_table_non_array_notify_and_cleans_legacy_permission_hook()
    {
        var home = TempHome();
        var codexDir = Path.Combine(home, ".codex");
        Directory.CreateDirectory(codexDir);
        File.WriteAllText(Path.Combine(codexDir, "config.toml"), "[plugins.demo]\nnotify = true\n");
        File.WriteAllText(
            Path.Combine(codexDir, "hooks.json"),
            """
            {
              "hooks": {
                "PermissionRequest": [
                  { "hooks": [{ "type": "command", "command": "C:/Mochinotch.exe --hook --source codex" }] },
                  { "hooks": [{ "type": "command", "command": "other-hook.exe" }] }
                ],
                "Stop": [
                  { "hooks": [{ "type": "command", "command": "keep-stop.exe" }] }
                ]
              }
            }
            """);

        Assert.False(HookInstaller.IsConnected(home, HookTool.Codex, "C:/Mochinotch.exe"));
        var result = HookInstaller.Install(home, "C:/Mochinotch.exe", [HookTool.Codex]);
        Assert.Empty(result.Failures);
        Assert.True(HookInstaller.IsConnected(home, HookTool.Codex, "C:/Mochinotch.exe"));
        var config = File.ReadAllText(Path.Combine(codexDir, "config.toml"));
        Assert.Contains("notify = [\"C:/Mochinotch.exe\"", config);
        Assert.Contains("[plugins.demo]\nnotify = true", config);

        var cleanedHooks = File.ReadAllText(Path.Combine(codexDir, "hooks.json"));
        Assert.DoesNotContain("Mochinotch.exe", cleanedHooks);
        Assert.Contains("other-hook.exe", cleanedHooks);
        Assert.Contains("keep-stop.exe", cleanedHooks);
    }

    [Fact]
    public void Kiro_handles_non_boolean_enabled_field()
    {
        var home = TempHome();
        Directory.CreateDirectory(Path.Combine(home, ".kiro", "hooks"));
        File.WriteAllText(
            Path.Combine(home, ".kiro", "hooks", "mochinotch.json"),
            """{"version":"v1","hooks":[{"trigger":"Stop","enabled":"false","action":{"type":"command","command":"C:/Mochinotch.exe --hook --source kiro"}}]}""");
        var result = HookInstaller.Install(home, "C:/Mochinotch.exe", [HookTool.Kiro]);
        Assert.Empty(result.Failures);
        Assert.True(HookInstaller.IsConnected(home, HookTool.Kiro, "C:/Mochinotch.exe"));
    }

    [Fact]
    public void Antigravity_hook_keeps_other_entries_and_installs_once()
    {
        var home = TempHome();
        var dir = Path.Combine(home, ".gemini", "config");
        Directory.CreateDirectory(dir);
        Directory.CreateDirectory(Path.Combine(home, ".gemini", "antigravity-cli"));
        var path = Path.Combine(dir, "hooks.json");
        File.WriteAllText(path, """{"other-tool":{"Stop":[{"type":"command","command":"other --stop"}]}}""");
        Assert.True(HookInstaller.IsPresent(home, HookTool.Antigravity));
        var first = HookInstaller.Install(home, "C:/Mochinotch.exe", [HookTool.Antigravity]);
        Assert.Empty(first.Failures);
        Assert.Contains(HookTool.Antigravity, first.Changed);
        Assert.True(HookInstaller.IsConnected(home, HookTool.Antigravity, "C:/Mochinotch.exe"));
        var text = File.ReadAllText(path);
        Assert.Contains("other --stop", text);
        Assert.Contains("C:/Mochinotch.exe --hook --source antigravity", text);
        var second = HookInstaller.Install(home, "C:/Mochinotch.exe", [HookTool.Antigravity]);
        Assert.Empty(second.Changed);
        Assert.Equal(text, File.ReadAllText(path));
    }

    [Fact]
    public void Antigravity_disabled_entry_is_not_connected_or_reenabled()
    {
        var home = TempHome();
        var dir = Path.Combine(home, ".gemini", "config");
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, "hooks.json");
        File.WriteAllText(path, """{"mochinotch":{"enabled":false,"Stop":[{"type":"command","command":"C:/Mochinotch.exe --hook --source antigravity"}]}}""");
        Assert.False(HookInstaller.IsConnected(home, HookTool.Antigravity, "C:/Mochinotch.exe"));
        HookInstaller.Install(home, "C:/Mochinotch.exe", [HookTool.Antigravity]);
        Assert.Contains("\"enabled\": false", File.ReadAllText(path));
    }

    static string TempHome()
    {
        var path = Path.Combine(Path.GetTempPath(), "mochinotch-win-" + Guid.NewGuid().ToString("n"));
        Directory.CreateDirectory(path);
        return path;
    }
}

public class EventServerTests
{
    [Fact]
    public async Task Local_event_requires_the_token()
    {
        var previous = EventToken.StoragePath;
        var home = Path.Combine(Path.GetTempPath(), "mochinotch-token-" + Guid.NewGuid().ToString("n"));
        Directory.CreateDirectory(home);
        EventToken.StoragePath = Path.Combine(home, "event.token");
        var port = FreePort();
        using var server = new EventServer(port);
        IncomingEvent? got = null;
        server.OnEvent += incoming => got = incoming;
        server.Start();
        Assert.Null(server.Failure);
        var token = EventToken.Current();
        Assert.False(string.IsNullOrEmpty(token));
        using var client = new HttpClient();
        var denied = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{port}/event")
        {
            Content = new StringContent("""{"tool":"cursor","kind":"completed"}""", Encoding.UTF8, "application/json"),
        };
        denied.Headers.TryAddWithoutValidation(EventEndpoint.Header, "nope");
        var deniedResponse = await client.SendAsync(denied);
        Assert.Equal(HttpStatusCode.Unauthorized, deniedResponse.StatusCode);
        var allowed = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{port}/event")
        {
            Content = new StringContent("""{"tool":"cursor","kind":"completed","title":"done"}""", Encoding.UTF8, "application/json"),
        };
        allowed.Headers.TryAddWithoutValidation(EventEndpoint.Header, token);
        var allowedResponse = await client.SendAsync(allowed);
        Assert.Equal(HttpStatusCode.NoContent, allowedResponse.StatusCode);
        var until = DateTime.UtcNow.AddSeconds(2);
        while (got == null && DateTime.UtcNow < until) await Task.Delay(20);
        Assert.Equal("cursor", got?.Tool);
        Assert.Equal("completed", got?.Kind);
        EventToken.StoragePath = previous;
    }

    static int FreePort()
    {
        var listener = new System.Net.Sockets.TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        listener.Stop();
        return port;
    }
}

public class CliAndUpdateOverlayTests
{
    [Fact]
    public void Terminal_bundle_detects_windows_terminal_and_vscode()
    {
        Assert.Equal("win:WindowsTerminal", HookRelay.TerminalBundle(new Dictionary<string, string> { ["WT_SESSION"] = "abc" }));
        Assert.Equal("win:Code", HookRelay.TerminalBundle(new Dictionary<string, string> { ["TERM_PROGRAM"] = "vscode" }));
        Assert.Equal("WindowsTerminal", ForegroundAgent.ParseTargetProcess("win:WindowsTerminal"));
    }

    [Fact]
    public void Cli_agent_note_clears_when_its_terminal_is_focused()
    {
        var model = new IslandModel(persist: false);
        model.Ingest(new IncomingEvent { Tool = "claude", Kind = "completed", BundleID = "win:WindowsTerminal", Detail = "repo" }, 0);
        var toast = Assert.Single(model.Toasts(0));
        Assert.Equal("WindowsTerminal", toast.TargetProcess);
        model.NoteForeground(null, "WindowsTerminal", 2);
        Assert.Empty(model.Toasts(2));
    }

    [Fact]
    public void Update_toast_stays_until_dismissed_and_yields_to_agent_work()
    {
        var model = new IslandModel(persist: false);
        model.AnnounceUpdate("1.2.0", 0);
        var first = Assert.Single(model.Toasts(10));
        Assert.True(first.IsUpdate);
        Assert.Equal("1.2.0", first.UpdateVersion);

        // 작업 완료가 오면 완료가 먼저 보이고, 확인한 뒤 다시 업데이트가 남는다.
        model.Ingest(new IncomingEvent { Tool = "cursor", Kind = "completed" }, 12);
        var toasts = model.Toasts(12);
        Assert.Equal(2, toasts.Count);
        Assert.False(toasts[0].IsUpdate);
        Assert.True(toasts[1].IsUpdate);

        // 클릭해 확인하면 같은 버전 업데이트는 다시 안 뜬다.
        model.DismissUpdate(15);
        model.AnnounceUpdate("1.2.0", 16);
        Assert.DoesNotContain(model.Toasts(16), note => note.IsUpdate);
    }

    [Fact]
    public void Release_notes_parse_and_round_trip_only_for_matching_version()
    {
        var blocks = ReleaseNoteBlock.Parse("""
            요약 문단입니다.

            ### 바뀐 점

            - 첫 번째 항목
              이어지는 줄
            - 두 번째 항목

            | 파일 | SHA-256 |
            | --- | --- |
            | a.exe | `abc` |
            """);
        Assert.Equal(4, blocks.Count);
        Assert.Equal(new ReleaseNoteBlock(ReleaseNoteKind.Paragraph, "요약 문단입니다."), blocks[0]);
        Assert.Equal(new ReleaseNoteBlock(ReleaseNoteKind.Heading, "바뀐 점"), blocks[1]);
        Assert.Equal(new ReleaseNoteBlock(ReleaseNoteKind.Bullet, "첫 번째 항목 이어지는 줄"), blocks[2]);
        Assert.Equal(new ReleaseNoteBlock(ReleaseNoteKind.Bullet, "두 번째 항목"), blocks[3]);

        var previous = PendingReleaseNotes.PathName;
        var temp = Path.Combine(Path.GetTempPath(), "mochinotch-notes-" + Guid.NewGuid().ToString("n"), "pending.json");
        try
        {
            PendingReleaseNotes.PathName = temp;
            var release = new WinRelease("1.2.0", "https://github.com/sleeeppy/mochinotch/releases/tag/v1.2.0", null, null, null, "### 새 기능\n- 테스트");
            PendingReleaseNotes.Save(release, "1.1.3");
            var loaded = PendingReleaseNotes.TakeFor("1.2.0");
            Assert.NotNull(loaded);
            Assert.Equal("1.1.3", loaded!.Previous);
            Assert.Equal("1.2.0", loaded.Version);
            Assert.Contains("테스트", loaded.Body);
            Assert.Null(PendingReleaseNotes.TakeFor("1.2.0"));
        }
        finally
        {
            PendingReleaseNotes.PathName = previous;
            try { Directory.Delete(Path.GetDirectoryName(temp)!, true); } catch { }
        }
    }

    [Fact]
    public void Releases_list_picks_latest_windows_package_and_skips_mac_tags()
    {
        var json = """
            [
              {
                "tag_name": "mac-v2.0.0",
                "html_url": "https://github.com/sleeeppy/mochinotch/releases/tag/mac-v2.0.0",
                "assets": [
                  { "name": "Mochinotch-2.0.0.dmg", "url": "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/1" }
                ]
              },
              {
                "tag_name": "win-v1.3.0",
                "prerelease": true,
                "html_url": "https://github.com/sleeeppy/mochinotch/releases/tag/win-v1.3.0",
                "assets": [
                  { "name": "Mochinotch-win-x64-setup.exe", "url": "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/2" }
                ]
              },
              {
                "tag_name": "win-v1.2.0",
                "html_url": "https://github.com/sleeeppy/mochinotch/releases/tag/win-v1.2.0",
                "body": "### 새 기능\n- CLI 지원",
                "assets": [
                  { "name": "Mochinotch-win-x64-setup.exe", "url": "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/3" }
                ]
              },
              {
                "tag_name": "v1.1.3",
                "html_url": "https://github.com/sleeeppy/mochinotch/releases/tag/v1.1.3",
                "assets": [
                  { "name": "Mochinotch-win-x64-setup.exe", "url": "https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/4" }
                ]
              }
            ]
            """;

        var chosen = WinUpdate.FromReleases(json, "1.1.3", arm: false, installed: true);
        Assert.NotNull(chosen);
        Assert.Equal("1.2.0", chosen!.Version);
        Assert.Equal("https://api.github.com/repos/sleeeppy/mochinotch/releases/assets/3", chosen.Download);
        Assert.Contains("CLI 지원", chosen.Notes);

        // 이미 1.2.0이면 mac-v2.0.0이 있어도 업데이트가 뜨지 않는다.
        Assert.Null(WinUpdate.FromReleases(json, "1.2.0", arm: false, installed: true));
    }
}

public class ActiveScreenTests
{
    static readonly ScreenSpan Primary = new("primary", 0, 0, 1920, 1080);
    static readonly ScreenSpan Side = new("side", 1920, 0, 2560, 1440);
    static readonly ScreenSpan[] Screens = [Primary, Side];

    [Fact]
    public void Cursor_screen_wins_over_the_foreground_window()
    {
        var picked = ActiveScreen.Pick(Screens, true, 2100, 40, true, 100, 100, "primary");
        Assert.Equal("side", picked?.Id);
    }

    [Fact]
    public void Foreground_window_is_used_when_the_cursor_is_offscreen()
    {
        var picked = ActiveScreen.Pick(Screens, true, 3000, -80, true, 400, 200, "primary");
        Assert.Equal("primary", picked?.Id);
    }

    [Fact]
    public void Offscreen_cursor_without_a_window_uses_the_nearest_screen()
    {
        var picked = ActiveScreen.Pick(Screens, true, -40, 20, false, 0, 0, "side");
        Assert.Equal("primary", picked?.Id);
    }

    [Fact]
    public void Without_a_pointer_it_uses_the_primary_id()
    {
        var picked = ActiveScreen.Pick(Screens, false, 0, 0, false, 0, 0, "side");
        Assert.Equal("side", picked?.Id);
        Assert.Null(ActiveScreen.Pick([], false, 0, 0, false, 0, 0, "side"));
    }
}
