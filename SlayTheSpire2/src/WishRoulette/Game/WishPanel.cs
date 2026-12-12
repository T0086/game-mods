using System;
using System.Collections.Generic;
using System.Linq;
using MegaCrit.Sts2.Core.Factories;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Rewards;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Entities.Gold;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Models;
using WishRoulette.Core;

namespace WishRoulette.Game;

/// <summary>
/// 火堆上的「许愿轮盘」UI（纯文字版，先把机制跑通）。
/// 结构：入口按钮 → 面板（心愿列表 + 三个投入开关 + 抽一次 + 结果）
/// </summary>
internal sealed class WishPanel
{
    private readonly Player _player;
    private readonly List<WishCardOption> _cards;
    private WishPoolSource _source = WishPoolSource.Character;

    private Control _root;
    private Label _info;
    private Label _result;
    private GridContainer _cardList;
    private Button _rollButton;
    private Button _colorlessBtn;
    private Button _othersBtn;
    private Button _goldButton;
    private Button _hpCheck;
    private Button _maxHpCheck;

    public WishPanel(Player player)
    {
        _player = player;
        _cards = WishPool.BuildFor(player, _source);
    }

    /// <summary>当前火堆上那一个面板（F7 兜底开合用）。</summary>
    public static WishPanel Current { get; private set; }

    /// <summary>F7：不管按钮画没画出来，都能把面板翻出来。</summary>
    public static void ToggleCurrent()
    {
        if (Current?._root == null)
        {
            return;
        }

        Current._root.Visible = !Current._root.Visible;
        Current.RefreshInfo();
        Log.Info($"[WishRoulette] F7 切换面板 → {(Current._root.Visible ? "开" : "关")}");
    }

