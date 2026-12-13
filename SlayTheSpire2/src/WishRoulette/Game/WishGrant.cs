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
    /// <summary>
    /// 卡牌副本必须带 owner：CardReward.OnSelect 往牌堆里放牌时会检查，
    /// 没 owner 直接抛「has no owner」，界面上就成了点不动、也跳不过。
    /// </summary>
    private static CardModel MutableWithOwner(CardModel card, Player player)
    {
        try
        {
            System.Reflection.MethodInfo overload = card.GetType().GetMethod(
                "ToMutable",
                System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance,
                null,
                new[] { typeof(Player) },
                null);
            if (overload != null)
            {
                return (CardModel)overload.Invoke(card, new object[] { player });
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] ToMutable(player) 失败，改用无参版本：" + ex.Message);
        }

        CardModel copy = card.ToMutable();
        try
        {
            System.Reflection.PropertyInfo owner = typeof(CardModel).GetProperty(
                "Owner",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic);
            if (owner != null && owner.CanWrite)
            {
                owner.SetValue(copy, player);
                return copy;
            }

            System.Reflection.FieldInfo field = typeof(CardModel).GetField(
                "<Owner>k__BackingField",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic);
            field?.SetValue(copy, player);
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 补 owner 失败：" + ex.Message);
        }

        return copy;
    }

    /// <summary>
    /// 走游戏自己的建牌入口 RunState.CreateCard(proto, player)：
    /// 它会同时把卡注册进 RunState、带上 owner。
    /// 少了 RunState 这一步会抛「COLOSSUS must be added to a RunState before adding it to your deck」，
    /// 界面就卡在点不动。
    /// </summary>
    private static CardModel MakeCardForReward(CardModel proto, Player player)
    {
        try
        {
            RunState state = null;
            try
            {
                System.Reflection.PropertyInfo sp = typeof(RunManager).GetProperty("State",
                    System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic);
                state = sp?.GetValue(RunManager.Instance) as RunState;
            }
            catch (Exception)
            {
                state = null;
            }

            if (state != null)
            {
                System.Reflection.MethodInfo create = typeof(RunState).GetMethod(
                    "CreateCard",
                    System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance,
                    null,
                    new[] { typeof(CardModel), typeof(Player) },
                    null);
                if (create != null)
                {
                    CardModel made = (CardModel)create.Invoke(state, new object[] { proto, player });
                    if (made != null)
                    {
                        return made;
                    }
                }
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] RunState.CreateCard 失败，改用 ToMutable：" + ex.Message);
        }

        return MutableWithOwner(proto, player);
    }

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
                new List<CardModel> { MakeCardForReward(card, player) },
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
            // 安慰奖池 = 本角色 + 所有已解锁角色（未解锁的不进池），按稀有度权重抽一张
            var pool = WishPool.BuildFor(player, WishPoolSource.Character);
            WishState st = WishStore.For(player);
            foreach (string id in st.UnlockedCharacterPools)
            {
                pool.AddRange(WishPool.BuildFor(player, WishPoolSource.Others, id));
            }

            pool.RemoveAll(o => o.Model == null);
            if (pool.Count == 0)
            {
                Log.Info("[WishRoulette] 安慰奖池是空的，跳过");
                return;
            }

            double total = 0;
            foreach (var o in pool)
            {
                total += WishPool.BaseChanceOf(o.Model);
            }

            var rng = new Random();
            double roll = rng.NextDouble() * total;
            WishCardOption pick = pool[pool.Count - 1];
            foreach (var o in pool)
            {
                roll -= WishPool.BaseChanceOf(o.Model);
                if (roll <= 0)
                {
                    pick = o;
                    break;
                }
            }

            Log.Info($"[WishRoulette] 安慰奖从 {pool.Count} 张里抽到 {pick.Title}（池含已解锁角色）");
            var reward = new CardReward(
                new List<CardModel> { MakeCardForReward(pick.Model, player) },
                CardCreationSource.Other,
                player,
                CardCreationOptions.ForRoom(player, RoomType.Monster));

            Log.Info("[WishRoulette] 发放安慰牌");
            await RewardsCmd.OfferCustom(player, new List<Reward> { reward });
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 发放安慰牌出错：" + ex);
        }
    }

    /// <summary>中了遗物：直接发一件指定遗物的奖励。</summary>
    public static async System.Threading.Tasks.Task OfferWishRelic(Player player, RelicModel relic)
    {
        try
        {
            if (relic == null)
            {
                Log.Error("[WishRoulette] 要发的遗物是空的");
                return;
            }

            // 池子里拿到的是 Canonical 原型，发奖励要用可变实例
            RelicModel mutable = relic;
            try
            {
                System.Reflection.MethodInfo toMutable = relic.GetType().GetMethod(
                    "ToMutable", System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance,
                    null, new[] { typeof(Player) }, null);
                if (toMutable != null)
                {
                    mutable = (RelicModel)toMutable.Invoke(relic, new object[] { player });
                }
                else
                {
                    System.Reflection.MethodInfo noArg = relic.GetType().GetMethod(
                        "ToMutable", System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance,
                        null, System.Type.EmptyTypes, null);
                    if (noArg != null)
                    {
                        mutable = (RelicModel)noArg.Invoke(relic, null);
                    }
                }
            }
            catch (Exception ex)
            {
                Log.Error("[WishRoulette] 转可变遗物失败，直接用原型：" + ex.Message);
            }

            var reward = new MegaCrit.Sts2.Core.Rewards.RelicReward(mutable, player);
            Log.Info($"[WishRoulette] 发放心愿遗物 {relic.Id}");
            await RewardsCmd.OfferCustom(player, new List<Reward> { reward });
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 发放心愿遗物出错：" + ex);
        }
    }
}
