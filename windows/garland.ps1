<#
  GARLAND - Christmas lights along the edges of every monitor.

  Easiest start:   garland.cmd            (same folder; takes the same words)
  Help:            garland.cmd help

  Installs nothing, needs no admin rights, never goes online. All the code is in this file.
  Settings and log: %LOCALAPPDATA%\Garland
#>
$ErrorActionPreference = 'Stop'
$dataDir = if ($env:GARLAND_HOME) { $env:GARLAND_HOME } else { Join-Path $env:LOCALAPPDATA 'Garland' }
$logFile = Join-Path $dataDir 'garland.log'
$setFile = Join-Path $dataDir 'settings.txt'
[void][IO.Directory]::CreateDirectory($dataDir)

$help = @"
Garland: Christmas lights along the edges of every monitor.

  garland [start]      hang it up (if it is already up: open the control box)
  garland stop         take it down
  garland panel        open the control box
  garland status       is it up?

Options, together with start or on their own while it is up:
  --style       classic | swags | icicles | frame
  --mode        all | wave | chase | blend | flash | fade | twinkle | steady
  --colors      multi | warm | cool | redgreen | red | blue | pink | #RRGGBB
  --speed --brightness --size        0..100
  --density --length --spread        0..100, remembered for each style
  --lang        auto | en | ru | uk

Example:  garland --style icicles --colors warm --mode twinkle --length 60
"@
$words = @{
    style  = 'classic', 'swags', 'icicles', 'frame'
    mode   = 'all', 'wave', 'chase', 'blend', 'flash', 'fade', 'twinkle', 'steady'
    colors = 'multi', 'warm', 'cool', 'redgreen', 'red', 'blue', 'pink'
    lang   = 'auto', 'en', 'ru', 'uk'
}

# ---------- command line ----------
$command = 'start'; $change = [ordered]@{}; $shape = [ordered]@{}; $shot = ''; $testSeconds = 0; $run = $false
function Stop-Usage([string]$text) { Write-Host "garland: $text`nTry: garland help"; exit 2 }
for ($i = 0; $i -lt $args.Count; $i++) {
    $a = [string]$args[$i]
    if ($a -notmatch '^-') {
        if ($a -notin 'start', 'stop', 'panel', 'status', 'help') { Stop-Usage "unknown command '$a'" }
        $command = $a.ToLower(); continue
    }
    $name = $a.TrimStart('-').ToLower(); $value = $null
    if ($name -match '^([a-z-]+)=(.*)$') { $name = $Matches[1]; $value = $Matches[2] }
    if ($name -in 'h', 'help', '?') { $command = 'help'; continue }
    if ($name -in 'stop', 'panel', 'status') { $command = $name; continue }
    if ($name -eq 'run') { $run = $true; continue }              # internal: the hidden process that owns the windows
    if ($null -eq $value) { $i++; if ($i -ge $args.Count) { Stop-Usage "--$name needs a value" }; $value = [string]$args[$i] }
    if ($name -eq 'shot') { $shot = $value; continue }           # diagnostics: draw pictures into this folder and exit
    if ($name -eq 'test-seconds') { $testSeconds = [int]$value; continue }
    if ($name -eq 'colors' -and $value -match '^#?([0-9a-fA-F]{6})$') {
        $change['palette'] = 7; $change['custom'] = [Convert]::ToInt32($Matches[1], 16); continue
    }
    if ($words.ContainsKey($name)) {
        $n = [array]::IndexOf([string[]]$words[$name], $value.ToLower())
        if ($n -lt 0) { Stop-Usage "--$name is one of: $($words[$name] -join ', ')" }
        $change[$(if ($name -eq 'colors') { 'palette' } else { $name })] = $n; continue
    }
    if ($name -in 'speed', 'brightness', 'size', 'density', 'length', 'spread') {
        $n = 0; if (-not [int]::TryParse($value, [ref]$n) -or $n -lt 0 -or $n -gt 100) { Stop-Usage "--$name is a number from 0 to 100" }
        $v = ($n / 100).ToString([Globalization.CultureInfo]::InvariantCulture)
        if ($name -in 'density', 'length', 'spread') { $shape[$name] = $v } else { $change[$name] = $v }
        continue
    }
    Stop-Usage "unknown option '--$name'"
}
if ($command -eq 'help') { $help; exit 0 }

function Save-Change {
    if ($change.Count + $shape.Count -eq 0) { return $false }
    $all = [ordered]@{}
    if (Test-Path $setFile) { foreach ($line in [IO.File]::ReadAllLines($setFile)) { $k, $v = $line -split '=', 2; if ($k) { $all[$k] = $v } } }
    foreach ($k in $change.Keys) { $all[$k] = $change[$k] }
    $style = if ($all.Contains('style')) { $all['style'] } else { 0 }
    foreach ($k in $shape.Keys) { $all["$k$style"] = $shape[$k] }
    [IO.File]::WriteAllLines($setFile, [string[]]($all.Keys | ForEach-Object { "$_=$($all[$_])" }))
    return $true
}
function Open-Signal([string]$name) {
    $created = $false
    $kind = if ($name -eq 'Ready') { 'ManualReset' } else { 'AutoReset' }       # "ready" stays on while the garland is up
    New-Object Threading.EventWaitHandle($false, [Threading.EventResetMode]$kind, "Local\Garland.$name", [ref]$created)
}
function Test-Running {
    $m = $null
    $there = [Threading.Mutex]::TryOpenExisting('Local\Garland.Instance', [ref]$m)
    if ($there) { $m.Dispose() }
    $there
}

# ---------- launcher: starts the hidden process and reports what happened ----------
if (-not $run -and -not $shot) {
    $up = Test-Running
    if ($command -eq 'status') { if ($up) { 'The garland is up.' } else { 'The garland is down.' }; exit 0 }
    if ($command -eq 'stop') {
        if (-not $up) { 'The garland is not up.'; exit 0 }
        [void](Open-Signal 'Quit').Set()
        for ($i = 0; $i -lt 50 -and (Test-Running); $i++) { Start-Sleep -Milliseconds 100 }     # the lights fade out first
        if (Test-Running) { Write-Host "The garland does not answer. Details: $logFile"; exit 1 }
        'The garland is taken down.'
        exit 0
    }
    $changed = Save-Change
    if ($up) {
        if ($changed) { [void](Open-Signal 'Reload').Set(); 'Done.' }
        if (-not $changed -or $command -eq 'panel') { [void](Open-Signal 'Panel').Set(); 'The garland is up, opening the control box.' }
        exit 0
    }
    $ready = Open-Signal 'Ready'
    $a = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" --run"
    if ($testSeconds) { $a += " --test-seconds $testSeconds" }
    $p = Start-Process "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $a -WindowStyle Hidden -PassThru
    for ($i = 0; $i -lt 150; $i++) {
        if ($ready.WaitOne(200)) {
            'The garland is up. Settings: click the bulb icon in the tray (it may hide under the ^ arrow).'
            if ($command -eq 'panel') { [void](Open-Signal 'Panel').Set() }
            exit 0
        }
        if ($p.HasExited -and -not (Test-Running)) { break }      # started twice: wait for the first one
    }
    Write-Host "The garland did not start. Details: $logFile"
    exit 1
}

