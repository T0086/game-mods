using System;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Rewards;

namespace WishRoulette;

/// <summary>
/// mod 入口。有 [ModInitializer] 时游戏不会自动 PatchAll，要自己来。
/// </summary>
[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "WishRoulette";

    public static void Initialize()
    {
        try
        {
            var harmony = new Harmony(ModId);
            harmony.PatchAll(typeof(ModEntry).Assembly);
            Log.Info("[WishRoulette] 已加载 v0.4.0（火堆许愿：投入/安慰奖/当场奖励；SL 快照 F8/F9）");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 初始化失败：" + ex);
        }
    }
}

/// <summary>探路：每次生成战利品时报一下条目，方便对照「心愿奖励有没有真的加进去」。</summary>
[HarmonyPatch(typeof(RewardsSet), nameof(RewardsSet.WithRewardsFromRoom))]
internal static class RewardsLogPatch
{
    private static void Postfix(RewardsSet __result)
    {
        try
        {
            int n = __result?.Rewards?.Count ?? -1;
            Log.Info($"[WishRoulette] 战利品生成：玩家 net={__result?.Player?.NetId} 共 {n} 条");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 战利品探路出错：" + ex);
        }
    }
}
