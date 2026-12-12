using System;
using System.Reflection;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using WishRoulette.Game;

namespace WishRoulette;

/// <summary>
/// mod 入口。有 [ModInitializer] 时游戏不会自动 PatchAll，要自己来。
///
/// 这里**逐个补丁类**装，而不是 PatchAll 一把梭：
/// PatchAll 碰到一个挂不上的目标会抛异常，后面的补丁就全不装了，
/// 结果就是「mod 加载了、但什么也不干」，很难从日志看出是哪一个坏了。
/// 逐个装的话，坏的只写一行错误，好的照常工作。
/// </summary>
[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "WishRoulette";
    public const string Version = "0.6.1";

    public static void Initialize()
    {
        int ok = 0;
        int bad = 0;
        try
        {
            // 必须在游戏读档之前跑：上次按过 F9 的话，这里把快照盖回去
            Shared.TryStartupRestore();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 启动还原失败：" + ex);
        }

        try
        {
            var harmony = new Harmony(ModId);
            Assembly asm = typeof(ModEntry).Assembly;
            foreach (Type type in asm.GetTypes())
            {
                if (!type.IsClass || type.GetCustomAttributes(typeof(HarmonyPatch), true).Length == 0)
                {
                    continue;
                }

                try
                {
                    harmony.CreateClassProcessor(type).Patch();
                    ok++;
                    Log.Info($"[WishRoulette] 补丁已挂：{type.Name}");
                }
                catch (Exception ex)
                {
                    bad++;
                    Log.Error($"[WishRoulette] 补丁挂不上：{type.Name} —— {ex.GetType().Name}: {ex.Message}" +
                              (ex.InnerException != null ? $"（内层 {ex.InnerException.GetType().Name}: {ex.InnerException.Message}）" : string.Empty));
                }
            }

            Log.Info($"[WishRoulette] 已加载 v{Version}：补丁 {ok} 个成功 / {bad} 个失败" +
                     "（火堆许愿：投入/安慰奖/当场奖励；SL 快照 F8/F9）");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 初始化失败：" + ex);
        }
    }
}
