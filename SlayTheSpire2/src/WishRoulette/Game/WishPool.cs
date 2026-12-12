using System;
using System.Collections.Generic;
using System.Linq;
using Godot;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Runs;
using WishRoulette.Core;

namespace WishRoulette.Game;

/// <summary>心愿牌的选取结果。</summary>
internal sealed class WishCardOption
{
    public string Id;
    public string Title;
    public CardModel Model;
}

/// <summary>
/// 从本地玩家的角色卡池里取可选心愿牌。
/// 目前只取本角色池（无色 / 其他角色留到「付费扩池」那一步）。
/// </summary>
internal static class WishPool
{
    public static List<WishCardOption> BuildFor(Player player)
    {
        var result = new List<WishCardOption>();
        if (player?.Character?.CardPool == null)
        {
            return result;
        }

        foreach (CardModel card in player.Character.CardPool.AllCards)
        {
            if (card == null)
            {
                continue;
            }

            result.Add(new WishCardOption
            {
                Id = card.Id.ToString(),
                Title = SafeTitle(card),
                Model = card,
            });
        }

        result.Sort((a, b) => string.CompareOrdinal(a.Title, b.Title));
        return result;
    }

    /// <summary>按心愿 id 在卡池里找回 CardModel。</summary>
    public static CardModel FindCard(Player player, string id)
    {
        if (player?.Character?.CardPool == null || string.IsNullOrEmpty(id))
        {
            return null;
        }

        foreach (CardModel card in player.Character.CardPool.AllCards)
        {
            if (card != null && card.Id.ToString() == id)
            {
                return card;
            }
        }

        return null;
    }

    private static string SafeTitle(CardModel card)
    {
        try
        {
            return card.Title?.ToString() ?? card.Id.ToString();
        }
        catch (Exception)
        {
            return card.Id.ToString();
        }
    }
}
