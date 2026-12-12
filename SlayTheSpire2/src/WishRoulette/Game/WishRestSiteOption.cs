using System.Threading.Tasks;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Entities.RestSite;

namespace WishRoulette.Game;

/// <summary>
/// 火堆上的「许愿」变成一个**真正的火堆选项**：用游戏自己的 RestSiteOption 子类，
/// 这样房间会用它的 NRestSiteButton 场景来画，样式和「休息 / 锻造」完全一致。
///
/// OnSelect 返回 false＝这次选择不算数，房间不会结束，火堆次数也不消耗。
/// </summary>
internal sealed class WishRestSiteOption : RestSiteOption
{
    public WishRestSiteOption(Player owner) : base(owner)
    {
    }

    public override string OptionId => "WishRoulette";

    /// <summary>整局只给一次：抽中过心愿牌之后，这张卡就变灰不能点。</summary>
    public override bool IsEnabled => !WishStore.For(Owner).GotWishThisRun;

    public override Task<bool> OnSelect()
    {
        WishPanel.ToggleCurrent();
        return Task.FromResult(false);
    }
}
