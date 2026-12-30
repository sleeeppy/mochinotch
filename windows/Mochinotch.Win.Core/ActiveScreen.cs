namespace Mochinotch.Win;

/// <summary>
/// 알림 알약을 띄울 모니터. 커서가 올라간 화면, 아니면 앞 창이 있는 화면.
/// 좌표는 왼쪽 위가 원점이고 아래로 갈수록 커진다.
/// </summary>
public readonly record struct ScreenSpan(string Id, int X, int Y, int Width, int Height)
{
    public bool Contains(int x, int y) =>
        Width > 0 && Height > 0 && x >= X && x < X + Width && y >= Y && y < Y + Height;
}

public static class ActiveScreen
{
    public static ScreenSpan? Pick(
        IReadOnlyList<ScreenSpan> screens,
        bool cursorValid,
        int cursorX,
        int cursorY,
        bool windowValid,
        int windowX,
        int windowY,
        string? primaryId)
    {
        if (screens.Count == 0) return null;
        if (cursorValid)
        {
            foreach (var screen in screens)
                if (screen.Contains(cursorX, cursorY)) return screen;
        }
        if (windowValid)
        {
            foreach (var screen in screens)
                if (screen.Contains(windowX, windowY)) return screen;
        }
        if (cursorValid) return Nearest(screens, cursorX, cursorY);
        if (!string.IsNullOrEmpty(primaryId))
        {
            foreach (var screen in screens)
                if (screen.Id == primaryId) return screen;
        }
        return screens[0];
    }

    static ScreenSpan Nearest(IReadOnlyList<ScreenSpan> screens, int x, int y)
    {
        var best = screens[0];
        var bestDistance = Distance(best, x, y);
        for (var index = 1; index < screens.Count; index++)
        {
            var distance = Distance(screens[index], x, y);
            if (distance < bestDistance)
            {
                best = screens[index];
                bestDistance = distance;
            }
        }
        return best;
    }

    static long Distance(ScreenSpan screen, int x, int y)
    {
        var right = screen.Width > 0 ? screen.X + screen.Width - 1 : screen.X;
        var bottom = screen.Height > 0 ? screen.Y + screen.Height - 1 : screen.Y;
        var clampX = Math.Clamp(x, screen.X, Math.Max(screen.X, right));
        var clampY = Math.Clamp(y, screen.Y, Math.Max(screen.Y, bottom));
        var dx = (long)x - clampX;
        var dy = (long)y - clampY;
        return dx * dx + dy * dy;
    }
}
