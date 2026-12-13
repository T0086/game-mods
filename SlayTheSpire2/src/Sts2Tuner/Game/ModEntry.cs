using System;
using System.Collections.Generic;
using System.Diagnostics;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Nodes;

namespace Sts2Tuner;

/// <summary>
/// 两件只做观测、不插手游戏逻辑的事：
///   1. 启动计时：从 mod 初始化到进主菜单，各阶段花多久，写进日志
///   2. 全屏/显示器诊断：有几块屏、当前在哪块、窗口多大、是否反复改尺寸
/// 结果先量出来再谈优化，不猜。
/// </summary>
[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "Sts2Tuner";
    public const string Version = "0.7.0";

    private static readonly Stopwatch Clock = Stopwatch.StartNew();
    private static readonly List<string> Marks = new List<string>();
    private static DateTime _procStart;
    private static bool _procStartOk;

    public static void Initialize()
    {
        try
        {
            Log.Info($"[Tuner] 初始化开始（进程已跑 {Clock.ElapsedMilliseconds} ms）");

            // 进程真实启动时刻：mod 的 Stopwatch 只从静态初始化算起，量不到游戏本体花了多久
            try
            {
                _procStart = Process.GetCurrentProcess().StartTime;
                _procStartOk = true;
            }
            catch (Exception)
            {
                _procStartOk = false;
            }

            var harmony = new Harmony(ModId);
            int ok = 0;
            foreach (Type type in typeof(ModEntry).Assembly.GetTypes())
            {
                if (!type.IsClass || type.GetCustomAttributes(typeof(HarmonyPatch), true).Length == 0)
                {
                    continue;
                }

                try
                {
                    harmony.CreateClassProcessor(type).Patch();
                    ok++;
                }
                catch (Exception ex)
                {
                    Log.Error($"[Tuner] 补丁挂不上 {type.Name}：{ex.Message}");
                }
            }

            Mark("补丁挂完");
            Report("初始化时");
            ScheduleSamples();
            Log.Info($"[Tuner] 已加载 v{Version}：补丁 {ok} 个");
        }
        catch (Exception ex)
        {
            Log.Error("[Tuner] 初始化出错：" + ex);
        }
    }

    private static void Mark(string what)
    {
        Marks.Add($"{what}={Clock.ElapsedMilliseconds}ms");
        Log.Info($"[Tuner] {what}：{Clock.ElapsedMilliseconds} ms");
    }

    /// <summary>主菜单第一次就绪时收尾：把整条时间线和显示信息一起写出来。</summary>
    public static void Report(string when = "主菜单")
    {
        try
        {
            Mark(when);
            Log.Info("[Tuner] ===== 启动时间线 =====");
            Log.Info("[Tuner] " + string.Join("  ", Marks));

            int screens = DisplayServer.GetScreenCount();
            int current = DisplayServer.WindowGetCurrentScreen();
            Vector2I size = DisplayServer.WindowGetSize();
            Vector2I screenSize = DisplayServer.ScreenGetSize(current);
            float scale = DisplayServer.ScreenGetScale(current);
            bool fullscreen = DisplayServer.WindowGetMode() == DisplayServer.WindowMode.Fullscreen;

            Log.Info($"[Tuner] 屏幕：共 {screens} 块，当前在 #{current}");
            Log.Info($"[Tuner] 窗口：{size.X}x{size.Y}，全屏={fullscreen}");
            Log.Info($"[Tuner] 这块屏：{screenSize.X}x{screenSize.Y}，缩放 {scale:0.##}");

            for (int i = 0; i < screens; i++)
            {
                Vector2I s = DisplayServer.ScreenGetSize(i);
                Log.Info($"[Tuner]   #{i}: {s.X}x{s.Y} 缩放 {DisplayServer.ScreenGetScale(i):0.##}");
            }

            if (fullscreen && screenSize != size)
            {
                Log.Warn($"[Tuner] 全屏尺寸({size.X}x{size.Y})和屏幕({screenSize.X}x{screenSize.Y})不一致——这就是画面偏移/被裁的来路");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[Tuner] 出报告出错：" + ex.Message);
        }
    }
    /// <summary>
    /// 启动后隔几个时间点各量一次窗口。
    /// 只在 init 时量是不够的：那时游戏还没应用显示设置，量到的「全屏=False」是假象。
    /// 真正要看的是「应用显示设置之后，窗口落在哪块屏、什么模式」。
    /// </summary>
    private static void ScheduleSamples()
    {
        foreach (int ms in new[] { 1500, 3000, 6000, 10000, 15000 })
        {
            int delay = ms;
            // 刷新窗口已停用：实测游戏自己在 6 秒时就切好了 Fullscreen 1920x1080，
            // 我这套「先窗口化再全屏」反而把它刷成 Windowed (1912,-31)，越弄越漂。
            // 只采样，不动窗口。
            int stage = 0;
            System.Threading.Tasks.Task.Run(async () =>
            {
                await System.Threading.Tasks.Task.Delay(delay);
                try
                {
                    Callable.From(() => Sample($"启动后 {delay} ms", stage)).CallDeferred();
                }
                catch (Exception ex)
                {
                    Log.Error($"[Tuner] 延时采样调度失败（{delay} ms）：{ex.Message}");
                }
            });
        }
    }

    private static void Sample(string when, int refreshStage = 0)
    {
        try
        {
            int current = DisplayServer.WindowGetCurrentScreen();
            Vector2I size = DisplayServer.WindowGetSize();
            Vector2I pos = DisplayServer.WindowGetPosition();
            Vector2I screenSize = DisplayServer.ScreenGetSize(current);
            DisplayServer.WindowMode mode = DisplayServer.WindowGetMode();
            string uptime = _procStartOk
                ? $" 进程已跑 {(DateTime.Now - _procStart).TotalMilliseconds:0} ms"
                : string.Empty;
            Log.Info($"[Tuner] {when}：模式={mode} 位置=({pos.X},{pos.Y}) " +
                     $"尺寸={size.X}x{size.Y} 屏=#{current}（{screenSize.X}x{screenSize.Y}）{uptime}");

            if (refreshStage > 0)
            {
                RefreshFullscreen(refreshStage);
            }
        }
        catch (Exception ex)
        {
            Log.Error("[Tuner] 采样出错：" + ex.Message);
        }
    }

    private static int _refreshStage;

    /// <summary>
    /// 刷新一次全屏：先切窗口化，再切回全屏。
    /// 这是 T0086 手动做的动作——游戏刚起来时全屏落在哪块屏、尺寸算没算对，
    /// 重切一次就归位了。只动模式，不碰屏幕编号也不碰尺寸，避免像上次那样被推到副屏。
    /// </summary>
    private static void RefreshFullscreen(int stage)
    {
        try
        {
            if (stage == 1 && _refreshStage == 0)
            {
                _refreshStage = 1;
                DisplayServer.WindowSetMode(DisplayServer.WindowMode.Windowed);
                Log.Info("[Tuner] 刷新窗口：先切窗口化");
            }
            else if (stage == 2 && _refreshStage == 1)
            {
                _refreshStage = 2;
                DisplayServer.WindowSetMode(DisplayServer.WindowMode.Fullscreen);
                Log.Info("[Tuner] 刷新窗口：再切回全屏（应恢复铺满主屏）");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[Tuner] 刷新窗口失败：" + ex.Message);
        }
    }
}
[HarmonyPatch(typeof(NGame), "_Ready")]
internal static class MainMenuReadyPatch
{
    private static void Postfix()
    {
        ModEntry.Report();
    }
}