    public void AttachTo(Control parent)
    {
        _root = new PanelContainer();
        _root.Name = "WishRoulettePanel";
        _root.Visible = false;

        // 套用游戏自己的主题（字号、配色、按钮皮肤），否则我们的控件是 Godot 默认灰样，
        // 和火堆那两张卡放一起很跳。从父链上找第一个带 Theme 的节点，找不到再用 ProjectTheme。
        Theme theme = FindTheme(parent);
        if (theme != null)
        {
            _root.Theme = theme;
            Log.Info("[WishRoulette] 面板已套用游戏主题");
        }

        // 用 TopLeft 锚点 + 明确的像素位置。之前用 Center 锚点再给 Position，
        // Position 变成了「相对锚点的偏移」，面板直接跑到右下角外面去了（实机截图确认）。
        Vector2 viewport = parent.GetViewportRect().Size;
        const float panelW = 980f;
        const float panelH = 640f;
        _root.SetAnchorsPreset(Control.LayoutPreset.TopLeft);
        // 放在最右边、贴着入口按钮的右侧：入口按钮实测在 x≈1221..1391，
        // 面板从 1400 起就不会压到它（上一版 1300 起，字叠字了）。
        _root.Position = new Vector2(
            Math.Max(20f, viewport.X - panelW - 30f),
            90f);
        _root.Size = new Vector2(panelW, panelH);
        _root.CustomMinimumSize = new Vector2(panelW, panelH);
        parent.AddChild(_root);

        var box = new VBoxContainer();
        _root.AddChild(box);

        var title = new Label();
        title.Text = "心愿轮盘（每个火堆一次）";
        box.AddChild(title);

        _info = new Label();
        box.AddChild(_info);

        var srcRow = new HBoxContainer();
        box.AddChild(srcRow);

        var selfBtn = new Button();
        selfBtn.Text = "本角色";
        selfBtn.Pressed += () => SwitchSource(WishPoolSource.Character);
        srcRow.AddChild(selfBtn);

        _colorlessBtn = new Button();
        _colorlessBtn.Pressed += () => SwitchSource(WishPoolSource.Colorless);
        srcRow.AddChild(_colorlessBtn);

        _othersBtn = new Button();
        _othersBtn.Pressed += () => SwitchSource(WishPoolSource.Others);
        srcRow.AddChild(_othersBtn);

        var scroll = new ScrollContainer();
        scroll.CustomMinimumSize = new Vector2(940, 380);
        box.AddChild(scroll);

        _cardList = new GridContainer();
        _cardList.Columns = 5;
        _cardList.AddThemeConstantOverride("h_separation", 10);
        _cardList.AddThemeConstantOverride("v_separation", 10);
        _cardList.CustomMinimumSize = new Vector2(920, 0);
        scroll.AddChild(_cardList);

        var invest = new HBoxContainer();
        box.AddChild(invest);

        _goldButton = new Button();
        _goldButton.Pressed += OnAddGoldStack;
        invest.AddChild(_goldButton);

        _hpCheck = new Button();
        _hpCheck.CustomMinimumSize = new Vector2(180, 40);
        _hpCheck.Pressed += () =>
        {
            WishState s = WishStore.For(_player);
            s.PayHp = !s.PayHp;
            Log.Info($"[WishRoulette] 付血 = {s.PayHp}");
            RefreshInfo();
        };
        invest.AddChild(_hpCheck);

        _maxHpCheck = new Button();
        _maxHpCheck.CustomMinimumSize = new Vector2(200, 40);
        _maxHpCheck.Pressed += () =>
        {
            WishState s = WishStore.For(_player);
            s.PayMaxHp = !s.PayMaxHp;
            Log.Info($"[WishRoulette] 扣血上限 = {s.PayMaxHp}");
            RefreshInfo();
        };
        invest.AddChild(_maxHpCheck);

        var row = new HBoxContainer();
        box.AddChild(row);

        _rollButton = new Button();
        _rollButton.Pressed += OnRollPressed;
        row.AddChild(_rollButton);

        var close = new Button();
        close.Text = "关闭";
        close.Pressed += () => _root.Visible = false;
        row.AddChild(close);

        // 自测：不消耗抽奖机会，直接把心愿牌发出去。抽中最高 85%，靠运气等不现实，
        // 这条链路必须能单独验。（键盘热键在自动注入下测不到，所以做成按钮）
        var selfTest = new Button();
        selfTest.Text = "自测发心愿牌";
        selfTest.Pressed += () => WishSelfTest.Run();
        row.AddChild(selfTest);

        _result = new Label();
        box.AddChild(_result);

        Current = this;
        RebuildCardList();
        RefreshInfo();
        _ = LogPanelRect();
    }

    /// <summary>布局跑完后把面板真实矩形写进日志：位置/宽度是不是我以为的那样，一眼就能对。</summary>
    private async System.Threading.Tasks.Task LogPanelRect()
    {
        try
        {
            if (_root == null || !_root.IsInsideTree())
            {
                return;
            }

            await _root.ToSignal(_root.GetTree(), SceneTree.SignalName.ProcessFrame);
            await _root.ToSignal(_root.GetTree(), SceneTree.SignalName.ProcessFrame);
            if (!_root.IsInsideTree())
            {
                return;
            }

            Rect2 rect = _root.GetGlobalRect();
            Log.Info($"[WishRoulette] 面板 rect={rect.Position.X},{rect.Position.Y} {rect.Size.X}x{rect.Size.Y}");

            // 把几个关键控件的矩形也报出来：自动点击/排查时不用再靠肉眼量像素
            LogRect("投钱", _goldButton);
            LogRect("付血", _hpCheck);
            LogRect("扣血上限", _maxHpCheck);
            LogRect("抽一次", _rollButton);
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 报面板位置出错：" + ex.Message);
        }
    }

    private static void LogRect(string label, Control control)
    {
        try
        {
            if (control == null)
            {
                return;
            }

            Rect2 r = control.GetGlobalRect();
            Log.Info($"[WishRoulette]   {label} rect={r.Position.X},{r.Position.Y} {r.Size.X}x{r.Size.Y}");
        }
        catch (Exception)
        {
            // 只是诊断，出错不影响功能
        }
    }

