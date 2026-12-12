using System;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Nodes.RestSite;
using MegaCrit.Sts2.Core.Nodes.Rooms;

namespace WishRoulette.Game;

/// <summary>
/// 原生火堆选项的两个补丁：
///   1. 悬停时的说明文字——游戏的说明是按 OptionId 查本地化 key 的，我们没词条，
///      所以要在这之后把文字换成自己的。
///   2. 点击——房间只给「它自己按 Options 建出来的按钮」接信号；
///      我们额外塞进去的那个要自己连 Released。
/// </summary>
[HarmonyPatch(typeof(NRestSiteRoom), "RestSiteButtonHovered")]
internal static class WishHoverDescription
{
    private static void Postfix(NRestSiteRoom __instance, NRestSiteButton button)
    {
        try
        {
            if (button?.Option is not WishRestSiteOption)
            {
                return;
            }

            var label = __instance.GetNodeOrNull<RichTextLabel>("%Description");
            if (label != null)
            {
                label.Text = WishDescription;
                Log.Info("[WishRoulette] 火堆说明文字已替换");
            }
            else
            {
                Log.Info("[WishRoulette] 没找到 %Description，说明文字保持原样");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 替换说明文字出错：" + ex.Message);
        }
    }

    public const string WishDescription = "选一张心愿牌，交钱/付血/扣血上限提高中奖率；没中给安慰奖并累积愿力。每个火堆一次。";
}
