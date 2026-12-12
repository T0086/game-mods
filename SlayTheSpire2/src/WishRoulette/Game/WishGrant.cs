using System;
using System.Collections.Generic;
using System.Linq;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Factories;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Models;
using MegaCrit.Sts2.Core.Rewards;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;

namespace WishRoulette.Game;

/// <summary>
/// 「把一张心愿牌发出去」这件事只在这里做一次——抽中、自测、以后别的入口都调它，
/// 免得两处逻辑各写一遍又慢慢走偏。
/// </summary>
internal static class WishGrant
{
    /// <summary>抽中：给这个玩家弹一条只有心愿牌的奖励。</summary>
    public static async System.Threading.Tasks.Task OfferWishCard(Player player, string cardId)
    {
        try
        {
            CardModel card = WishPool.FindCard(player, cardId);
            if (card == null)
            {
                Log.Error($"[WishRoulette] 心愿牌 {cardId} 在池子里找不到，这次没发出去");
                return;
            }

            CardCreationOptions options = CardCreationOptions.ForRoom(player, RoomType.Monster);
            var reward = new CardReward(
                new List<CardModel> { card.ToMutable() },
                CardCreationSource.Other,
                player,
                options);

            Log.Info($"[WishRoulette] 发放心愿牌 {cardId}（{card.Title}）");
            await RewardsCmd.OfferCustom(player, new List<Reward> { reward });
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 发放心愿牌出错：" + ex);
        }
    }

    /// <summary>没中：发一张按稀有度权重随机的安慰牌（可跳过）。</summary>
    public static async System.Threading.Tasks.Task OfferConsolationCard(Player player)
    {
        try
        {
            CardCreationOptions options = CardCreationOptions.ForRoom(player, RoomType.Monster);
            List<CardCreationResult> cards = CardFactory.CreateForReward(player, 1, options).ToList();
            if (cards.Count == 0)
            {
                Log.Info("[WishRoulette] 安慰牌没抽到（CreateForReward 返回空）");
                return;
            }

            var reward = new CardReward(
                cards.Select(c => c.Card),
                CardCreationSource.Other,
                player,
                options);

            Log.Info("[WishRoulette] 发放安慰牌");
            await RewardsCmd.OfferCustom(player, new List<Reward> { reward });
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 发放安慰牌出错：" + ex);
        }
    }
}