    /// <summary>往上找游戏自己的 Theme（项目主题或某个 Control 上设的）。</summary>
    private static Theme FindTheme(Node from)
    {
        try
        {
            Node node = from;
            while (node != null)
            {
                if (node is Control control && control.Theme != null)
                {
                    return control.Theme;
                }

                node = node.GetParent();
            }

            SceneTree tree = from?.GetTree();
            if (tree?.Root != null)
            {
                return tree.Root.Theme ?? ThemeDB.GetProjectTheme();
            }

            return ThemeDB.GetProjectTheme();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 找主题出错：" + ex.Message);
            return null;
        }
    }

    public Button CreateEntryButton()
    {
        var button = new Button();
        button.Text = "许愿";

        // 用「大奖」那张卡的立绘当图标，让它看起来像火堆上的另一个选项，而不是一条灰条
        Texture2D portrait = WishUi.JackpotPortrait();
        if (portrait != null)
        {
            button.Icon = portrait;
            button.ExpandIcon = true;
            button.VerticalIconAlignment = VerticalAlignment.Top;
        }

        button.Alignment = HorizontalAlignment.Center;
        button.CustomMinimumSize = new Vector2(170, 210);
        button.AddThemeConstantOverride("icon_max_width", 120);

        button.Pressed += () =>
        {
            _root.Visible = !_root.Visible;
            RefreshInfo();
        };
        return button;
    }

    // ---------------------------------------------------------------- 池子切换

    /// <summary>切到某个池子；没解锁的池子先收钱（每局一次）。</summary>
    private async void SwitchSource(WishPoolSource source)
    {
        try
        {
            WishState state = WishStore.For(_player);
            if (source == WishPoolSource.Colorless && !state.UnlockedColorless)
            {
                if (_player.Gold < WishMath.ColorlessUnlock)
                {
                    SetResult($"解锁无色牌要 {WishMath.ColorlessUnlock} 金，身上只有 {_player.Gold}");
                    return;
                }

                await PlayerCmd.LoseGold((decimal)WishMath.ColorlessUnlock, _player, GoldLossType.Spent);
                state.UnlockedColorless = true;
                WishPersistence.Save();
                Log.Info($"[WishRoulette] 本局解锁无色牌池（{WishMath.ColorlessUnlock} 金）");
            }
            else if (source == WishPoolSource.Others && !state.UnlockedOthers)
            {
                if (_player.Gold < WishMath.OthersUnlock)
                {
                    SetResult($"解锁其他角色要 {WishMath.OthersUnlock} 金，身上只有 {_player.Gold}");
                    return;
                }

                await PlayerCmd.LoseGold((decimal)WishMath.OthersUnlock, _player, GoldLossType.Spent);
                state.UnlockedOthers = true;
                WishPersistence.Save();
                Log.Info($"[WishRoulette] 本局解锁其他角色池（{WishMath.OthersUnlock} 金）");
            }

            _source = source;
            _cards.Clear();
            _cards.AddRange(WishPool.BuildFor(_player, source));
            Log.Info($"[WishRoulette] 心愿池切成 {source}，{_cards.Count} 张");
            RebuildCardList();
            RefreshInfo();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 切池子出错：" + ex);
        }
    }

    // ---------------------------------------------------------------- 心愿列表

