using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.Gold;
using MegaCrit.Sts2.Core.Entities.Merchant;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Nodes.Screens.Shops;

namespace MapRoute.Game;

/// <summary>
/// 商店的两个「特权」：
///   1. 每局一次：钱不够时也能买，代价是把身上所有钱交出去。
///   2. 屏幕底部一个按钮：用固定的 125 金币买下店里最贵的现货。
///
/// 实现要点（反编译 sts2.dll 确认）：
///   - 购买入口是 MerchantEntry.OnTryPurchaseWrapper(inventory, ignoreCost)，开头检查
///     `if (!EnoughGold && !ignoreCost) 失败`；各子类在 OnTryPurchase 里用 PlayerCmd.LoseGold(Cost) 扣钱。
///   - PlayerCmd.LoseGold 内部是 `player.Gold = max(0, Gold - amount)` —— 本来就夹到 0，
///     所以「钱不够也买」只要让 EnoughGold 放行，扣钱那一步会自动把钱扣光，不需要自己算。
///   - 「每局一次」的标记放在 LoseGold 的前缀里：当这次要扣的钱超过身上的钱，就是用了特权。
///     这样不用去碰 OnTryPurchaseWrapper / OnTryPurchase 那些 async 方法。
///   - 固定价购买走 ignoreCost=true 免费买下，然后自己补一次 LoseGold(125)。
/// </summary>
internal static class ShopExtras
{
    /// <summary>用固定价买「最贵的那件」的价格。可在 maproute.cfg 里用 flat_price 改。</summary>
    public static int FlatPrice { get; set; } = 125;

    /// <summary>每局一次的「倾家荡产」特权：记录用过的那一局。</summary>
    private static object _allInUsedRun;

    public static bool AllInAvailable(object run) => run != null && !ReferenceEquals(_allInUsedRun, run);

    public static void MarkAllInUsed(object run)
    {
        _allInUsedRun = run;
        Log.Info("[MapRoute] 本局的「钱不够也能买」已用掉");
    }

    private static readonly AccessTools.FieldRef<MerchantEntry, Player> PlayerOf =
        AccessTools.FieldRefAccess<MerchantEntry, Player>("_player");

    // ---------------------------------------------------------------- 每局一次的全额购买

    /// <summary>
    /// 让「买得起」的判断放行。不这么做的话，点下去在 OnTryPurchaseWrapper 开头就被打回来了
    /// （那边是 `if (!EnoughGold && !ignoreCost) 失败`），根本走不到扣钱那一步。
    /// </summary>
    [HarmonyPatch(typeof(MerchantEntry), "EnoughGold", MethodType.Getter)]
    private static class EnoughGoldPatch
    {
        private static void Postfix(MerchantEntry __instance, ref bool __result)
        {
            if (__result) return;
            if (!__instance.IsStocked) return;
            Player player;
            try { player = PlayerOf(__instance); } catch { return; }
            if (player == null) return;
            if (AllInAvailable(player.RunState)) __result = true;
        }
    }

    /// <summary>
    /// 扣钱时如果发现要扣的比身上的还多，就是触发了「全额购买」——标记本局用掉。
    /// LoseGold 自己会把金币夹到 0，这里不用改金额。
    /// </summary>
    [HarmonyPatch(typeof(PlayerCmd), nameof(PlayerCmd.LoseGold))]
    private static class LoseGoldPatch
    {
        private static void Prefix(decimal amount, Player player)
        {
            try
            {
                if (player == null) return;
                if (!AllInAvailable(player.RunState)) return;
                if ((decimal)player.Gold >= amount) return;
                MarkAllInUsed(player.RunState);
                Log.Info($"[MapRoute] 全额购买：要扣 {amount}，身上只有 {player.Gold}，全部交出去");
            }
            catch (Exception ex)
            {
                Log.Error("[MapRoute] 全额购买判定出错：" + ex);
            }
        }
    }