$source = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace Garland
{
    // ------------------------------------------------------------------ Win32
    static class Native
    {
        [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
        [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int W, H; }
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
        [StructLayout(LayoutKind.Sequential, Pack = 1)] public struct BLEND { public byte Op, Flags, Alpha, Format; }
        [StructLayout(LayoutKind.Sequential)] public struct BITMAPINFO
        {
            public int Size, Width, Height; public short Planes, BitCount;
            public int Compression, SizeImage, XPels, YPels, ClrUsed, ClrImportant, Colors;
        }
        [StructLayout(LayoutKind.Sequential)] public struct MONITORINFO { public int Size; public RECT Monitor, Work; public int Flags; }
        public delegate bool MonitorProc(IntPtr mon, IntPtr dc, IntPtr rect, IntPtr data);
        public delegate bool WindowProc(IntPtr wnd, IntPtr data);

        [DllImport("user32.dll", SetLastError = true)] public static extern bool UpdateLayeredWindow(IntPtr wnd, IntPtr dst, ref POINT pos, ref SIZE size, IntPtr src, ref POINT srcPos, int key, ref BLEND blend, int flags);
        [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr wnd);
        [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr wnd, IntPtr dc);
        [DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleDC(IntPtr dc);
        [DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr dc);
        [DllImport("gdi32.dll")] public static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
        [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr obj);
        [DllImport("gdi32.dll")] public static extern IntPtr CreateDIBSection(IntPtr dc, ref BITMAPINFO bmi, int usage, out IntPtr bits, IntPtr section, int offset);
        [DllImport("user32.dll")] public static extern bool EnumDisplayMonitors(IntPtr dc, IntPtr clip, MonitorProc proc, IntPtr data);
        [DllImport("user32.dll")] public static extern bool GetMonitorInfo(IntPtr mon, ref MONITORINFO info);
        [DllImport("user32.dll")] public static extern IntPtr MonitorFromPoint(POINT p, int flags);
        [DllImport("shcore.dll")] public static extern int GetDpiForMonitor(IntPtr mon, int type, out int x, out int y);
        [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
        [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
        [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr wnd, IntPtr after, int x, int y, int w, int h, int flags);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr wnd, int cmd);
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr wnd);
        [DllImport("user32.dll")] public static extern bool EnumWindows(WindowProc proc, IntPtr data);
        [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr wnd);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr wnd);
        [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr wnd);
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr wnd, out RECT r);
        [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr wnd, int index);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr wnd, StringBuilder name, int max);
        [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr wnd, int attr, out int value, int size);
        [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);

        public static void EnableDpi()
        {
            IntPtr perMonitorV2 = new IntPtr(-4);
            try { SetProcessDpiAwarenessContext(perMonitorV2); } catch (EntryPointNotFoundException) { }
            try { SetThreadDpiAwarenessContext(perMonitorV2); } catch (EntryPointNotFoundException) { }
        }
    }

    // ---------------------------------------------------------------- monitors
    struct Mon
    {
        public Rectangle Bounds, Work; public float Scale;

        public static List<Mon> All()
        {
            var list = new List<Mon>();
            Native.EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate(IntPtr h, IntPtr dc, IntPtr r, IntPtr d) { list.Add(From(h)); return true; }, IntPtr.Zero);
            list.Sort(delegate(Mon a, Mon b) { return a.Bounds.X != b.Bounds.X ? a.Bounds.X.CompareTo(b.Bounds.X) : a.Bounds.Y.CompareTo(b.Bounds.Y); });
            return list;
        }
        public static Mon At(Point p)
        {
            Native.POINT q; q.X = p.X; q.Y = p.Y;
            return From(Native.MonitorFromPoint(q, 2));
        }
        static Mon From(IntPtr h)
        {
            var mi = new Native.MONITORINFO(); mi.Size = Marshal.SizeOf(mi);
            Native.GetMonitorInfo(h, ref mi);
            int dx = 96, dy = 96;
            try { if (Native.GetDpiForMonitor(h, 0, out dx, out dy) != 0) dx = 96; } catch (DllNotFoundException) { }
            Mon m;
            m.Bounds = Rectangle.FromLTRB(mi.Monitor.L, mi.Monitor.T, mi.Monitor.R, mi.Monitor.B);
            m.Work = Rectangle.FromLTRB(mi.Work.L, mi.Work.T, mi.Work.R, mi.Work.B);
            m.Scale = dx / 96f;
            return m;
        }
        public override string ToString() { return Bounds + " work " + Work + " x" + Scale.ToString("0.##", CultureInfo.InvariantCulture); }
    }

    // ------------------------------------------------------- words on the box
    static class T
    {
        static readonly string[][] Words = {
            new string[] { "All in turn", "Wave", "Chase", "Blend", "Flash", "Fade", "Twinkle", "Steady",
                "Classic", "Swags", "Icicles", "Frame", "Multicolour", "Warm white", "Cool white", "Red and green", "Red", "Blue", "Pink and violet", "Your own colour",
                "Speed", "Brightness", "Bulb size", "Density", "Length", "Spread", "Start with Windows", "Take down", "Pull the plug", "Plug it in", "Next mode",
                "Garland", "Garland (unplugged)", "The garland broke:", "Details:", "Could not change the autostart:" },
            new string[] { "Всё по очереди", "Волна", "Бегущие огни", "Перелив", "Вспышки", "Затухание", "Мерцание", "Постоянный",
                "Классика", "Дуги", "Сосульки", "Рамка", "Разноцветная", "Тёплый свет", "Холодный свет", "Красно-зелёная", "Красная", "Синяя", "Розово-сиреневая", "Свой цвет",
                "Скорость", "Яркость", "Размер", "Плотность", "Длина", "Разброс", "Автозапуск", "Снять гирлянду", "Выдернуть вилку", "Воткнуть вилку", "Следующий режим",
                "Гирлянда", "Гирлянда (выключена)", "Гирлянда сломалась:", "Подробности:", "Не получилось изменить автозапуск:" },
            new string[] { "Усе по черзі", "Хвиля", "Біжучі вогні", "Перелив", "Спалахи", "Згасання", "Мерехтіння", "Постійний",
                "Класика", "Дуги", "Бурульки", "Рамка", "Різнобарвна", "Тепле світло", "Холодне світло", "Червоно-зелена", "Червона", "Синя", "Рожево-бузкова", "Свій колір",
                "Швидкість", "Яскравість", "Розмір", "Щільність", "Довжина", "Розкид", "Автозапуск", "Зняти гірлянду", "Витягти вилку", "Увімкнути вилку", "Наступний режим",
                "Гірлянда", "Гірлянда (вимкнена)", "Гірлянда зламалася:", "Подробиці:", "Не вдалося змінити автозапуск:" } };
        static int lang;
        public static void Use(int choice)
        {
            string ui = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName;
            lang = choice > 0 ? choice - 1 : ui == "ru" ? 1 : ui == "uk" ? 2 : 0;
        }
        static string W(int i) { return Words[lang][i]; }
        public static string Mode(int i) { return W(i); }
        public static string Style(int i) { return W(8 + i); }
        public static string Palette(int i) { return W(12 + i); }
        public static string Slider(int i) { return W(20 + i); }
        public static string Auto { get { return W(26); } }
        public static string Exit { get { return W(27); } }
        public static string Pull { get { return W(28); } }
        public static string PlugIn { get { return W(29); } }
        public static string Next { get { return W(30); } }
        public static string Name { get { return W(31); } }
        public static string NameOff { get { return W(32); } }
        public static string Broke { get { return W(33); } }
        public static string Details { get { return W(34); } }
        public static string NoAuto { get { return W(35); } }
    }

    // ---------------------------------------------------------------- settings
    class Settings
    {
        public const int Modes = 8, Styles = 4, Palettes = 8;
        static readonly string[] Units = { "speed", "brightness", "size" }, ShapeNames = { "density", "length", "spread" };
        public int Mode, Palette, Style, Lang;
        public float[] Common = { 0.5f, 1f, 0.4f };                  // speed, brightness, size
        public float[][] Shape = {                                   // density, length, spread of every style
            new float[] { 0.6f, 0.45f, 0.4f }, new float[] { 0.45f, 0.35f, 0.45f },
            new float[] { 0.6f, 0.35f, 0.7f }, new float[] { 0.6f, 0.92f, 0.4f } };
        public bool On = true;
        public Color Custom = Color.FromArgb(0, 230, 190);
        string file;

        public static Settings Load(string file) { var s = new Settings(); s.file = file; s.Read(); return s; }
        public void Read()
        {
            if (file == null || !File.Exists(file)) return;
            foreach (string line in File.ReadAllLines(file))
            {
                int eq = line.IndexOf('='); if (eq < 0) continue;
                string k = line.Substring(0, eq).Trim(), v = line.Substring(eq + 1).Trim();
                float f; if (!float.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out f) || float.IsNaN(f)) continue;
                if (k == "mode") Mode = Pick(f, Modes);
                else if (k == "palette") Palette = Pick(f, Palettes);
                else if (k == "style") Style = Pick(f, Styles);
                else if (k == "lang") Lang = Pick(f, 4);
                else if (k == "custom") Custom = Color.FromArgb(255, Color.FromArgb((int)Math.Max(0, Math.Min(0xFFFFFF, (double)f))));
                float unit = Math.Max(0, Math.Min(1, f));
                for (int i = 0; i < 3; i++)
                {
                    if (k == Units[i]) Common[i] = unit;
                    for (int st = 0; st < Styles; st++) if (k == ShapeNames[i] + st) Shape[st][i] = unit;
                }
            }
        }
        static int Pick(float f, int n) { return (int)Math.Max(0, Math.Min(n - 1, f)); }
        public void Save()
        {
            if (file == null) return;
            var c = CultureInfo.InvariantCulture; var o = new List<string>();
            o.Add("mode=" + Mode); o.Add("palette=" + Palette); o.Add("style=" + Style); o.Add("lang=" + Lang); o.Add("custom=" + (Custom.ToArgb() & 0xFFFFFF));
            for (int i = 0; i < 3; i++) o.Add(Units[i] + "=" + Common[i].ToString(c));
            for (int st = 0; st < Styles; st++) for (int i = 0; i < 3; i++) o.Add(ShapeNames[i] + st + "=" + Shape[st][i].ToString(c));
            try { File.WriteAllLines(file, o.ToArray()); }
            catch (IOException e) { App.Log("settings not saved: " + e.Message); }
        }
        public float GetSlider(int i) { return i < 3 ? Common[i] : Shape[Style][i - 3]; }
        public void SetSlider(int i, float v) { if (i < 3) Common[i] = v; else Shape[Style][i - 3] = v; }
        public float BulbScale { get { return 0.7f + 0.8f * Common[2]; } }
        public float Tempo { get { return 0.25f * (float)Math.Pow(12, Common[0]); } }
        public float Gain { get { return 0.15f + 0.85f * Common[1]; } }
    }

    // ------------------------------------------------- what every bulb does now
    class Lights
    {
        static readonly int[][] Palettes = {
            new int[] { 0xFF2414, 0xFFA010, 0x12DC40, 0x2A5CFF },
            new int[] { 0xFFB040, 0xFFC468 },
            new int[] { 0xD4E6FF, 0x9CC6FF },
            new int[] { 0xFF2414, 0x12DC40 },
            new int[] { 0xFF1E12, 0xFF4A24 },
            new int[] { 0x1C48FF, 0x18A8FF },
            new int[] { 0xFF3C9C, 0x9440FF } };

        readonly Settings set;
        double phase;                       // grows with the tempo, so moving the slider never makes the lights jump
        double showTime;                    // for "all in turn"
        float[] level = new float[0];

        public Lights(Settings s) { set = s; }

        public static Color[] PaletteOf(Settings s, int index)
        {
            if (index >= Palettes.Length) return new Color[] { s.Custom, Mix(s.Custom, Color.White, 0.3f) };
            var r = new Color[Palettes[index].Length];
            for (int i = 0; i < r.Length; i++) r[i] = Color.FromArgb(255, Color.FromArgb(Palettes[index][i]));
            return r;
        }
        public static Color Mix(Color a, Color b, float t)
        {
            return Color.FromArgb((int)(a.R + (b.R - a.R) * t), (int)(a.G + (b.G - a.G) * t), (int)(a.B + (b.B - a.B) * t));
        }

        // Returns true when at least one bulb changed.
        public bool Step(float dt, int count)
        {
            phase += dt * set.Tempo; showTime += dt;
            if (level.Length != count) Array.Resize(ref level, count);
            float up = 1 - (float)Math.Exp(-dt / 0.045f), down = 1 - (float)Math.Exp(-dt / 0.13f);  // a filament warms up faster than it cools
            bool changed = false;
            for (int i = 0; i < count; i++)
            {
                float want = set.On ? Target(i) * set.Gain : 0, d = want - level[i];
                if (Math.Abs(d) < 0.002f) { if (d != 0) { level[i] = want; changed = true; } continue; }
                level[i] += d * (d > 0 ? up : down); changed = true;
            }
            return changed || (set.On && ActiveMode == 3);
        }
        public float Level(int i) { return i < level.Length ? level[i] : 0; }

        const double ShowSeconds = 14;
        int ActiveMode { get { return set.Mode != 0 ? set.Mode : 1 + (int)(showTime / ShowSeconds) % 6; } }

        float Target(int i)
        {
            double t = phase; double v;
            switch (ActiveMode)
            {
                case 1: v = 0.08 + 0.92 * Math.Pow(0.5 + 0.5 * Math.Sin(i * 0.42 - t * 3.2), 1.6); break;
                case 2: { double p = Mod(i - t * 3.4, 4); double d = Math.Min(p, 4 - p); v = 0.05 + 0.95 * Smooth(1.25 - d); break; }
                case 4:
                    {   // two halves take turns with a double flash; the rate is capped below 3 flashes a second
                        double p = Mod(phase * 0.42 + (i & 1) * 0.5, 1);
                        v = (p < 0.13 || (p > 0.22 && p < 0.35)) ? 1 : 0.04; break;
                    }
                case 5: v = 0.02 + 0.98 * Math.Pow(0.5 - 0.5 * Math.Cos(t * 1.7), 1.3); break;
                case 6:
                    {
                        double period = 1.3 + 2.6 * Hash(i, 1), k = t / period + Hash(i, 2);
                        double p = k - Math.Floor(k), strength = 0.45 + 0.55 * Hash(i, (int)Math.Floor(k) + 7);
                        v = 0.13 + 0.87 * strength * (p < 0.06 ? p / 0.06 : Math.Exp(-(p - 0.06) * 5)); break;
                    }
                default: v = 1; break;
            }
            if (set.Mode == 0)
            {   // dip between two programs
                double p = Mod(showTime, ShowSeconds);
                v *= Smooth(Math.Min(p, ShowSeconds - p) / 0.5);
            }
            return (float)v;
        }
        public Color ColorOf(int i, Color[] pal)
        {
            if (ActiveMode != 3) return pal[i % pal.Length];
            double p = Mod(i * 0.16 - phase * 0.9, pal.Length); int a = (int)p % pal.Length;
            return Mix(pal[a], pal[(a + 1) % pal.Length], (float)Smooth(p - Math.Floor(p)));
        }
        static double Mod(double a, double b) { double r = a % b; return r < 0 ? r + b : r; }
        static double Smooth(double x) { x = Math.Max(0, Math.Min(1, x)); return x * x * (3 - 2 * x); }
        public static double Hash(int i, int salt)
        {
            unchecked
            {
                uint h = (uint)i * 374761393u + (uint)salt * 668265263u; h = (h ^ (h >> 13)) * 1274126177u;
                return ((h ^ (h >> 16)) & 0xFFFFFF) / 16777216.0;
            }
        }
    }

    // ------------------------------- a 32-bit premultiplied picture for a window
    unsafe class Surface : IDisposable
    {
        public readonly int W, H; public readonly int* Bits;
        IntPtr dc, bmp, old;
        public Surface(int w, int h)
        {
            W = w; H = h;
            var bi = new Native.BITMAPINFO(); bi.Size = 40; bi.Width = w; bi.Height = -h; bi.Planes = 1; bi.BitCount = 32;
            IntPtr p; dc = Native.CreateCompatibleDC(IntPtr.Zero);
            bmp = Native.CreateDIBSection(dc, ref bi, 0, out p, IntPtr.Zero, 0);
            if (bmp == IntPtr.Zero) throw new InvalidOperationException("CreateDIBSection failed: " + w + "x" + h);
            old = Native.SelectObject(dc, bmp); Bits = (int*)p;
        }
        public Bitmap View() { return new Bitmap(W, H, W * 4, PixelFormat.Format32bppPArgb, (IntPtr)Bits); }
        public bool Push(IntPtr wnd, int x, int y)
        {
            Native.POINT pos, zero; pos.X = x; pos.Y = y; zero.X = 0; zero.Y = 0;
            Native.SIZE size; size.W = W; size.H = H;
            Native.BLEND b; b.Op = 0; b.Flags = 0; b.Alpha = 255; b.Format = 1;
            return Native.UpdateLayeredWindow(wnd, IntPtr.Zero, ref pos, ref size, dc, ref zero, 0, ref b, 2);
        }
        public void Dispose()
        {
            if (dc == IntPtr.Zero) return;
            Native.SelectObject(dc, old); Native.DeleteObject(bmp); Native.DeleteDC(dc); dc = IntPtr.Zero;
        }
    }

    class LayeredForm : Form
    {
        readonly int ex;
        public LayeredForm(bool clickThrough)
        {
            ex = 0x80000 | 0x8 | 0x80;                          // layered, topmost, tool window
            if (clickThrough) ex |= 0x20 | 0x8000000;           // transparent for the mouse, never active
            FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; StartPosition = FormStartPosition.Manual;
            AutoScaleMode = AutoScaleMode.None;
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams { get { var p = base.CreateParams; p.ExStyle |= ex; return p; } }
    }

    // ---------------------------------------------------- light of a single bulb
    class Sprite
    {
        public int Size, HotX, HotY; public byte[] Tint, White, Alpha, Glass, Shine; public int[] From, To, GlassFrom, GlassTo;
        public const float Mid = 21f, Reach = 39f;                   // from the wire to the middle of the glass; radius of the halo

        // Hot = the point on the wire the bulb hangs from. u = scale in pixels.
        public static Sprite Make(float u, float tilt)
        {
            var s = new Sprite(); float reach = Reach * u, sin = (float)Math.Sin(tilt), cos = (float)Math.Cos(tilt), mid = Mid * u;
            s.Size = (int)Math.Ceiling(reach * 2) + 2; int n = s.Size;
            float cx = n / 2f, cy = n / 2f, near = 14 * u;
            s.HotX = (int)Math.Round(cx + sin * mid); s.HotY = (int)Math.Round(cy - cos * mid);
            s.Tint = new byte[n * n]; s.White = new byte[n * n]; s.Alpha = new byte[n * n]; s.Glass = new byte[n * n]; s.Shine = new byte[n * n];
            s.From = new int[n]; s.To = new int[n]; s.GlassFrom = new int[n]; s.GlassTo = new int[n];
            for (int y = 0; y < n; y++)
            {
                s.From[y] = s.GlassFrom[y] = n;
                for (int x = 0; x < n; x++)
                {
                    float body = 0, core = 0, edge = 0, spec = 0;
                    float dx = x + 0.5f - cx, dy = y + 0.5f - cy, dist = (float)Math.Sqrt(dx * dx + dy * dy);
                    if (dist < near) for (int k = 0; k < 9; k++)
                    {
                        float px = x + (k % 3 + 0.5f) / 3 - s.HotX, py = y + (k / 3 + 0.5f) / 3 - s.HotY;
                        float a = (px * cos + py * sin) / u, v = (-px * sin + py * cos) / u;   // across, along the bulb
                        float t = (v - 10f) / 22f; if (t < 0 || t > 1) continue;
                        float half = Half(t), r = Math.Abs(a) / Math.Max(half, 0.01f); if (r > 1) continue;
                        body++; edge += r * r * r;
                        // the filament: a bright loop on two legs, with a soft cloud around it
                        double fa = Math.Abs(a) - 1.5 + 0.12 * (v - 14) * (v > 14 ? 0.6 : 0);
                        double wire = v > 11 && v < 21 ? Math.Exp(-fa * fa * 2.6) : 0;
                        core += (float)Math.Min(1, 0.45 * wire + Math.Exp(-(a * a) / 7.5 - (v - 19.0) * (v - 19.0) / 34));
                        // reflections: a window on the upper left, light gathered at the lower right rim
                        float sa = (a + half * 0.45f) / 1.0f, sv = (v - 16.5f) / 4.4f, ra = (a - half * 0.62f) / 0.9f, rv = (v - 22f) / 4.5f;
                        spec += (float)(Math.Exp(-(sa * sa + sv * sv * sv * sv) * 1.5) + 0.42 * Math.Exp(-(ra * ra + rv * rv)));
                    }
                    body /= 9; core /= 9; edge /= 9; spec /= 9;
                    float fall = Math.Max(0, 1 - dist / reach), glow = 0.72f * fall * fall * fall + 0.10f * fall * fall, g = glow * (1 - body);
                    int o = y * n + x;
                    s.Tint[o] = B(g + body * (1 - 0.35f * edge)); s.White[o] = B(core * 0.95f + spec * 0.12f);
                    s.Alpha[o] = B(g * 0.62f + body * 0.97f);
                    s.Glass[o] = B(body * (0.50f + 0.42f * edge)); s.Shine[o] = B(spec * 0.8f);
                    if (s.Alpha[o] > 0 || s.Tint[o] > 0) { if (x < s.From[y]) s.From[y] = x; s.To[y] = x + 1; }
                    if (s.Glass[o] > 0) { if (x < s.GlassFrom[y]) s.GlassFrom[y] = x; s.GlassTo[y] = x + 1; }
                }
            }
            return s;
        }
        static float Half(float t)
        {
            return 6.6f * (float)(Math.Pow(Math.Sin(Math.PI * Math.Pow(t, 0.72)), 0.62) * (1 - 0.22 * t)) + (t < 0.12f ? 2.6f * (1 - t / 0.12f) : 0);
        }
        static byte B(float v) { return (byte)Math.Max(0, Math.Min(255, v * 255 + 0.5f)); }
    }

    // ------------- how the wire hangs: the same maths as Shape in unix/garland.py
    class Shape
    {
        public struct Spot { public float X, Y, Tilt; }
        public List<PointF[]> Wires = new List<PointF[]>(); public List<Spot> Spots = new List<Spot>(); public List<RectangleF> Panes = new List<RectangleF>();
        public float U;                                              // bulb scale in pixels
        const int MaxSpots = 900;
        float W, H, d, l, v; int seed;

        public Shape(int style, float w, float h, float u, float[] p, int seed)
        {
            W = w; H = h; d = p[0]; l = p[1]; v = p[2]; this.seed = seed; U = style == 2 ? u * 0.74f : u;
            if (style == 0) Classic(); else if (style == 1) Swags(); else if (style == 2) Icicles(); else Frame();
        }
        static float Lerp(float a, float b, float t) { return a + (b - a) * t; }
        float Rnd(int i, int salt) { return (float)Lights.Hash(i + seed * 101, salt) - 0.5f; }       // -0.5 .. 0.5
        float Jitter(int i) { return Rnd(i, 5) * 0.42f; }

        // Wire hanging between nails on the top edge, one catenary after another.
        void Hang(List<PointF> path, float x0, float x1, float top, float span, float depth, float uneven, float max)
        {
            int n = Math.Max(1, (int)Math.Round((x1 - x0) / span)); var wd = new float[n]; float sum = 0;
            for (int i = 0; i < n; i++) { wd[i] = 1 + uneven * 1.1f * Rnd(i, 3); sum += wd[i]; }
            float x = x0; double a = 1.4, c = Math.Cosh(a) - 1;
            for (int i = 0; i < n; i++)
            {
                float w = (x1 - x0) * wd[i] / sum, sag = Math.Min(max, depth * (1 + uneven * 1.2f * Rnd(i, 4)));
                int steps = Math.Max(8, (int)((w + 2 * sag) / (4 * U)));
                for (int k = i == 0 ? 0 : 1; k <= steps; k++)
                {
                    float t = k / (float)steps;
                    path.Add(new PointF(x + w * t, top + sag * (float)(1 - (Math.Cosh(a * (2 * t - 1)) - 1) / c)));
                }
                x += w;
            }
        }
        // Evenly spaced points along a wire: x, y and the direction there.
        static List<float[]> Walk(PointF[] p, float gap, float first)
        {
            var r = new List<float[]>(); float next = first, done = 0;
            for (int i = 1; i < p.Length; i++)
            {
                float dx = p[i].X - p[i - 1].X, dy = p[i].Y - p[i - 1].Y, len = (float)Math.Sqrt(dx * dx + dy * dy); if (len <= 0) continue;
                while (next <= done + len) { float t = (next - done) / len; r.Add(new float[] { p[i - 1].X + dx * t, p[i - 1].Y + dy * t, dx / len, dy / len }); next += gap; }
                done += len;
            }
            return r;
        }
        static float Length(PointF[] p)
        {
            double s = 0; for (int i = 1; i < p.Length; i++) s += Math.Sqrt(Math.Pow(p[i].X - p[i - 1].X, 2) + Math.Pow(p[i].Y - p[i - 1].Y, 2)); return (float)s;
        }
        void Add(float x, float y, float tilt) { Spot q; q.X = x; q.Y = y; q.Tilt = tilt; Spots.Add(q); }
        void Beads(PointF[] wire, float gap)
        {
            float len = Length(wire); int n = Math.Max(2, Math.Min(MaxSpots, (int)Math.Round(len / gap))); gap = len / n; int i = 0;
            foreach (float[] q in Walk(wire, gap, gap / 2)) { Add(q[0], q[1], Jitter(i)); i++; }
        }
        float Lowest() { float m = 0; foreach (Spot q in Spots) m = Math.Max(m, q.Y); return m; }
        void TopPane() { Panes.Add(new RectangleF(0, 0, W, Math.Min(H, Lowest() + (Sprite.Mid + Sprite.Reach) * U + 2))); }

        void Classic()
        {
            var p = new List<PointF>(); Hang(p, 0, W, 3 * U, 205 * U, Lerp(4, 26, l) * U, v, H / 3);
            Wires.Add(p.ToArray()); Beads(Wires[0], Lerp(64, 26, d) * U); TopPane();
        }
        void Swags()
        {
            var p = new List<PointF>(); Hang(p, 0, W, 3 * U, Lerp(430, 130, d) * U, Lerp(30, 270, l) * U, v, H * 0.6f);
            Wires.Add(p.ToArray()); Beads(Wires[0], 36 * U); TopPane();
        }
        void Icicles()
        {
            var p = new List<PointF>(); Hang(p, 0, W, 3 * U, 260 * U, 7 * U, v, H / 3); PointF[] top = p.ToArray(); Wires.Add(top);
            float gap = Lerp(125, 38, d) * U, bead = 31 * U, max = Math.Min(H * 0.8f, Lerp(60, 720, l) * U);
            float mean = Math.Max(1, max * (1 - 0.43f * v) / bead); gap = Math.Max(gap, W * mean / MaxSpots);
            int n = Math.Max(2, (int)Math.Round(W / gap)), id = 0; gap = W / n;
            for (int i = 0; i < n; i++)
            {
                float x = (i + 0.5f + 0.5f * v * Rnd(i, 11)) * gap, y = 3 * U;
                for (int k = 1; k < top.Length; k++) if (top[k].X >= x) { float t = (x - top[k - 1].X) / Math.Max(0.001f, top[k].X - top[k - 1].X); y = top[k - 1].Y + (top[k].Y - top[k - 1].Y) * t; break; }
                int beads = Math.Max(1, (int)Math.Round(max * (1 - 0.86f * v * (Rnd(i, 12) + 0.5f)) / bead)); float len = beads * bead, lean = Rnd(i, 13) * 0.05f, wav = Rnd(i, 14) * 9 * U;
                int steps = Math.Max(4, beads * 6); var s = new PointF[steps + 1];
                for (int k = 0; k <= steps; k++) { float q = k / (float)steps * len; s[k] = new PointF(x + lean * q + wav * (float)Math.Sin(q / (70 * U)), y + q); }
                Wires.Add(s); int j = 1; bool side = (i & 1) == 0;
                foreach (float[] q in Walk(s, Length(s) / beads * 0.9999f, Length(s) / beads * 0.9999f))
                {
                    if (j > beads) break;
                    Add(q[0], q[1], j == beads ? Jitter(id) * 0.4f : (side ? 0.72f : -0.72f) + Jitter(id)); side = !side; j++; id++;
                }
            }
            TopPane();
        }
        // One wire: up the left edge, along the top, down the right edge.
        void Frame()
        {
            float x0 = 11 * U, top = 3 * U, r = 16 * U, down = Lerp(0.12f, 1, l) * (H - 40 * U), step = 5 * U, amp = v * 11 * U; var p = new List<PointF>();
            for (float y = down; y > r; y -= step) p.Add(new PointF(x0 + Sway(y, 0, amp, r), y));
            for (int k = 0; k <= 6; k++) { double a = Math.PI / 2 * k / 6; p.Add(new PointF(x0 + r - r * (float)Math.Cos(a), top + r - r * (float)Math.Sin(a))); }
            Hang(p, x0 + r + 1, W - x0 - r - 1, top, 230 * U, 11 * U, v, H / 3);
            for (int k = 0; k <= 6; k++) { double a = Math.PI / 2 * k / 6; p.Add(new PointF(W - x0 - r + r * (float)Math.Sin(a), top + r - r * (float)Math.Cos(a))); }
            for (float y = top + r + step; y < down; y += step) p.Add(new PointF(W - x0 - Sway(y, 1, amp, r), y));
            Wires.Add(p.ToArray()); float gap = Lerp(64, 26, d) * U, len = Length(Wires[0]); int n = Math.Max(2, Math.Min(MaxSpots, (int)Math.Round(len / gap))), i = 0; gap = len / n; float low = 0;
            foreach (float[] q in Walk(Wires[0], gap, gap / 2))
            {
                float side = Math.Abs(q[3]) < 0.75f ? 0 : q[0] < W / 2 ? -1 : 1;                  // on the sides the bulbs look inwards and down
                Add(q[0], q[1], side * ((i & 1) == 0 ? 0.95f : 0.35f) + Jitter(i)); if (side == 0) low = Math.Max(low, q[1]); i++;
            }
            float h = (float)Math.Ceiling(Math.Min(H, low + (Sprite.Mid + Sprite.Reach) * U + 2)), side2 = x0 + amp + (Sprite.Mid + Sprite.Reach) * U, end = Math.Min(H, Lowest() + (Sprite.Mid + Sprite.Reach) * U);
            Panes.Add(new RectangleF(0, 0, W, h));
            if (end > h) { Panes.Add(new RectangleF(0, h, side2, end - h)); Panes.Add(new RectangleF(W - side2, h, side2, end - h)); }
        }
        float Sway(float y, int side, float amp, float r)
        {
            float ease = Math.Min(1, Math.Max(0, (y - r) / (60 * U)));
            return ease * amp * (0.5f + 0.5f * (float)Math.Sin(y / (74 * U) + side * 1.9f + Rnd(side, 9) * 6)) ;
        }
    }

    // ---------------------------------------------- the garland of one monitor
    unsafe class Strip : IDisposable
    {
        struct Bulb { public int X, Y; public float Tilt; public Sprite S; }
        class Pane { public Rectangle R; public Surface Surface; public int[] Still; public LayeredForm Form; }
        public readonly Mon Mon; public readonly int First; public int Count { get { return bulbs.Length; } }
        readonly Settings set; readonly Lights lights; readonly Bulb[] bulbs; readonly List<Pane> panes = new List<Pane>();
        public bool Covered; bool shown; const float TiltStep = 0.09f;

        public Strip(Mon mon, int index, int first, Settings s, Lights l)
        {
            Mon = mon; First = first; set = s; lights = l;
            var shape = new Shape(s.Style, mon.Bounds.Width, mon.Bounds.Bottom - Top, mon.Scale * s.BulbScale, s.Shape[s.Style], index);
            var sprites = new Dictionary<int, Sprite>(); bulbs = new Bulb[shape.Spots.Count];
            for (int i = 0; i < bulbs.Length; i++)
            {
                Shape.Spot q = shape.Spots[i]; int k = (int)Math.Round(q.Tilt / TiltStep);
                if (!sprites.ContainsKey(k)) sprites[k] = Sprite.Make(shape.U, k * TiltStep);
                bulbs[i].X = (int)Math.Round(q.X); bulbs[i].Y = (int)Math.Round(q.Y); bulbs[i].Tilt = k * TiltStep; bulbs[i].S = sprites[k];
            }
            foreach (RectangleF f in shape.Panes)
            {
                var p = new Pane(); p.R = Rectangle.FromLTRB((int)f.Left, (int)f.Top, (int)Math.Ceiling(f.Right), (int)Math.Ceiling(f.Bottom)); panes.Add(p);
                p.Surface = new Surface(p.R.Width, p.R.Height); DrawStill(p, shape);
            }
        }

        // Wire and sockets: drawn once, copied into every frame.
        void DrawStill(Pane pane, Shape shape)
        {
            float u = shape.U; int w = pane.R.Width, h = pane.R.Height;
            using (var bmp = new Bitmap(w, h, PixelFormat.Format32bppPArgb))
            {
                using (var g = Graphics.FromImage(bmp))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias; g.PixelOffsetMode = PixelOffsetMode.HighQuality; g.TranslateTransform(-pane.R.X, -pane.R.Y);
                    foreach (PointF[] wire in shape.Wires) Twist(g, wire, u);
                    foreach (Bulb q in bulbs)
                    {
                        if (q.X < pane.R.Left - 40 * u || q.X > pane.R.Right + 40 * u || q.Y < pane.R.Top - 40 * u || q.Y > pane.R.Bottom + 40 * u) continue;
                        var st = g.Save(); g.TranslateTransform(q.X, q.Y); g.RotateTransform(q.Tilt * 57.2958f); Socket(g, u); g.Restore(st);
                    }
                }
                pane.Still = new int[w * h];
                var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppPArgb);
                Marshal.Copy(data.Scan0, pane.Still, 0, pane.Still.Length); bmp.UnlockBits(data);
            }
        }
        // Two black insulated strands wound around each other: at every crossing the other one is in front.
        static void Twist(Graphics g, PointF[] wire, float u)
        {
            float step = Math.Max(0.8f, 1.1f * u), turn = 4.1f * u, amp = 1.15f * u; var line = new List<float[]>();
            float done = 0, next = 0;
            for (int i = 1; i < wire.Length; i++)
            {
                float dx = wire[i].X - wire[i - 1].X, dy = wire[i].Y - wire[i - 1].Y, len = (float)Math.Sqrt(dx * dx + dy * dy); if (len <= 0) continue;
                while (next <= done + len) { float t = (next - done) / len; line.Add(new float[] { wire[i - 1].X + dx * t, wire[i - 1].Y + dy * t, -dy / len, dx / len, next }); next += step; }
                done += len;
            }
            if (line.Count < 3) return;
            var shade = new PointF[line.Count]; for (int i = 0; i < shade.Length; i++) shade[i] = new PointF(line[i][0] + 0.9f * u, line[i][1] + 1.9f * u);
            using (var body = new Pen(Color.FromArgb(17, 18, 20), 2.1f * u)) using (var rim = new Pen(Color.FromArgb(96, 100, 108), 0.62f * u)) using (var dim = new Pen(Color.FromArgb(52, 55, 60), 0.55f * u))
            using (var soft = new Pen(Color.FromArgb(48, 0, 0, 0), 3.2f * u))
            {
                body.LineJoin = rim.LineJoin = dim.LineJoin = soft.LineJoin = LineJoin.Round; body.StartCap = body.EndCap = LineCap.Round;
                g.DrawLines(soft, shade);
                for (int a = 0; a < line.Count - 1; )
                {
                    int half = (int)Math.Floor(line[a][4] / (turn * Math.PI) + 0.5), b = a + 1;
                    while (b < line.Count - 1 && (int)Math.Floor(line[b][4] / (turn * Math.PI) + 0.5) == half) b++;
                    float front = (half & 1) == 0 ? 1 : -1;
                    for (int pass = 0; pass < 2; pass++)
                    {
                        float sign = pass == 0 ? -front : front; var s = new PointF[b - a + 1]; var hi = new PointF[b - a + 1];
                        for (int i = a; i <= b; i++)
                        {
                            float o = sign * amp * (float)Math.Sin(line[i][4] / turn); s[i - a] = new PointF(line[i][0] + line[i][2] * o, line[i][1] + line[i][3] * o);
                            hi[i - a] = new PointF(s[i - a].X - 0.32f * u, s[i - a].Y - 0.45f * u);
                        }
                        g.DrawLines(body, s); g.DrawLines(pass == 0 ? dim : rim, hi);
                    }
                    a = b;
                }
            }
        }
        // A black ribbed socket, drawn pointing down from the wire.
        static void Socket(Graphics g, float u)
        {
            var neck = new RectangleF(-2.5f * u, -2f * u, 5f * u, 5f * u); var cap = new RectangleF(-3.9f * u, 1.6f * u, 7.8f * u, 10.2f * u); var lip = new RectangleF(-4.5f * u, 9.6f * u, 9f * u, 2.5f * u);
            foreach (RectangleF part in new RectangleF[] { neck, cap, lip })
                using (var path = Panel.Round(part, Math.Min(part.Height / 2.2f, 1.5f * u))) using (var br = new LinearGradientBrush(RectangleF.Inflate(part, 0.5f * u, 0), Color.Black, Color.Black, 0f))
                {
                    var cb = new ColorBlend(5); cb.Positions = new float[] { 0, 0.24f, 0.42f, 0.85f, 1 };
                    cb.Colors = new Color[] { Color.FromArgb(20, 21, 23), Color.FromArgb(108, 112, 120), Color.FromArgb(34, 36, 39), Color.FromArgb(9, 10, 11), Color.FromArgb(44, 46, 50) };
                    br.InterpolationColors = cb; g.FillPath(br, path);
                }
            using (var rib = new Pen(Color.FromArgb(150, 0, 0, 0), 0.7f * u)) for (int k = 0; k < 3; k++) g.DrawLine(rib, -3.7f * u, (3.9f + 1.9f * k) * u, 3.7f * u, (3.9f + 1.9f * k) * u);
        }

        public void Render()
        {
            Color[] pal = Lights.PaletteOf(set, set.Palette);
            foreach (Pane p in panes)
            {
                int w = p.R.Width, h = p.R.Height; int* dst = p.Surface.Bits;
                Marshal.Copy(p.Still, 0, (IntPtr)dst, p.Still.Length);
                for (int i = 0; i < bulbs.Length; i++) if (Near(p, i)) Glass(dst, w, h, bulbs[i], p.R, lights.ColorOf(First + i, pal));
                for (int i = 0; i < bulbs.Length; i++)
                {
                    int L = (int)(lights.Level(First + i) * 256); if (L <= 2 || !Near(p, i)) continue;
                    Glow(dst, w, h, bulbs[i], p.R, lights.ColorOf(First + i, pal), Math.Min(256, L));
                }
            }
        }
        bool Near(Pane p, int i)
        {
            int x = bulbs[i].X - bulbs[i].S.HotX, y = bulbs[i].Y - bulbs[i].S.HotY, n = bulbs[i].S.Size;
            return x < p.R.Right && x + n > p.R.Left && y < p.R.Bottom && y + n > p.R.Top;
        }
        static void Glass(int* dst, int w, int h, Bulb b, Rectangle at, Color c)
        {
            Sprite s = b.S; int n = s.Size, top = b.Y - s.HotY - at.Y, left = b.X - s.HotX - at.X;
            int R = c.R * 88 >> 8, G = c.G * 88 >> 8, B = c.B * 88 >> 8;
            fixed (byte* glass = s.Glass, shine = s.Shine)
                for (int y = Math.Max(0, -top); y < n && y + top < h; y++)
                {
                    int x0 = Math.Max(s.GlassFrom[y], -left), x1 = Math.Min(s.GlassTo[y], w - left); int* row = dst + (y + top) * w + left; int o = y * n;
                    for (int x = x0; x < x1; x++)
                    {
                        int a = glass[o + x], z = shine[o + x] * 170 >> 8; if (a == 0) continue;
                        Over(row + x, a, (R * a >> 8) + z, (G * a >> 8) + z, (B * a >> 8) + z);
                    }
                }
        }
        // Light is added on top of what is under it; a little alpha keeps the halo visible on white windows too.
        static void Glow(int* dst, int w, int h, Bulb b, Rectangle at, Color c, int L)
        {
            Sprite s = b.S; int n = s.Size, top = b.Y - s.HotY - at.Y, left = b.X - s.HotX - at.X;
            int R = c.R * L >> 8, G = c.G * L >> 8, B = c.B * L >> 8, W = 255 * L >> 8;
            fixed (byte* tint = s.Tint, white = s.White, alpha = s.Alpha)
                for (int y = Math.Max(0, -top); y < n && y + top < h; y++)
                {
                    int x0 = Math.Max(s.From[y], -left), x1 = Math.Min(s.To[y], w - left); int* row = dst + (y + top) * w + left; int o = y * n;
                    for (int x = x0; x < x1; x++)
                    {
                        int t = tint[o + x], q = white[o + x] * W >> 8;
                        Over(row + x, alpha[o + x] * L >> 8, (R * t >> 8) + q, (G * t >> 8) + q, (B * t >> 8) + q);
                    }
                }
        }
        static void Over(int* p, int a, int r, int g, int b)
        {
            uint d = (uint)*p; uint k = (uint)(256 - a);
            uint rb = ((d & 0xFF00FF) * k >> 8) & 0xFF00FF, ag = ((d >> 8) & 0xFF00FF) * k & 0xFF00FF00;
            int R = (int)(rb >> 16) + r, B = (int)(rb & 255) + b, G = (int)((ag >> 8) & 255) + g, A = (int)(ag >> 24) + a;
            if (R > 255) R = 255; if (G > 255) G = 255; if (B > 255) B = 255; if (A > 255) A = 255;
            *p = A << 24 | R << 16 | G << 8 | B;
        }

        int Top { get { return Math.Max(Mon.Bounds.Top, Mon.Work.Top); } }   // below the taskbar when it is on top
        public void Show()
        {
            bool want = !Covered; if (want == shown) return; shown = want;
            foreach (Pane p in panes)
            {
                if (p.Form == null) { p.Form = new LayeredForm(true); p.Form.Bounds = new Rectangle(Mon.Bounds.X + p.R.X, Top + p.R.Y, p.R.Width, p.R.Height); }
                if (want) { Push(p); p.Form.Show(); } else p.Form.Hide();
            }
        }
        void Push(Pane p) { if (p.Form != null && !p.Surface.Push(p.Form.Handle, Mon.Bounds.X + p.R.X, Top + p.R.Y)) App.PushErrors++; }
        public void Push() { foreach (Pane p in panes) Push(p); }
        public void Raise() { if (shown) foreach (Pane p in panes) Native.SetWindowPos(p.Form.Handle, new IntPtr(-1), 0, 0, 0, 0, 0x1 | 0x2 | 0x10 | 0x200); }
        public string Where()
        {
            var b = new StringBuilder((shown ? "shown, " : "hidden, ") + Count + " bulbs:"); foreach (Pane p in panes) b.Append(" " + (p.Form == null ? "-" : p.Form.Bounds.ToString())); return b.ToString();
        }
        public Bitmap Picture()                                         // the whole monitor, for diagnostics
        {
            var all = new Bitmap(Mon.Bounds.Width, Mon.Bounds.Height, PixelFormat.Format32bppPArgb);
            using (var g = Graphics.FromImage(all)) { g.CompositingMode = CompositingMode.SourceCopy; foreach (Pane p in panes) using (var b = p.Surface.View()) g.DrawImage(b, p.R); }
            return all;
        }
        public void Dispose() { foreach (Pane p in panes) { if (p.Form != null) p.Form.Dispose(); p.Surface.Dispose(); } }
    }

    // ------------------- is a full-screen video or game on top of this monitor?
    static class FullScreen
    {
        public static bool Covers(Rectangle m)
        {
            bool result = false; int cx = m.X + m.Width / 2, cy = m.Y + m.Height / 2;
            Native.EnumWindows(delegate(IntPtr w, IntPtr data)          // goes from the top window down
            {
                Native.RECT r;
                if (!Native.IsWindowVisible(w) || Native.IsIconic(w) || !Native.GetWindowRect(w, out r)) return true;
                if (cx < r.L || cx >= r.R || cy < r.T || cy >= r.B) return true;
                int ex = Native.GetWindowLong(w, -20), style = Native.GetWindowLong(w, -16), cloaked;
                if ((ex & (0x20 | 0x80 | 0x8000000)) != 0) return true;  // overlays, tool windows
                if (Native.DwmGetWindowAttribute(w, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
                var name = new StringBuilder(64); Native.GetClassName(w, name, 64); string cls = name.ToString();
                if (cls == "Progman" || cls == "WorkerW") return false;
                bool whole = r.L <= m.Left && r.T <= m.Top && r.R >= m.Right && r.B >= m.Bottom;
                result = whole && !(Native.IsZoomed(w) && (style & 0xC00000) == 0xC00000);
                return false;
            }, IntPtr.Zero);
            return result;
        }
    }

    // ------------------------------------ the control box, plug and wall socket
    class Panel : IDisposable
    {
        public const int W = 440, H = 606;
        const float BoxX = 20, BoxY = 176, BoxW = 400, BoxH = 408;
        const float BtnX = 90, BtnY = 242, BtnR = 38;
        const float ListX = 158, ListY = 192, ListW = 126, RowH = 25, TileY = 314, TileW = 84, TileH = 60, SwY = 408, SlW = 100, SlY = 454, SlStep = 32, FootY = 563;
        const int Sliders = 6;

        readonly Settings set; readonly Lights lights; readonly App app;
        public LayeredForm Form; Surface surface; Bitmap still; float scale;
        float plug, press; int drag = -1; string hot = ""; bool busy; Stopwatch closed; ToolTip tip;
        public bool Visible { get { return Form != null && Form.Visible; } }

        public Panel(App a, Settings s, Lights l) { app = a; set = s; lights = l; plug = s.On ? 0 : 1; }

        public static GraphicsPath Round(RectangleF r, float rad)
        {
            var p = new GraphicsPath(); float d = rad * 2;
            p.AddArc(r.X, r.Y, d, d, 180, 90); p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.X, r.Bottom - d, d, d, 90, 90); p.CloseFigure();
            return p;
        }
        static Color A(int a, int rgb) { return Color.FromArgb(a, Color.FromArgb(rgb)); }

        public void SetScale(float s)
        {
            if (surface != null && s == scale) return;
            if (surface != null) { surface.Dispose(); still.Dispose(); }
            scale = s; surface = new Surface((int)(W * s), (int)(H * s)); still = new Bitmap(surface.W, surface.H, PixelFormat.Format32bppPArgb);
            using (var g = Canvas(still)) DrawStill(g);
        }
        public void Redraw() { if (surface != null) using (var g = Canvas(still)) { g.Clear(Color.Transparent); DrawStill(g); } }
        Graphics Canvas(Bitmap b)
        {
            var g = Graphics.FromImage(b); g.SmoothingMode = SmoothingMode.AntiAlias; g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit; g.ScaleTransform(scale, scale); return g;
        }
        static void Shadow(Graphics g, RectangleF r, float rad, float dy, int size, int alpha)
        {
            for (int i = size; i >= 0; i--)
            {   // thin at the rim, denser towards the body
                int a = (int)Math.Round(alpha * Math.Pow(1 - i / (size + 1f), 1.6)); if (a < 1) a = 1;
                var q = RectangleF.Inflate(r, i, i); q.Offset(0, dy);
                using (var p = Round(q, rad + i)) using (var b = new SolidBrush(Color.FromArgb(a, 0, 0, 0))) g.FillPath(b, p);
            }
        }
        static void Text(Graphics g, string s, float x, float y, float size, FontStyle st, Color c, StringAlignment al)
        {
            using (var f = new Font("Segoe UI", size, st, GraphicsUnit.Pixel)) using (var b = new SolidBrush(c)) using (var sf = new StringFormat(StringFormat.GenericTypographic))
            { sf.Alignment = al; sf.LineAlignment = StringAlignment.Center; g.DrawString(s, f, b, x, y - 1.6f, sf); }
        }

        void DrawStill(Graphics g)
        {
            var box = new RectangleF(BoxX, BoxY, BoxW, BoxH);
            Shadow(g, box, 26, 5, 14, 11);
            using (var p = Round(box, 26))
            using (var b = new LinearGradientBrush(RectangleF.Inflate(box, 1, 1), A(255, 0x34363B), A(255, 0x0B0C0E), 65f)) g.FillPath(b, p);
            var face = RectangleF.Inflate(box, -5, -5);
            using (var p = Round(face, 21))
            {
                using (var b = new LinearGradientBrush(RectangleF.Inflate(face, 1, 1), A(255, 0x222428), A(255, 0x131416), 80f)) g.FillPath(b, p);
                using (var e = new LinearGradientBrush(RectangleF.Inflate(face, 2, 2), A(80, 0xFFFFFF), A(8, 0xFFFFFF), 70f)) using (var pen = new Pen(e, 1)) g.DrawPath(pen, p);
                var clip = g.Save(); g.SetClip(p);                       // soft reflection across the plastic
                using (var gl = new GraphicsPath())
                {
                    gl.AddPolygon(new PointF[] { new PointF(BoxX, BoxY), new PointF(BoxX + 215, BoxY), new PointF(BoxX, BoxY + 250) });
                    using (var b = new LinearGradientBrush(new PointF(BoxX, BoxY), new PointF(BoxX + 125, BoxY + 105), A(26, 0xFFFFFF), A(0, 0xFFFFFF))) { b.WrapMode = WrapMode.TileFlipXY; g.FillPath(b, gl); }
                }
                g.Restore(clip);
            }
            using (var groove = new Pen(A(150, 0), 1)) using (var lit = new Pen(A(20, 0xFFFFFF), 1))
                foreach (float y in new float[] { 303, 385, 431, 541 })
                { g.DrawLine(groove, BoxX + 20, y, BoxX + BoxW - 20, y); g.DrawLine(lit, BoxX + 20, y + 1, BoxX + BoxW - 20, y + 1); }

            // button well
            var well = new RectangleF(BtnX - BtnR - 9, BtnY - BtnR - 9, 2 * BtnR + 18, 2 * BtnR + 18);
            using (var b = new LinearGradientBrush(well, A(255, 0x060607), A(255, 0x3C3F45), 90f)) g.FillEllipse(b, well);

            // wall socket, seen from the side the plug goes in
            var wall = new RectangleF(26, 12, 112, 50);
            Shadow(g, wall, 11, 4, 10, 10);
            using (var p = Round(wall, 11)) using (var b = new LinearGradientBrush(RectangleF.Inflate(wall, 1, 1), A(255, 0xFFFFFF), A(255, 0xC4C8CE), 90f)) g.FillPath(b, p);
            using (var p = Round(new RectangleF(44, 46, 76, 16), 5)) using (var b = new LinearGradientBrush(new RectangleF(44, 45, 76, 18), A(255, 0x8F949C), A(255, 0xE6E8EB), 90f)) g.FillPath(b, p);
            foreach (float x in new float[] { 69, 91 }) using (var b = new SolidBrush(A(255, 0x1B1C1F))) g.FillEllipse(b, x - 5, 53, 10, 8);

            for (int i = 0; i < Sliders; i++)
            {
                float y = SliderY(i), x = SliderX(i);
                Text(g, T.Slider(i), x - 74, y, 13, FontStyle.Regular, A(255, 0xC9CDD3), StringAlignment.Near);
                using (var p = Round(new RectangleF(x, y - 4, SlW, 8), 4)) using (var b = new LinearGradientBrush(new RectangleF(x, y - 5, SlW, 10), A(255, 0x020203), A(255, 0x2C2E33), 90f)) g.FillPath(b, p);
            }
            // cable gland on top of the box
            var gland = new RectangleF(226, 166, 24, 14);
            using (var p = Round(gland, 4)) using (var b = new LinearGradientBrush(gland, A(255, 0x3A3C41), A(255, 0x0C0D0F), 0f)) g.FillPath(b, p);
        }

        public unsafe void Render()
        {
            using (var view = surface.View()) using (var g = Canvas(view))
            {
                g.Clear(Color.Transparent);
                DrawPlug(g);
                g.DrawImage(still, new RectangleF(0, 0, surface.W / scale, surface.H / scale));
                Color[] pal = Lights.PaletteOf(set, set.Palette);
                DrawButton(g, lights.ColorOf(0, pal), Math.Min(1, lights.Level(0)));

                for (int i = 0; i < Settings.Modes; i++)
                {
                    RectangleF r = ModeRect(i); bool on = set.Mode == i; Color c = pal[i % pal.Length];
                    if (hot == "mode" + i && !on) using (var p = Round(r, 7)) using (var b = new SolidBrush(A(16, 0xFFFFFF))) g.FillPath(b, p);
                    float cy = r.Y + r.Height / 2; bool lit = on && set.On;
                    if (lit) Halo(g, r.X + 12, cy, 10, c, 0.8f);
                    using (var b = new SolidBrush(lit ? Lights.Mix(c, Color.White, 0.45f) : on ? A(255, 0x7A7E86) : A(255, 0x3A3D43))) g.FillEllipse(b, r.X + 8.5f, cy - 3.5f, 7, 7);
                    Text(g, T.Mode(i), r.X + 24, cy, 13, on ? FontStyle.Bold : FontStyle.Regular, on ? Color.White : A(255, 0xC0C4CB), StringAlignment.Near);
                }
                for (int i = 0; i < Settings.Palettes; i++) DrawSwatch(g, i);
                for (int i = 0; i < Settings.Styles; i++) DrawTile(g, i, pal);
                for (int i = 0; i < Sliders; i++)
                {
                    float y = SliderY(i), sx = SliderX(i), x = sx + 8 + (SlW - 16) * set.GetSlider(i);
                    if (x - sx > 10) using (var p = Round(new RectangleF(sx + 2, y - 2, x - sx, 4), 2)) using (var b = new SolidBrush(set.On ? pal[set.Palette == 0 ? 1 : 0] : A(255, 0x5A5E66))) g.FillPath(b, p);
                    var k = new RectangleF(x - 8, y - 10, 16, 20);
                    using (var p = Round(new RectangleF(k.X - 1, k.Y + 2, 18, 20), 6)) using (var b = new SolidBrush(A(110, 0))) g.FillPath(b, p);
                    using (var p = Round(k, 5)) using (var b = new LinearGradientBrush(RectangleF.Inflate(k, 1, 1), A(255, hot == "slider" + i || drag == i ? 0x868B94 : 0x6A6E77), A(255, 0x292B30), 90f)) g.FillPath(b, p);
                    using (var pen = new Pen(A(170, 0xFFFFFF), 1.4f)) g.DrawLine(pen, x, y - 5, x, y + 5);
                }
                DrawFoot(g);
            }
        }
        static void Halo(Graphics g, float x, float y, float r, Color c, float k)
        {
            using (var p = new GraphicsPath())
            {
                p.AddEllipse(x - r, y - r, 2 * r, 2 * r);
                using (var b = new PathGradientBrush(p))
                {
                    var cb = new ColorBlend(4); int a = (int)(255 * Math.Max(0, Math.Min(1, k)));
                    cb.Positions = new float[] { 0, 0.35f, 0.7f, 1 };
                    cb.Colors = new Color[] { Color.FromArgb(0, c), Color.FromArgb(a / 6, c), Color.FromArgb(a / 2, c), Color.FromArgb(a, c) };
                    b.InterpolationColors = cb; g.FillPath(b, p);
                }
            }
        }
        void DrawPlug(Graphics g)
        {
            float x = 80, y = 62 + 30 * plug;
            using (var cable = new GraphicsPath())
            {
                cable.AddBezier(x, y + 60, x, y + 60 + 42 - 20 * plug, 100, 160, 136, 142); cable.AddBezier(136, 142, 180, 120, 238, 104, 238, 170);
                using (var p = new Pen(A(50, 0), 9)) { p.LineJoin = LineJoin.Round; g.TranslateTransform(0, 3); g.DrawPath(p, cable); g.TranslateTransform(0, -3); }
                using (var p = new Pen(A(255, 0x08090A), 7)) { p.LineJoin = LineJoin.Round; g.DrawPath(p, cable); }
                using (var p = new Pen(A(255, 0x34373D), 2.4f)) { p.LineJoin = LineJoin.Round; g.TranslateTransform(-1, -1); g.DrawPath(p, cable); g.TranslateTransform(1, 1); }
            }
            foreach (float px in new float[] { x - 11, x + 11 })
            {
                var pin = new RectangleF(px - 3, y - 26, 6, 30);
                using (var p = Round(pin, 3)) using (var b = new LinearGradientBrush(RectangleF.Inflate(pin, 1, 1), A(255, 0xF4F5F7), A(255, 0x7D828B), 0f)) g.FillPath(b, p);
                using (var b = new SolidBrush(A(255, 0x17181B))) g.FillRectangle(b, px - 3.4f, y - 9, 6.8f, 12);
            }
            using (var body = new GraphicsPath())
            {
                body.AddLines(new PointF[] { new PointF(x - 23, y + 3), new PointF(x + 23, y + 3) });
                body.AddBezier(x + 25, y + 6, x + 25, y + 34, x + 10, y + 40, x + 7, y + 64);
                body.AddBezier(x - 7, y + 64, x - 10, y + 40, x - 25, y + 34, x - 25, y + 6); body.CloseFigure();
                using (var b = new LinearGradientBrush(new RectangleF(x - 27, y, 54, 66), A(255, hot == "plug" ? 0x565A62 : 0x43464C), A(255, 0x0D0E10), 25f)) g.FillPath(b, body);
                using (var pen = new Pen(A(60, 0xFFFFFF), 1)) g.DrawPath(pen, body);
            }
            using (var pen = new Pen(A(170, 0), 1.6f)) for (int i = 0; i < 3; i++) g.DrawLine(pen, x - 8 + i, y + 44 + i * 5, x + 8 - i, y + 44 + i * 5);
        }
        void DrawButton(Graphics g, Color c, float level)
        {
            if (level > 0.01f) Halo(g, BtnX, BtnY, BtnR + 22, c, level * 0.85f);
            using (var ring = new Pen(Lights.Mix(Color.FromArgb(48, 51, 57), Lights.Mix(c, Color.White, 0.25f), level), 4)) g.DrawEllipse(ring, BtnX - BtnR - 1, BtnY - BtnR - 1, 2 * BtnR + 2, 2 * BtnR + 2);
            float r = BtnR - 3 - 1.5f * press; var cap = new RectangleF(BtnX - r, BtnY - r, 2 * r, 2 * r);
            bool h = hot == "button";
            using (var b = new LinearGradientBrush(RectangleF.Inflate(cap, 1, 1), A(255, press > 0.5f ? 0x1B1C20 : h ? 0x5D626B : 0x4C5058), A(255, press > 0.5f ? 0x34373D : 0x131417), 75f)) g.FillEllipse(b, cap);
            var dish = RectangleF.Inflate(cap, -6, -6);
            using (var b = new LinearGradientBrush(RectangleF.Inflate(dish, 1, 1), A(255, 0x1A1B1F), A(255, 0x3B3E45), 75f)) g.FillEllipse(b, dish);
            using (var pen = new Pen(Lights.Mix(Color.FromArgb(150, 154, 162), Lights.Mix(c, Color.White, 0.55f), level), 2.6f))
            {   // a small light bulb on the cap
                pen.StartCap = pen.EndCap = LineCap.Round;
                g.DrawArc(pen, BtnX - 8, BtnY - 12, 16, 16, 140, 260);
                g.DrawLine(pen, BtnX - 4, BtnY + 7, BtnX + 4, BtnY + 7); g.DrawLine(pen, BtnX - 2.5f, BtnY + 12, BtnX + 2.5f, BtnY + 12);
            }
        }
        // A little screen with the garland on it: one tile for each style.
        void DrawTile(Graphics g, int i, Color[] pal)
        {
            RectangleF r = TileRect(i); bool on = set.Style == i; var scr = new RectangleF(r.X + 13, r.Y + 6, r.Width - 26, 32);
            using (var p = Round(r, 8)) using (var b = new SolidBrush(on ? A(255, 0x2E3137) : hot == "style" + i ? A(255, 0x26282D) : A(255, 0x1A1B1E))) g.FillPath(b, p);
            using (var p = Round(r, 8)) using (var pen = new Pen(on ? A(255, 0xFFFFFF) : A(26, 0xFFFFFF), on ? 1.6f : 1)) g.DrawPath(pen, p);
            using (var p = Round(scr, 3)) using (var b = new SolidBrush(A(255, 0x0A0B0D))) g.FillPath(b, p);
            var dots = new List<PointF>(); float x = scr.X, y = scr.Y + 2, w = scr.Width;
            using (var pen = new Pen(A(255, 0x70757E), 1))
            {
                if (i < 2)
                {
                    int n = i == 0 ? 4 : 3; float deep = i == 0 ? 4 : 17; var line = new PointF[61];
                    for (int k = 0; k <= 60; k++) { float t = k / 60f * n; t -= (float)Math.Floor(t); line[k] = new PointF(x + w * k / 60f, y + deep * 4 * t * (1 - t)); }
                    g.DrawLines(pen, line); for (int k = i == 0 ? 3 : 2; k < 60; k += i == 0 ? 6 : 4) dots.Add(new PointF(line[k].X, line[k].Y + 2));
                }
                else if (i == 2)
                {
                    g.DrawLine(pen, x, y, x + w, y); int[] len = { 5, 3, 4, 2, 5, 3, 4 };
                    for (int k = 0; k < 7; k++) { float px = x + w * (k + 0.5f) / 7; g.DrawLine(pen, px, y, px, y + len[k] * 5); for (int q = 1; q <= len[k]; q++) dots.Add(new PointF(px, y + q * 5)); }
                }
                else
                {
                    g.DrawLines(pen, new PointF[] { new PointF(x + 3, y + 27), new PointF(x + 3, y + 1), new PointF(x + w - 3, y + 1), new PointF(x + w - 3, y + 27) });
                    for (int k = 4; k >= 0; k--) dots.Add(new PointF(x + 3, y + 2 + k * 6)); for (int k = 1; k < 8; k++) dots.Add(new PointF(x + 3 + (w - 6) * k / 8, y + 2)); for (int k = 0; k < 5; k++) dots.Add(new PointF(x + w - 3, y + 2 + k * 6));
                }
            }
            for (int k = 0; k < dots.Count; k++) using (var b = new SolidBrush(set.On ? Lights.Mix(pal[k % pal.Length], Color.Black, on ? 0 : 0.35f) : A(255, 0x565A62))) g.FillEllipse(b, dots[k].X - 1.6f, dots[k].Y - 1.6f, 3.2f, 3.2f);
            Text(g, T.Style(i), r.X + r.Width / 2, r.Bottom - 11, 12, on ? FontStyle.Bold : FontStyle.Regular, on ? Color.White : A(255, 0xC0C4CB), StringAlignment.Center);
        }
        void DrawSwatch(Graphics g, int i)
        {
            RectangleF r = SwatchRect(i); Color[] pal = Lights.PaletteOf(set, i); bool on = set.Palette == i;
            if (on) using (var pen = new Pen(Color.White, 2)) g.DrawEllipse(pen, RectangleF.Inflate(r, 3.5f, 3.5f));
            else if (hot == "color" + i) using (var pen = new Pen(A(110, 0xFFFFFF), 1.5f)) g.DrawEllipse(pen, RectangleF.Inflate(r, 3, 3));
            for (int k = 0; k < pal.Length; k++) using (var b = new SolidBrush(pal[k])) g.FillPie(b, r.X, r.Y, r.Width, r.Height, -45 + k * 360f / pal.Length, 360f / pal.Length + 0.5f);
            using (var b = new LinearGradientBrush(RectangleF.Inflate(r, 1, 1), A(110, 0xFFFFFF), A(90, 0), 70f)) g.FillEllipse(b, r);
            if (i == Settings.Palettes - 1)
                using (var pen = new Pen(A(230, 0x101113), 2.2f)) { float x = r.X + r.Width / 2, y = r.Y + r.Height / 2; g.DrawLine(pen, x - 4.5f, y, x + 4.5f, y); g.DrawLine(pen, x, y - 4.5f, x, y + 4.5f); }
        }
        void DrawFoot(Graphics g)
        {
            bool auto = Autostart.Enabled; var r = new RectangleF(BoxX + 24, FootY - 8, 30, 16);
            using (var p = Round(r, 8)) using (var b = new SolidBrush(auto ? A(255, 0x2FA85A) : A(255, 0x050506))) g.FillPath(b, p);
            using (var p = Round(r, 8)) using (var pen = new Pen(A(50, 0xFFFFFF), 1)) g.DrawPath(pen, p);
            using (var b = new SolidBrush(A(255, 0xD5D8DD))) g.FillEllipse(b, auto ? r.Right - 14 : r.X + 2, r.Y + 2, 12, 12);
            Text(g, T.Auto, r.Right + 9, FootY, 13, FontStyle.Regular, hot == "auto" ? Color.White : A(255, 0xC0C4CB), StringAlignment.Near);
            Text(g, T.Exit, BoxX + BoxW - 24, FootY, 13, FontStyle.Regular, hot == "exit" ? A(255, 0xFF7A6A) : A(255, 0xC0C4CB), StringAlignment.Far);
        }
        static RectangleF ModeRect(int i) { return new RectangleF(ListX + (i / 4) * (ListW + 2), ListY + (i % 4) * RowH, ListW, RowH - 1); }
        static RectangleF TileRect(int i) { return new RectangleF(BoxX + 20 + i * (TileW + 8), TileY, TileW, TileH); }
        static RectangleF SwatchRect(int i) { return new RectangleF(BoxX + 32 + i * 44.8f, SwY - 11, 22, 22); }
        static float SliderX(int i) { return i < 3 ? 114 : 302; }
        static float SliderY(int i) { return SlY + (i % 3) * SlStep; }

        // ---- input. Coordinates are in panel units, so tests can call Down/Move/Up directly.
        string Hit(float x, float y)
        {
            if (Math.Pow(x - BtnX, 2) + Math.Pow(y - BtnY, 2) < Math.Pow(BtnR + 5, 2)) return "button";
            if (new RectangleF(26, 12, 112, 145).Contains(x, y)) return "plug";
            for (int i = 0; i < Settings.Modes; i++) if (ModeRect(i).Contains(x, y)) return "mode" + i;
            for (int i = 0; i < Settings.Palettes; i++) if (RectangleF.Inflate(SwatchRect(i), 5, 6).Contains(x, y)) return "color" + i;
            for (int i = 0; i < Settings.Styles; i++) if (TileRect(i).Contains(x, y)) return "style" + i;
            for (int i = 0; i < Sliders; i++) if (new RectangleF(SliderX(i) - 6, SliderY(i) - 14, SlW + 12, 28).Contains(x, y)) return "slider" + i;
            if (new RectangleF(BoxX + 18, FootY - 14, 170, 28).Contains(x, y)) return "auto";
            if (new RectangleF(BoxX + BoxW - 125, FootY - 14, 110, 28).Contains(x, y)) return "exit";
            return "";
        }
        public void Down(float x, float y)
        {
            string h = Hit(x, y);
            if (h == "button") { press = 1; set.Mode = (set.Mode + 1) % Settings.Modes; set.Save(); }
            else if (h == "plug") app.Toggle();
            else if (h.StartsWith("mode")) { set.Mode = h[4] - '0'; set.Save(); }
            else if (h.StartsWith("style")) { set.Style = h[5] - '0'; set.Save(); app.Rebuild = true; }
            else if (h.StartsWith("color")) PickColor(h[5] - '0');
            else if (h.StartsWith("slider")) { drag = h[6] - '0'; Slide(x); }
            else if (h == "auto") { Autostart.Set(!Autostart.Enabled); }
            else if (h == "exit") app.Quit();
            app.Repaint = true;
        }
        void PickColor(int i)
        {
            if (i == Settings.Palettes - 1 && Form != null)
            {
                busy = true;
                try
                {
                    using (var d = new ColorDialog()) { d.FullOpen = true; d.Color = set.Custom; if (d.ShowDialog(Form) != DialogResult.OK) return; set.Custom = d.Color; }
                }
                finally { busy = false; }
            }
            set.Palette = i; set.Save();
        }
        void Slide(float x)
        {
            set.SetSlider(drag, Math.Max(0, Math.Min(1, (x - SliderX(drag) - 8) / (SlW - 16))));
            if (drag >= 2) app.Rebuild = true;
            app.Repaint = true;
        }
        public void Move(float x, float y)
        {
            if (drag >= 0) { Slide(x); return; }
            string h = Hit(x, y); if (h == hot) return; hot = h;
            if (Form == null) return;
            Form.Cursor = h == "" ? Cursors.Default : Cursors.Hand;
            string t = h == "plug" ? (set.On ? T.Pull : T.PlugIn) : h == "button" ? T.Next : h.StartsWith("color") ? T.Palette(h[5] - '0') : "";
            tip.SetToolTip(Form, t);
        }
        public void Up() { if (drag >= 0) { drag = -1; set.Save(); } press = Math.Min(press, 0.99f); }

        public void Open(Point at)
        {
            if (Visible) { Close(); return; }
            if (closed != null && closed.ElapsedMilliseconds < 250) return;          // the same click that closed it
            Mon m = Mon.At(at);
            float s = Math.Min(m.Scale, Math.Min(m.Work.Height / (float)H, m.Work.Width / (float)W)); SetScale(s);
            if (Form == null)
            {
                Form = new LayeredForm(false); Form.KeyPreview = true; tip = new ToolTip();
                Form.MouseDown += delegate(object o, MouseEventArgs e) { if (e.Button == MouseButtons.Left) Down(e.X / scale, e.Y / scale); };
                Form.MouseMove += delegate(object o, MouseEventArgs e) { Move(e.X / scale, e.Y / scale); };
                Form.MouseLeave += delegate { hot = ""; };
                Form.MouseUp += delegate { Up(); };
                Form.KeyDown += delegate(object o, KeyEventArgs e) { if (e.KeyCode == Keys.Escape) Close(); };
                Form.Deactivate += delegate { if (!busy) Close(); };
                Form.FormClosing += delegate(object o, FormClosingEventArgs e) { if (e.CloseReason == CloseReason.UserClosing) { e.Cancel = true; Close(); } };
            }
            int x = Math.Max(m.Work.Left, Math.Min(m.Work.Right - surface.W, at.X - surface.W / 2));
            int y = Math.Max(m.Work.Top, Math.Min(m.Work.Bottom - surface.H, at.Y - surface.H));
            Form.Bounds = new Rectangle(x, y, surface.W, surface.H);
            Render(); Push(); Form.Show(); Native.SetForegroundWindow(Form.Handle); Form.Activate();
        }
        public void Close() { if (!Visible) return; drag = -1; hot = ""; closed = Stopwatch.StartNew(); Form.Hide(); }
        public void Raise() { if (Visible) Native.SetWindowPos(Form.Handle, new IntPtr(-1), 0, 0, 0, 0, 0x1 | 0x2 | 0x10 | 0x200); }
        void Push() { if (!surface.Push(Form.Handle, Form.Left, Form.Top)) App.PushErrors++; }
        public void Animate(float dt)
        {
            float to = set.On ? 0 : 1; plug += (to - plug) * (1 - (float)Math.Exp(-dt / 0.07f)); if (Math.Abs(to - plug) < 0.004f) plug = to;
            if (press < 1) press = Math.Max(0, press - dt * 7);
            if (Visible) { Render(); Push(); }
        }
        public Bitmap Picture() { return surface.View(); }
        public void Dispose() { if (Form != null) { tip.Dispose(); Form.Dispose(); } if (surface != null) { surface.Dispose(); still.Dispose(); } }
    }

    // -------------------------------- a shortcut in the user's Startup folder
    static class Autostart
    {
        public static string Script = "";
        static int state = -1;
        static string Link { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Startup), "Garland.lnk"); } }
        public static bool Enabled { get { if (state < 0) state = File.Exists(Link) ? 1 : 0; return state == 1; } }
        public static void Set(bool on)
        {
            try
            {
                if (!on) File.Delete(Link);
                else
                {
                    dynamic shell = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell")); dynamic l = shell.CreateShortcut(Link);
                    l.TargetPath = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell\\v1.0\\powershell.exe");
                    l.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File \"" + Script + "\""; l.WindowStyle = 7; l.Save();
                }
            }
            catch (Exception e) { App.Log("autostart: " + e); MessageBox.Show(T.NoAuto + "\n" + e.Message, T.Name); }
            state = -1;
        }
    }

    // ------------------------------------------------------------- application
    public class App
    {
        static string logPath; public static int PushErrors;
        public static void Log(string s)
        {
            if (logPath == null) return;
            try { File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss ") + s + "\r\n", Encoding.UTF8); } catch (IOException) { }
        }

        internal bool Repaint = true, Rebuild;
        Settings set; Lights lights; Panel panel; List<Strip> strips = new List<Strip>(); string layout = ""; int total;
        NotifyIcon tray; Icon icon; bool quitting; float quitIn = 0.6f;
        Stopwatch clock = Stopwatch.StartNew(); double last, lastCheck = -1, lastRaise, lastRebuild; int frames; double work; bool failed;

        void Build(List<Mon> mons)
        {
            var next = new List<Strip>(); total = 0;
            foreach (Mon m in mons) { var s = new Strip(m, next.Count, total, set, lights); total += s.Count; next.Add(s); }
            foreach (Strip s in next) s.Covered = FullScreen.Covers(s.Mon.Bounds);
            lights.Step(0.0001f, total);
            foreach (Strip s in next) { s.Render(); s.Show(); }
            foreach (Strip s in strips) s.Dispose();
            strips = next; panel.Raise();                                 // new windows appear on top of the control box
        }
        static string Describe(List<Mon> mons) { var b = new StringBuilder(); foreach (Mon m in mons) b.Append(m).Append("; "); return b.ToString(); }

        internal void Toggle() { set.On = !set.On; set.Save(); SetIcon(); Repaint = true; }
        internal void Quit() { if (quitting) return; quitting = true; panel.Close(); set.Save(); set.On = false; tray.Visible = false; }

        void SetIcon()
        {
            int n = SystemInformation.SmallIconSize.Width;
            using (var b = new Bitmap(n, n, PixelFormat.Format32bppArgb))
            {
                using (var g = Graphics.FromImage(b))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias; g.ScaleTransform(n / 16f, n / 16f);
                    using (var glass = new GraphicsPath())
                    {
                        glass.AddBezier(5, 5, 0.5f, 9, 5, 14, 8, 16); glass.AddBezier(8, 16, 11, 14, 15.5f, 9, 11, 5); glass.CloseFigure();
                        using (var br = new SolidBrush(set.On ? Color.FromArgb(255, 176, 32) : Color.FromArgb(130, 134, 142))) g.FillPath(br, glass);
                    }
                    using (var br = new SolidBrush(Color.FromArgb(40, 160, 90))) g.FillRectangle(br, 5, 0.5f, 6, 4.5f);
                    using (var br = new SolidBrush(Color.FromArgb(190, 255, 255, 255))) g.FillEllipse(br, 5.2f, 6.5f, 2.2f, 4);
                }
                IntPtr h = b.GetHicon(); Icon next = (Icon)Icon.FromHandle(h).Clone(); Native.DestroyIcon(h);
                tray.Icon = next; if (icon != null) icon.Dispose(); icon = next;
            }
            tray.Text = set.On ? T.Name : T.NameOff;
        }

        void Tick()
        {
            double now = clock.Elapsed.TotalSeconds; float dt = (float)(now - last);
            if (dt < 0.028f) return;                                      // about 30 frames a second
            last = now; dt = Math.Min(dt, 0.1f);
            if (now - lastCheck > 0.5)
            {
                lastCheck = now;
                List<Mon> mons = Mon.All(); string d = Describe(mons);
                if (mons.Count > 0 && d != layout) { layout = d; Log("monitors: " + d); Rebuild = false; Build(mons); }
                foreach (Strip s in strips) { s.Covered = FullScreen.Covers(s.Mon.Bounds); s.Show(); }
                if (now - lastRaise > 3 && !panel.Visible) { lastRaise = now; foreach (Strip s in strips) s.Raise(); }
            }
            if (Rebuild && now - lastRebuild > 0.12) { Rebuild = false; lastRebuild = now; List<Mon> mons = Mon.All(); if (mons.Count > 0) Build(mons); }
            if (lights.Step(dt, total) || Repaint)
            {
                Repaint = false;
                foreach (Strip s in strips) if (!s.Covered) { s.Render(); s.Push(); }
            }
            panel.Animate(dt);
            frames++; work += clock.Elapsed.TotalSeconds - now;
            if (quitting && (quitIn -= dt) < 0) Application.ExitThread();
        }

        void Loop(string dir, int testSeconds)
        {
            using (var quit = Signal("Quit")) using (var open = Signal("Panel")) using (var ready = Signal("Ready")) using (var reload = Signal("Reload"))
            using (tray = new NotifyIcon()) using (var timer = new System.Windows.Forms.Timer())
            {
                quit.Reset(); open.Reset(); reload.Reset();
                set = Settings.Load(Path.Combine(dir, "settings.txt")); T.Use(set.Lang);
                lights = new Lights(set); panel = new Panel(this, set, lights);
                SetIcon(); tray.MouseUp += delegate(object o, MouseEventArgs e) { panel.Open(Cursor.Position); }; tray.Visible = true;
                timer.Interval = 15;
                timer.Tick += delegate
                {
                    if (failed) return;
                    try
                    {
                        Tick();
                        if (open.WaitOne(0) && !panel.Visible) { Rectangle w = Screen.PrimaryScreen.WorkingArea; panel.Open(new Point(w.Right, w.Bottom)); }
                        if (reload.WaitOne(0)) { set.Read(); T.Use(set.Lang); SetIcon(); panel.Redraw(); Rebuild = Repaint = true; }
                        if (quit.WaitOne(0) || (testSeconds > 0 && clock.Elapsed.TotalSeconds > testSeconds)) Quit();
                    }
                    catch (Exception e) { failed = true; Fail(e); Application.ExitThread(); }
                };
                Tick2(); timer.Start(); ready.Set();
                Application.Run(); ready.Reset();
                double sec = clock.Elapsed.TotalSeconds;
                Log(string.Format(CultureInfo.InvariantCulture, "bye: {0:0} s, {1:0.0} fps, {2:0.00} ms a frame, cpu {3:0.0}% of one core, push errors {4}", sec, frames / sec, work * 1000 / Math.Max(1, frames),
                    100 * (Process.GetCurrentProcess().TotalProcessorTime.TotalSeconds - cpu0) / sec, PushErrors));
                foreach (Strip s in strips) { if (testSeconds > 0) Log("strip " + s.Where()); s.Dispose(); }
                panel.Dispose();
            }
        }
        double cpu0;
        void Tick2() { clock.Restart(); last = -1; cpu0 = Process.GetCurrentProcess().TotalProcessorTime.TotalSeconds; Tick(); }
        static EventWaitHandle Signal(string n) { bool c; return new EventWaitHandle(false, n == "Ready" ? EventResetMode.ManualReset : EventResetMode.AutoReset, "Local\\Garland." + n, out c); }
        static void Fail(Exception e)
        {
            Log("FAILED: " + e);
            if (Environment.UserInteractive) MessageBox.Show(T.Broke + "\n" + e.Message + "\n\n" + T.Details + " " + logPath, T.Name, MessageBoxButtons.OK, MessageBoxIcon.Error);
        }

        public static void Start(string dir, string script, int testSeconds)
        {
            logPath = Path.Combine(dir, "garland.log"); Autostart.Script = script; T.Use(0);
            if (File.Exists(logPath) && new FileInfo(logPath).Length > 200000) File.Delete(logPath);
            bool mine;
            using (var one = new Mutex(true, "Local\\Garland.Instance", out mine))
            {
                if (!mine) return;
                try { Native.EnableDpi(); Log("start"); new App().Loop(dir, testSeconds); } catch (Exception e) { Fail(e); }
            }
        }

        // ---- diagnostics: pictures and checks without touching the desktop
        public static string Pictures(string dir)
        {
            var log = new StringBuilder(); Native.EnableDpi(); logPath = Path.Combine(dir, "shot.log");
            log.AppendLine("monitors: " + Describe(Mon.All()));
            foreach (float scale in new float[] { 1f, 1.25f })
            {
                Mon m; m.Bounds = m.Work = scale == 1 ? new Rectangle(0, 0, 1920, 1080) : new Rectangle(0, 0, 2560, 1440); m.Scale = scale; string tag = scale == 1 ? "a" : "b";
                for (int style = 0; style < Settings.Styles; style++)
                {
                    var set = Settings.Load(null); set.Style = style; set.Mode = scale == 1 ? 7 : 1; if (scale > 1) set.Palette = 1;
                    var l = new Lights(set); var bt = Stopwatch.StartNew();
                    using (var s = new Strip(m, 0, 0, set, l))
                    {
                        double built = bt.Elapsed.TotalMilliseconds;
                        for (int k = 0; k < 71; k++) l.Step(0.033f, s.Count);
                        var sw = Stopwatch.StartNew(); for (int k = 0; k < 40; k++) s.Render();
                        log.AppendLine(string.Format(CultureInfo.InvariantCulture, "{0} {1}: {2} bulbs, built in {3:0} ms, {4:0.00} ms a frame", tag, set.Style, s.Count, built, sw.Elapsed.TotalMilliseconds / 40));
                        Save(s.Picture(), Path.Combine(dir, "style_" + tag + style + ".png"));
                    }
                    if (scale == 1) foreach (float edge in new float[] { 0, 1 })       // the ends of the sliders must hold too
                    {
                        set.Shape[style] = new float[] { edge, edge, edge }; set.Common[2] = edge;
                        using (var s = new Strip(m, 0, 0, set, l)) { l.Step(1, s.Count); var sw = Stopwatch.StartNew(); s.Render(); log.AppendLine("  sliders at " + edge + ": " + s.Count + " bulbs, " + sw.ElapsedMilliseconds + " ms"); Save(s.Picture(), Path.Combine(dir, "edge_" + style + (int)edge + ".png")); }
                    }
                }
            }
            for (int lang = 1; lang < 4; lang++)
            {
                T.Use(lang); var ps = Settings.Load(null); ps.Mode = 2; ps.Style = 2; var pl = new Lights(ps); var app = new App();
                app.set = ps; app.lights = pl;
                using (app.tray = new NotifyIcon()) using (var p = new Panel(app, ps, pl))
                {
                    app.panel = p; p.SetScale(1.5f); for (int k = 0; k < 40; k++) pl.Step(0.033f, 8);
                    p.Render(); Save(p.Picture(), Path.Combine(dir, "panel_" + lang + ".png")); if (lang > 1) continue;
                    p.Down(90, 242); p.Up(); Check(log, "button -> next mode", ps.Mode == 3);
                    p.Down(300, 204); p.Up(); Check(log, "list -> mode 5", ps.Mode == 4);
                    p.Down(170, 340); p.Up(); Check(log, "tile -> swags, rebuild asked", ps.Style == 1 && app.Rebuild); app.Rebuild = false;
                    p.Down(152, 408); p.Up(); Check(log, "swatch 3", ps.Palette == 2);
                    p.Down(114, 454); p.Up(); Check(log, "speed to min, no rebuild", ps.Common[0] == 0 && !app.Rebuild);
                    p.Down(150, 486); p.Move(400, 486); p.Up(); Check(log, "brightness drag to max", ps.Common[1] == 1);
                    p.Down(400, 486); p.Up(); Check(log, "length of swags to max, others untouched", ps.Shape[1][1] == 1 && ps.Shape[2][1] == 0.35f && app.Rebuild);
                    p.Down(80, 90); p.Up(); Check(log, "plug pulled", !ps.On);
                    for (int k = 0; k < 60; k++) { pl.Step(0.033f, 8); p.Animate(0.033f); }
                    Check(log, "lights went out", pl.Level(0) == 0);
                    p.Render(); Save(p.Picture(), Path.Combine(dir, "panel_off.png"));
                }
            }
            return log.ToString();
        }
        static void Check(StringBuilder b, string what, bool ok) { b.AppendLine((ok ? "ok    " : "WRONG ") + what); }
        static void Save(Bitmap b, string f) { using (b) b.Save(f, ImageFormat.Png); }
    }
}
'@

try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $cp = New-Object CodeDom.Compiler.CompilerParameters
    $cp.CompilerOptions = '/unsafe /optimize+'
    $cp.GenerateInMemory = $true
    [void]$cp.ReferencedAssemblies.AddRange(@('System.dll', 'System.Core.dll', 'Microsoft.CSharp.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll'))
    Add-Type -TypeDefinition $source -CompilerParameters $cp
    if ($shot) { $text = [Garland.App]::Pictures((Resolve-Path $shot).Path); $text; if ($text -match "WRONG") { exit 1 } }
    else { [Garland.App]::Start($dataDir, $PSCommandPath, $testSeconds) }
}
catch {
    [IO.File]::AppendAllText($logFile, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') FAILED: $($_ | Out-String)`r`n")
    if ($shot) { throw }
    try { [void][Windows.Forms.MessageBox]::Show("The garland did not start:`n$($_.Exception.Message)`n`nDetails: $logFile", 'Garland') } catch { }
    exit 1
}