    private void RebuildCardList()
    {
        foreach (Node child in _cardList.GetChildren())
        {
            child.QueueFree();
        }

        WishState state = WishStore.For(_player);
        foreach (WishCardOption option in _cards)
        {
            // 卡面按钮：立绘图 + 牌名，稀有度用字色区分，接近游戏里的卡
            var button = new Button();
            button.Text = $"{option.Title} [{option.Tag}]";
            button.Alignment = HorizontalAlignment.Center;
            button.CustomMinimumSize = new Vector2(168, 208);
            button.AddThemeConstantOverride("icon_max_width", 150);
            button.AddThemeColorOverride("font_color", RarityColor(option.Model));
            if (option.Model != null)
            {
                try
                {
                    Texture2D portrait = option.Model.Portrait;
                    if (portrait != null)
                    {
                        button.Icon = portrait;
                        button.ExpandIcon = true;
                        button.VerticalIconAlignment = VerticalAlignment.Top;
                    }
                }
                catch (Exception ex)
                {
                    Log.Error($"[WishRoulette] 取 {option.Id} 立绘失败：{ex.Message}");
                }
            }

            if (state.WishedCardId == option.Id)
            {
                button.Text = $"★ {option.Title} [{option.Tag}]";
                button.AddThemeColorOverride("font_color", new Color(1f, 0.86f, 0.3f));
            }

            string id = option.Id;
            button.Pressed += () =>
            {
                WishState s = WishStore.For(_player);
                s.WishedCardId = id;
                Log.Info($"[WishRoulette] 心愿改成 {id}");
                WishPersistence.Save();
                RebuildCardList();
                RefreshInfo();
            };
            _cardList.AddChild(button);
        }
    }

    // ---------------------------------------------------------------- 投入

    private void OnAddGoldStack()
    {
        WishState state = WishStore.For(_player);
        if (state.RolledThisRestSite || state.GoldStacks >= WishMath.MaxGoldStacks)
        {
            return;
        }

        state.GoldStacks++;
        RefreshInfo();
    }

    private static AccessTools.FieldRef<MegaCrit.Sts2.Core.Entities.Creatures.Creature, int> _maxHpRef;
    private static bool _maxHpRefLooked;

    /// <summary>
    /// 改血上限。游戏没暴露公开 setter，只能写私有字段；拿不到就在日志里说一声、这次不扣，
    /// 不抛异常（抛出去整次抽奖就废了）。
    /// </summary>
    private static bool SetMaxHp(MegaCrit.Sts2.Core.Entities.Creatures.Creature creature, int value)
    {
        if (!_maxHpRefLooked)
        {
            _maxHpRefLooked = true;
            try
            {
                _maxHpRef = AccessTools.FieldRefAccess<MegaCrit.Sts2.Core.Entities.Creatures.Creature, int>("_maxHp");
            }
            catch (Exception ex)
            {
                Log.Error("[WishRoulette] 拿不到 Creature._maxHp：" + ex.Message);
            }
        }

        if (_maxHpRef == null)
        {
            return false;
        }

        _maxHpRef(creature) = value;
        return true;
    }

    private static int HpCostNow(Player player)
    {
        int maxHp = player?.Creature?.MaxHp ?? 0;
        return Math.Max(1, maxHp * WishMath.HpCostPercent / 100);
    }

    private int GoldCostNow(WishState state) => WishMath.GoldPrice(state.HalfPriceNext) * state.GoldStacks;

    // ---------------------------------------------------------------- 抽

