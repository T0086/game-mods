using System;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Nodes.Screens;
using MegaCrit.Sts2.Core.Nodes.Screens.CardSelection;

namespace WishRoulette.Game;

/// <summary>
/// 我们在火堆上那块 UI 的引用 + 和游戏覆盖层（奖励界面）的遮挡处理。
///
/// 实机上发现两个层级问题：
///   1. 我们放在 CanvasLayer(100)，比奖励覆盖层还高，会盖住奖励卡牌、挡住点击；
///   2. 「许愿」按钮留在房间里不收起，也会浮在奖励界面上。
/// 处理：奖励界面 AfterOverlayShown 钩子里把自己藏起来，收回去时再放出来。
/// </summary>
internal static class WishUi
{
    public static Control Host;
    public static Control Entry;

    /// <summary>被覆盖层藏起来之前，面板是不是开着——收回来时照原样恢复。</summary>
    private static bool _panelWasVisible;

    private static Texture2D _jackpotPortrait;
    private static bool _portraitLooked;

    public static void HideForOverlay()
    {
        try
        {
            if (Host != null && Host.IsInsideTree())
            {
                _panelWasVisible = Host.Visible;
                Host.Visible = false;
            }

            if (Entry != null && Entry.IsInsideTree())
            {
                Entry.Visible = false;
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 收 UI 出错：" + ex.Message);
        }
    }

    public static void RestoreAfterOverlay()
    {
        try
        {
            if (Entry != null && Entry.IsInsideTree())
            {
                Entry.Visible = true;
            }

            // 面板恢复成「被藏起来之前那样」：本来是关的就别自己弹出来，
            // 本来是开的（比如点了自测、奖励界面又盖上来）就还回来。
            if (Host != null && Host.IsInsideTree())
            {
                Host.Visible = _panelWasVisible;
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 恢复 UI 出错：" + ex.Message);
        }
    }

    /// <summary>
    /// 拿「大奖」那张卡的立绘当按钮图标。找不到就退回 null，按钮还是能点。
    /// </summary>
    public static Texture2D JackpotPortrait()
    {
        if (_portraitLooked)
        {
            return _jackpotPortrait;
        }

        _portraitLooked = true;
        try
        {
            foreach (CardModel card in ModelDb.AllCards)
            {
                if (card == null)
                {
                    continue;
                }

                string title = string.Empty;
                try
                {
                    title = card.Title ?? string.Empty;
                }
                catch (Exception)
                {
                    continue;
                }

                if (title.Contains("大奖") || card.Id.ToString().IndexOf("JACKPOT", StringComparison.OrdinalIgnoreCase) >= 0)
                {
                    _jackpotPortrait = card.Portrait;
                    Log.Info($"[WishRoulette] 按钮图标用 {card.Id}（{title}）的立绘");
                    break;
                }
            }

            if (_jackpotPortrait == null)
            {
                Log.Info("[WishRoulette] 没找到「大奖」那张卡，按钮不用图标");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 取立绘出错：" + ex.Message);
        }

        return _jackpotPortrait;
    }
}

/// <summary>奖励覆盖层一出现就把我们藏起来（不然会盖在奖励卡牌上）。</summary>
[HarmonyPatch(typeof(NRewardsScreen), nameof(NRewardsScreen.AfterOverlayShown))]
internal static class HideOnRewardsShown
{
    private static void Postfix()
    {
        WishUi.HideForOverlay();
    }
}

[HarmonyPatch(typeof(NRewardsScreen), nameof(NRewardsScreen.AfterOverlayHidden))]
internal static class RestoreOnRewardsHidden
{
    private static void Postfix()
    {
        WishUi.RestoreAfterOverlay();
    }
}

/// <summary>「选择一张牌」那个界面也是覆盖层，同样会把我们的面板盖在下面变成糊字。</summary>
[HarmonyPatch(typeof(NCardRewardSelectionScreen), nameof(NCardRewardSelectionScreen.AfterOverlayShown))]
internal static class HideOnCardSelectShown
{
    private static void Postfix()
    {
        WishUi.HideForOverlay();
    }
}

[HarmonyPatch(typeof(NCardRewardSelectionScreen), nameof(NCardRewardSelectionScreen.AfterOverlayHidden))]
internal static class RestoreOnCardSelectHidden
{
    private static void Postfix()
    {
        WishUi.RestoreAfterOverlay();
    }
}
