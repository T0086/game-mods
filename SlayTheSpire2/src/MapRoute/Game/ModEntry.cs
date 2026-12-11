using System;
using System.Collections.Generic;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Map;
using MegaCrit.Sts2.Core.Nodes.Screens.Map;
using MegaCrit.Sts2.Core.Entities.Merchant;
using MapRoute.Game;

namespace MapRoute;

/// <summary>
/// mod 入口。游戏侧规则（ModInitializerAttribute 的注释写得很明确）：
///   有 [ModInitializer] → 游戏只调这里指定的方法，不会自动 PatchAll；
///   没有 → 游戏自己 new Harmony(id) 然后 PatchAll。
/// 我们要自己控制补丁时机和失败日志，所以用前者 + 手动 PatchAll。
/// </summary>
[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "MapRoute";

    public static void Initialize()
    {
        MerchantPrice.Load();
        try
        {
            var harmony = new Harmony(ModId);
            harmony.PatchAll(typeof(ModEntry).Assembly);
            Log.Info("[MapRoute] 已加载 v0.5：路线筛选（5 种房间 × 最多/最少，图上画线）" +
                     $"+ 商人删牌 {MerchantPrice.BaseCost} + {MerchantPrice.PriceIncrease} × 已删次数" +
                     $"（PriceIncrease 读回 {MerchantCardRemovalEntry.PriceIncrease}）" +
                     $"+ 每局一次「钱不够也买、交光钱」+ 底部按钮 {ShopExtras.FlatPrice} 买最贵");
        }
        catch (Exception ex)
        {
            Log.Error("[MapRoute] 初始化失败：" + ex);
        }
    }
}

/// <summary>
/// 地图界面上屏时抓 ActMap。选 SetMap 而不是地图生成那一刻：
/// 生成点只在开局/换幕/重做地图时走一次，而 SetMap 在读档、调试、多人同步等路径上都会调，
/// 抓到这里就一定和玩家看到的那张图一致。
/// </summary>
[HarmonyPatch(typeof(NMapScreen), nameof(NMapScreen.SetMap))]
internal static class NMapScreenSetMapPatch
{
    private static void Postfix(NMapScreen __instance, ActMap map)
    {
        try
        {
            Core.MapGraph graph = MapLogReporter.Report(map);
            if (graph != null)
            {
                MapOverlay.OnMapShown(__instance, graph);
            }
        }
        catch (Exception ex)
        {
            Log.Error("[MapRoute] 分析/标记出错：" + ex);
        }
    }
}