    private void RefreshInfo()
    {
        WishState state = WishStore.For(_player);
        string wish = string.IsNullOrEmpty(state.WishedCardId) ? "（还没选）" : CardTitle(state.WishedCardId);
        int chance = CurrentChance(state);

        _info.Text = $"心愿：{wish}\n愿力：{state.Pity}　金币：{_player.Gold}　" +
                     $"生命：{_player.Creature?.CurrentHp}/{_player.Creature?.MaxHp}\n" +
                     $"这次概率：{chance}%" + (state.RolledThisRestSite ? "　（本火堆已抽）" : string.Empty);

        _goldButton.Text = state.HalfPriceNext
            ? $"投钱 +{WishMath.GoldBonus}%（半价 {WishMath.GoldPrice(true)}×{state.GoldStacks + 1}）"
            : $"投钱 +{WishMath.GoldBonus}%（{WishMath.GoldPrice(false)}×{state.GoldStacks + 1}）";
        _goldButton.Disabled = state.RolledThisRestSite || state.GoldStacks >= WishMath.MaxGoldStacks;

        if (_colorlessBtn != null)
        {
            _colorlessBtn.Text = state.UnlockedColorless
                ? "无色牌 ✓"
                : $"无色牌（{WishMath.ColorlessUnlock} 金）";
            _colorlessBtn.Disabled = state.RolledThisRestSite && _source != WishPoolSource.Colorless;
        }

        if (_othersBtn != null)
        {
            _othersBtn.Text = state.UnlockedOthers
                ? "其他角色 ✓"
                : $"其他角色（{WishMath.OthersUnlock} 金）";
            _othersBtn.Disabled = state.RolledThisRestSite && _source != WishPoolSource.Others;
        }

        _hpCheck.Text = (state.PayHp ? "✓ " : "") + $"付血 -{HpCostNow(_player)}（+{WishMath.HpBonus}%）";
        _hpCheck.AddThemeColorOverride("font_color",
            state.PayHp ? new Color(1f, 0.55f, 0.45f) : new Color(0.9f, 0.9f, 0.9f));
        _hpCheck.Disabled = state.RolledThisRestSite;

        _maxHpCheck.Text = (state.PayMaxHp ? "✓ " : "") + $"扣血上限 -{WishMath.MaxHpCost}（+{WishMath.MaxHpBonus}%）";
        _maxHpCheck.AddThemeColorOverride("font_color",
            state.PayMaxHp ? new Color(1f, 0.55f, 0.45f) : new Color(0.9f, 0.9f, 0.9f));
        _maxHpCheck.Disabled = state.RolledThisRestSite;

        _rollButton.Disabled = state.RolledThisRestSite || string.IsNullOrEmpty(state.WishedCardId);
        _rollButton.Text = $"抽一次（费用 {GoldCostNow(state)} 金）";
    }

    private async void OnRollPressed()
    {
        try
        {
            WishState state = WishStore.For(_player);
            if (state.RolledThisRestSite || string.IsNullOrEmpty(state.WishedCardId))
            {
                return;
            }

            int goldCost = GoldCostNow(state);
            if (_player.Gold < goldCost)
            {
                SetResult($"金币不够：要 {goldCost}，身上 {_player.Gold}");
                return;
            }

            int hpCost = state.PayHp ? HpCostNow(_player) : 0;
            if (hpCost > 0 && (_player.Creature?.CurrentHp ?? 0) <= hpCost)
            {
                SetResult("血不够付这一抽（至少留 1 点）");
                return;
            }

            if (state.PayMaxHp && (_player.Creature?.MaxHp ?? 0) <= WishMath.MaxHpCost)
            {
                SetResult("血上限不够再扣了");
                return;
            }

            // 先把代价收掉，再抽（抽之前就定死这次的机会，避免抽完再扣导致状态不一致）
            if (goldCost > 0)
            {
                await PlayerCmd.LoseGold((decimal)goldCost, _player, GoldLossType.Spent);
            }

            if (hpCost > 0)
            {
                int afterHp = Math.Max(1, (_player.Creature?.CurrentHp ?? 1) - hpCost);
                await CreatureCmd.SetCurrentHp(_player.Creature, afterHp);
            }

            if (state.PayMaxHp)
            {
                int newMax = Math.Max(1, (_player.Creature?.MaxHp ?? 1) - WishMath.MaxHpCost);
                if (!SetMaxHp(_player.Creature, newMax))
                {
                    SetResult("血上限这一项暂时改不了（看日志）");
                }
                if ((_player.Creature?.CurrentHp ?? 0) > newMax)
                {
                    await CreatureCmd.SetCurrentHp(_player.Creature, newMax);
                }

                Log.Info($"[WishRoulette] 血上限扣到 {newMax}（小怪房内的同步待多人验证）");
            }

            int chance = CurrentChance(state);
            state.HalfPriceNext = false;       // 半价只在这一次生效

            var rng = new Random(System.Environment.TickCount ^ (int)_player.NetId);
            bool hit = WishMath.Hit(chance, rng);
            state.RolledThisRestSite = true;
            state.LastRolledKey = WishStore.CurrentKey;   // 记到火堆头上，读档回来不给第二次

            // 先落盘再开奖励界面：奖励界面会 await 到玩家关掉为止，
            // 这中间如果被 SL/杀进程，状态就丢了 → 上一次就是这么被绕过去的。
            WishPersistence.Save();

            if (hit)
            {
                state.Pity = WishMath.AfterHit(state.Pity);
                SetResult($"中了！（{chance}%）");
                Log.Info($"[WishRoulette] 抽中 {state.WishedCardId}（{chance}%），立刻开奖励界面");

                // 先把自己这块面板收起来：奖励界面是叠在上面的，我们这个 CanvasLayer 在最上层，
                // 不收起来会挡住点牌/跳过
                if (_root != null)
                {
                    _root.Visible = false;
                }

                await WishGrant.OfferWishCard(_player, state.WishedCardId);
            }
            else
            {
                state.Pity = WishMath.AfterMiss(state.Pity);
                WishMath.Consolation consolation = WishMath.PickConsolation(rng);
                string extra = string.Empty;
                if (consolation == WishMath.Consolation.HalfPrice)
                {
                    state.HalfPriceNext = true;
                    extra = "下次半价";
                }
                else
                {
                    int heal = Math.Max(1, (_player.Creature?.MaxHp ?? 0) * WishMath.HealPercent / 100);
                    int afterHeal = Math.Min(_player.Creature?.MaxHp ?? 1, (_player.Creature?.CurrentHp ?? 1) + heal);
                    await CreatureCmd.SetCurrentHp(_player.Creature, afterHeal);
                    extra = $"回了 {heal} 血";
                }

                SetResult($"没中（{chance}%）→ 愿力 {state.Pity}，{extra}；另给一张随机安慰牌（可跳过）");
                Log.Info($"[WishRoulette] 没中（{chance}%）→ {extra}，愿力 {state.Pity}，发安慰牌");

                await WishGrant.OfferConsolationCard(_player);
            }

            WishPersistence.Save();
            RefreshInfo();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 抽奖出错：" + ex);
            SetResult("抽奖出错，看日志");
        }
    }