    // ---------------------------------------------------------------- 「125 买最贵」

    private const string ButtonName = "MapRouteBuyBest";

    /// <summary>商店界面初始化完，在底部挂一个按钮。</summary>
    [HarmonyPatch(typeof(NMerchantInventory), nameof(NMerchantInventory.Initialize))]
    private static class MerchantInventoryInitPatch
    {
        private static void Postfix(NMerchantInventory __instance)
        {
            try
            {
                if (__instance == null) return;
                if (__instance.GetNodeOrNull<Button>(ButtonName) != null) return;

                var button = new Button
                {
                    Name = ButtonName,
                    Text = $"最贵 {FlatPrice}",
                    TooltipText = $"花 {FlatPrice} 金币买下店里最贵的那件（原价高于 {FlatPrice} 才给买）",
                    CustomMinimumSize = new Vector2(150f, 44f),
                    FocusMode = Control.FocusModeEnum.None,
                };
                button.SetAnchorsPreset(Control.LayoutPreset.CenterBottom);
                button.OffsetLeft = -75f;
                button.OffsetRight = 75f;
                button.OffsetTop = -110f;
                button.OffsetBottom = -66f;
                button.Pressed += () => _ = BuyMostExpensive(__instance, button);
                __instance.AddChild(button);
                Log.Info($"[MapRoute] 商店按钮已挂上（{FlatPrice} 买最贵）");
            }
            catch (Exception ex)
            {
                Log.Error("[MapRoute] 挂商店按钮失败：" + ex);
            }
        }
    }

    private static async Task BuyMostExpensive(NMerchantInventory screen, Button button)
    {
        string feedback = null;
        try
        {
            MerchantInventory inventory = screen.Inventory;
            if (inventory == null) return;
            Player player = inventory.Player;

            List<MerchantEntry> stocked = inventory.AllEntries.Where(e => e.IsStocked).ToList();
            if (stocked.Count == 0)
            {
                feedback = "没货了";
                Log.Info("[MapRoute] 买最贵：店里没货了");
            }
            else
            {
                MerchantEntry target = stocked.OrderByDescending(e => e.Cost).First();
                if (target.Cost <= FlatPrice)
                {
                    feedback = $"最贵才 {target.Cost}";
                    Log.Info($"[MapRoute] 买最贵：最贵的只要 {target.Cost}，不值得花 {FlatPrice}");
                }
                else if (player.Gold < FlatPrice)
                {
                    feedback = $"钱不够 {FlatPrice}";
                    Log.Info($"[MapRoute] 买最贵：钱不够（{player.Gold} < {FlatPrice}）");
                }
                else
                {
                    bool ok = await target.OnTryPurchaseWrapper(inventory, ignoreCost: true);
                    if (!ok)
                    {
                        feedback = "买不了";
                        Log.Info("[MapRoute] 买最贵：购买没成功");
                    }
                    else
                    {
                        await PlayerCmd.LoseGold(FlatPrice, player, GoldLossType.Spent);
                        feedback = $"已买 {target.Cost}";
                        Log.Info($"[MapRoute] 买最贵：用 {FlatPrice} 买下了原价 {target.Cost} 的商品，余 {player.Gold}");
                    }
                }
            }
        }
        catch (Exception ex)
        {
            feedback = "出错";
            Log.Error("[MapRoute] 买最贵出错：" + ex);
        }

        if (feedback == null || !GodotObject.IsInstanceValid(button)) return;
        // 按钮上给一句结果，两秒后恢复
        button.Text = feedback;
        try
        {
            await screen.ToSignal(screen.GetTree().CreateTimer(2.0), SceneTreeTimer.SignalName.Timeout);
            if (GodotObject.IsInstanceValid(button)) button.Text = $"最贵 {FlatPrice}";
        }
        catch
        {
            // 场景切走时计时器会失效，忽略
        }
    }
}
