using System;
using System.Collections.Generic;
using MegaCrit.Sts2.Core.Context;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Logging;

namespace WishRoulette.Game;

/// <summary>
/// F5 自测：不消耗火堆的抽奖机会，直接把「心愿牌奖励」这条链路跑一遍。
///
/// 存在意义：抽中率最高 85%，靠真抽等一次命中不现实；而这条链路
/// （ToMutable → CardReward → OfferCustom → 奖励界面）是全新的代码，必须验过。
/// </summary>
internal static class WishSelfTest
{
    public static void Run()
    {
        try
        {
            Player me = null;
            try
            {
                me = LocalContext.GetMe(Shared.CurrentRun);
            }
            catch (Exception ex)
            {
                Log.Info("[WishRoulette] 自测：取本地玩家失败 " + ex.Message);
            }

            if (me == null)
            {
                Log.Info("[WishRoulette] 自测：现在拿不到本地玩家（不在局内？）");
                return;
            }

            WishState state = WishStore.For(me);
            string id = state.WishedCardId;
            if (string.IsNullOrEmpty(id))
            {
                List<WishCardOption> pool = WishPool.BuildFor(me, WishPoolSource.Character);
                if (pool.Count == 0)
                {
                    Log.Info("[WishRoulette] 自测：本角色池子也是空的，没法测");
                    return;
                }

                id = pool[0].Id;
                Log.Info($"[WishRoulette] 自测：还没选心愿，拿池子里第一张 {id} 当样本");
            }

            Log.Info($"[WishRoulette] 自测：强制发放心愿牌 {id}（不消耗抽奖机会）");
            _ = WishGrant.OfferWishCard(me, id);
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 自测出错：" + ex);
        }
    }
}
