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
    public const string Version = "1.16.0";


    /// <summary>把「模型库里到底有哪些遗物」打进日志，用来确认 mod 遗物有没有被收进来。</summary>
    private static void DumpRelicCatalog()
    {
        try
        {
            int total = 0;
            int fromMods = 0;
            var byAsm = new System.Collections.Generic.Dictionary<string, int>();
            var modNames = new System.Collections.Generic.List<string>();
            foreach (MegaCrit.Sts2.Core.Models.RelicModel relic in MegaCrit.Sts2.Core.Models.ModelDb.AllRelics)
            {
                if (relic == null)
                {
                    continue;
                }

                total++;
                string asm = relic.GetType().Assembly.GetName().Name ?? "?";
                if (!byAsm.ContainsKey(asm))
                {
                    byAsm[asm] = 0;
                }

                byAsm[asm]++;
                string ns = relic.GetType().Namespace ?? string.Empty;
                if (!ns.StartsWith("MegaCrit", StringComparison.Ordinal))
                {
                    fromMods++;
                    modNames.Add(ns + "." + relic.GetType().Name);
                }
            }

            Log.Info($"[WishRoulette][relics] 模型库遗物总数 {total}，其中非官方命名空间 {fromMods} 个");
            foreach (var kv in byAsm)
            {
                Log.Info($"[WishRoulette][relics]   程序集 {kv.Key}：{kv.Value} 个");
            }

            foreach (string n in modNames)
            {
                Log.Info($"[WishRoulette][relics]   mod 遗物：{n}");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette][relics] 统计遗物出错：" + ex.Message);
        }
    }
    public static void Initialize()
    {
        int ok = 0;
        int bad = 0;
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

            DumpRelicCatalog();
            Log.Info($"[WishRoulette] 已加载 v{Version}：补丁 {ok} 个成功 / {bad} 个失败" +
                     "（火堆许愿：投入/安慰奖/当场奖励；SL 快照 F8/F9）");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 初始化失败：" + ex);
        }
    }
}
