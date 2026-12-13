using System;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Nodes;

namespace WindowFix;

/// <summary>
/// 启动后把跑偏的全屏窗口拉回主屏。
///
/// 起因：游戏换机器后，有时候全屏窗口会落在主屏右侧的屏外（副屏在左边，右边没屏），
/// 或者尺寸不是屏幕尺寸。手动修的办法是在主界面切一次「窗口化」再切回「全屏」，就归位了。
///
/// 和 Sts2Tuner 的区别：Tuner 是启动后 6 秒**无条件**刷一次，那时游戏还没稳定，
/// 反而把本来正常的全屏刷成了 Windowed (1912,-31)。
/// 这里只在**确实不对**的时候才动手，而且只动一次。
/// </summary>
[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "WindowFix";
    public const string Version = "0.1.1";

    private static int _fixCount;
    private static bool _fixing;

    public static void Initialize()
    {
        try
        {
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
                    Log.Error($"[WindowFix] 补丁挂不上 {type.Name}：{ex.Message}");
                }
            }

            Log.Info($"[WindowFix] 已加载 v{Version}：补丁 {ok} 个");

            // 查两次：Tuner 采样显示窗口在 10 秒时还正常（Fullscreen 1920x1080），
            // 15 秒就漂成 Windowed (1912,-31)，28 秒才进主菜单——中间还会再变一次。
            // 所以不押单个时间点，20 秒和 32 秒各查一次，最多修两次。
            ScheduleCheck(20000);
            ScheduleCheck(32000);
        }
        catch (Exception ex)
        {
            Log.Error("[WindowFix] 初始化出错：" + ex);
        }
    }

    /// <summary>等游戏把窗口定下来再查。Tuner 实测 15 秒左右才定，这里排 20 秒。</summary>
    public static void ScheduleCheck(int delayMs)
    {
        Task.Run(async () =>
        {
            try
            {
                await Task.Delay(delayMs);
                Log.Info($"[WindowFix] 到点检查（启动后 {delayMs} ms）");
                Callable.From(() => CheckAndFix()).CallDeferred();
            }
            catch (Exception ex)
            {
                Log.Error("[WindowFix] 调度检查失败：" + ex);
            }
        });
    }

    private static void CheckAndFix()
    {
        try
        {
            if (_fixing)
            {
                return;
            }

            if (_fixCount >= 2)
            {
                return;
            }

            int screens = DisplayServer.GetScreenCount();
            int current = DisplayServer.WindowGetCurrentScreen();
            Vector2I size = DisplayServer.WindowGetSize();
            Vector2I pos = DisplayServer.WindowGetPosition();
            Vector2I screenSize = DisplayServer.ScreenGetSize(current);
            DisplayServer.WindowMode mode = DisplayServer.WindowGetMode();

            Log.Info($"[WindowFix] 检查：模式={mode} 位置=({pos.X},{pos.Y}) 尺寸={size.X}x{size.Y} "
                + $"屏=#{current}/{screens}（该屏 {screenSize.X}x{screenSize.Y}）");

            // 判定「不对」的三种情况：
            //   1. 不是全屏
            //   2. 尺寸和这块屏不一致
            //   3. 落在主屏之外
            bool notFullscreen = mode != DisplayServer.WindowMode.Fullscreen;
            bool wrongSize = size.X != screenSize.X || size.Y != screenSize.Y;
            bool offPrimary = current != 0 || pos.X < 0 || pos.Y < 0;

            if (!notFullscreen && !wrongSize && !offPrimary)
            {
                Log.Info("[WindowFix] 窗口正常，不动它");
                return;
            }

            if (_fixing)
            {
                return;
            }

            _fixing = true;
            _fixCount++;
            Log.Info($"[WindowFix] 窗口不对（非全屏={notFullscreen} 尺寸不符={wrongSize} 不在主屏={offPrimary}），"
                + "执行一次刷新：先切窗口化，再切回全屏");

            DisplayServer.WindowSetMode(DisplayServer.WindowMode.Windowed);

            Task.Run(async () =>
            {
                try
                {
                    await Task.Delay(900);
                    Callable.From(() =>
                    {
                        try
                        {
                            DisplayServer.WindowSetMode(DisplayServer.WindowMode.Fullscreen);
                            Vector2I after = DisplayServer.WindowGetSize();
                            int screenAfter = DisplayServer.WindowGetCurrentScreen();
                            Vector2I posAfter = DisplayServer.WindowGetPosition();
                            Log.Info($"[WindowFix] 刷新完成：尺寸={after.X}x{after.Y} 屏=#{screenAfter} "
                                + $"位置=({posAfter.X},{posAfter.Y})");
                            _fixing = false;
                        }
                        catch (Exception ex)
                        {
                            Log.Error("[WindowFix] 切回全屏失败：" + ex.Message);
                        }
                    }).CallDeferred();
                }
                catch (Exception ex)
                {
                    Log.Error("[WindowFix] 延时切回失败：" + ex.Message);
                }
            });
        }
        catch (Exception ex)
        {
            Log.Error("[WindowFix] 检查出错：" + ex);
        }
    }
}