    /// <summary>稀有度配色，和游戏里卡牌的边框色调对齐。</summary>
    private static Color RarityColor(CardModel card)
    {
        if (card == null)
        {
            return new Color(0.85f, 0.85f, 0.85f);
        }

        switch (card.Rarity)
        {
            case MegaCrit.Sts2.Core.Entities.Cards.CardRarity.Common: return new Color(0.85f, 0.85f, 0.85f);
            case MegaCrit.Sts2.Core.Entities.Cards.CardRarity.Uncommon: return new Color(0.45f, 0.75f, 1f);
            case MegaCrit.Sts2.Core.Entities.Cards.CardRarity.Rare: return new Color(1f, 0.8f, 0.25f);
            case MegaCrit.Sts2.Core.Entities.Cards.CardRarity.Ancient: return new Color(0.85f, 0.5f, 1f);
            case MegaCrit.Sts2.Core.Entities.Cards.CardRarity.Event: return new Color(0.5f, 0.95f, 0.6f);
            default: return new Color(0.9f, 0.9f, 0.9f);
        }
    }

    /// <summary>这次的概率：底概率按心愿牌稀有度，再叠投入与愿力。</summary>
    private int CurrentChance(WishState state)
    {
        int baseChance = WishMath.BaseChance;
        CardModel card = WishPool.FindCard(_player, state.WishedCardId);
        if (card != null)
        {
            baseChance = WishPool.BaseChanceOf(card);
        }

        return WishMath.Chance(baseChance, state.GoldStacks, state.PayHp, state.PayMaxHp, state.Pity);
    }

    /// <summary>把心愿 id 翻成卡名；找不到就退回 id。</summary>
    private string CardTitle(string id)
    {
        foreach (WishCardOption option in _cards)
        {
            if (option.Id == id)
            {
                return option.Title;
            }
        }

        return id;
    }

    private void SetResult(string text)
    {
        if (_result != null)
        {
            _result.Text = text;
        }
    }
}
