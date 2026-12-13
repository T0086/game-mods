using System;
using System.Collections.Generic;
using System.Linq;
using Godot;
using MegaCrit.Sts2.Core.Commands;
using MegaCrit.Sts2.Core.Entities.Cards;
using MegaCrit.Sts2.Core.Entities.Gold;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Models;
using WishRoulette.Core;

namespace WishRoulette.Game;

/// <summary>
/// 火堆上的「心愿轮盘」面板。
///
/// 界面刻意做小：一局只许一次愿，没必要摆一面卡墙——
///   池子切换（本角色 / 无色 / 其他角色）→ 下拉框选一张牌 → 描述 → 投入 → 抽。
/// </summary>
internal sealed class WishPanel
{
    public static WishPanel Current { get; private set; }

    private readonly Player _player;
    /// <summary>调试开关：true 时不限制「每个火堆一次」，可以反复抽。正式版关闭。</summary>
    private const bool DebugNoRestSiteLimit = false;

    private List<WishCardOption> _cards;
    private List<WishRelicOption> _relics;
    private OptionButton _filterDropdown;
    private string _pendingUnlock = "self";
    private WishPoolSource _source = WishPoolSource.Character;

    private Control _root;
    private Label _info;
    private Label _result;
    private OptionButton _wishDropdown;
    private RichTextLabel _wishDesc;
    private Button _rollButton;
    private Button _goldButton;
    private Button _hpCheck;
    private Button _maxHpCheck;
    private Button _colorlessBtn;
    private Button _othersBtn;
    private OptionButton _charDropdown;
    private string _charId;
    private string _descId;
    private static readonly Dictionary<string, string> _descCache = new Dictionary<string, string>();
    private TextureRect _cardArt;

    public WishPanel(Player player)
    {
        _player = player;
        _cards = WishPool.BuildFor(player, _source);
    }

    public static void ToggleCurrent()
    {
        if (Current?._root == null)
        {
            return;
        }

        Current._root.Visible = !Current._root.Visible;
        Current.RefreshInfo();
        Log.Info($"[WishRoulette] 切换面板 → {(Current._root.Visible ? "开" : "关")}");
    }

    public void AttachTo(Control parent)
    {
        var rootPanel = new PanelContainer();
        _root = rootPanel;
        _root.Name = "WishRoulettePanel";
        _root.Visible = false;

        Theme theme = FindTheme(parent);
        if (theme != null)
        {
            _root.Theme = theme;
        }

        Vector2 viewport = parent.GetViewportRect().Size;
        // 宽度跟着屏幕走：内容最宽时大约 760，屏幕再窄就压缩
        float panelW = Math.Min(780f, Math.Max(420f, viewport.X - 80f));
        const float panelH = 330f;
        _root.SetAnchorsPreset(Control.LayoutPreset.TopLeft);
        _root.Position = new Vector2(Math.Max(20f, viewport.X - panelW - 30f), 120f);
        _root.Size = new Vector2(panelW, panelH);
        _root.CustomMinimumSize = new Vector2(panelW, panelH);
        PanelSkin.Apply(rootPanel, parent);
        parent.AddChild(_root);

        var box = new VBoxContainer();
        box.AddThemeConstantOverride("separation", 6);
        _root.AddChild(box);

        var title = new Label();
        title.Text = DebugNoRestSiteLimit ? "心愿轮盘（调试：同一火堆可反复抽，抽中后本局即锁）" : "心愿轮盘（每个火堆抽一次，一局只能拿一张心愿卡）";
        box.AddChild(title);

        _info = new Label();
        box.AddChild(_info);

        var srcRow = new HBoxContainer();
        box.AddChild(srcRow);

        // 一个下拉管全部池子：本角色 / 无色牌 / 每个角色（后面配一个「解锁」按钮）
        _charDropdown = new OptionButton();
        _charDropdown.CustomMinimumSize = new Vector2(320, 38);
        _charDropdown.ItemSelected += index => OnPoolPicked((int)index);
        srcRow.AddChild(_charDropdown);

        var unlockBtn = new Button();
        unlockBtn.Text = "解锁";
        unlockBtn.CustomMinimumSize = new Vector2(90, 38);
        unlockBtn.Pressed += () => UnlockSelectedPool();
        srcRow.AddChild(unlockBtn);

        // 卡面小图：不做整张卡，只放立绘，够看就行
        _cardArt = new TextureRect();
        _cardArt.CustomMinimumSize = new Vector2(220, 120);
        _cardArt.ExpandMode = TextureRect.ExpandModeEnum.IgnoreSize;
        _cardArt.StretchMode = TextureRect.StretchModeEnum.KeepAspectCovered;

        _wishDropdown = new OptionButton();
        _wishDropdown.CustomMinimumSize = new Vector2(420, 40);
        _wishDropdown.FitToLongestItem = false;
        _wishDropdown.ItemSelected += index =>
        {
            // 遗物模式下下拉列的是遗物，不能拿 _cards 的索引（会取到卡牌、抽中发错东西）
            if (_source == WishPoolSource.Relics)
            {
                if (_relics == null || index < 0 || index >= _relics.Count)
                {
                    return;
                }

                WishRelicOption relic = _relics[(int)index];
                _descId = relic.Id;
                WishState relState = WishStore.For(_player);
                relState.WishedCardId = relic.Id;
                Log.Info($"[WishRoulette] 心愿改成遗物 {relic.Title}（{relic.Id}）");
                WishPersistence.Save();
                RefreshInfo();
                return;
            }

            if (index < 0 || index >= _cards.Count)
            {
                return;
            }

            _descId = _cards[(int)index].Id;
            WishState s = WishStore.For(_player);
            s.WishedCardId = _descId;
            Log.Info($"[WishRoulette] 心愿改成 {s.WishedCardId}");
            WishPersistence.Save();
            RefreshInfo();
        };
        var filterRow = new HBoxContainer();
        filterRow.AddThemeConstantOverride("separation", 8);
        box.AddChild(filterRow);

        // 奖励列表的筛选：只列已解锁的分类
        _filterDropdown = new OptionButton();
        _filterDropdown.CustomMinimumSize = new Vector2(150, 36);
        _filterDropdown.ItemSelected += index => OnFilterPicked((int)index);
        filterRow.AddChild(_filterDropdown);
        filterRow.AddChild(_wishDropdown);

        _wishDesc = new RichTextLabel();
        _wishDesc.BbcodeEnabled = true;
        _wishDesc.FitContent = false;
        _wishDesc.ScrollActive = false;
        _wishDesc.AutowrapMode = TextServer.AutowrapMode.WordSmart;
        _wishDesc.CustomMinimumSize = new Vector2(400, 78);
        _wishDesc.AddThemeFontSizeOverride("normal_font_size", 12);

        var descRow = new HBoxContainer();
        descRow.AddThemeConstantOverride("separation", 10);
        descRow.AddChild(_wishDesc);
        descRow.AddChild(_cardArt);
        box.AddChild(descRow);

        var invest = new HBoxContainer();
        box.AddChild(invest);

        _goldButton = new Button();
        _goldButton.Pressed += OnAddGoldStack;
        invest.AddChild(_goldButton);

        _hpCheck = new Button();
        _hpCheck.CustomMinimumSize = new Vector2(170, 38);
        _hpCheck.Pressed += () =>
        {
            WishState s = WishStore.For(_player);
            s.PayHp = !s.PayHp;
            Log.Info($"[WishRoulette] 付血 = {s.PayHp}");
            RefreshInfo();
        };
        invest.AddChild(_hpCheck);

        _maxHpCheck = new Button();
        _maxHpCheck.CustomMinimumSize = new Vector2(190, 38);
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

        _result = new Label();
        _result.AutowrapMode = TextServer.AutowrapMode.WordSmart;
        box.AddChild(_result);

        Current = this;
        try
        {
            // 打开面板就对齐一次：读档 / SL 后解锁回到这份存档当时的样子
            WishPersistence.RestoreUnlocks(WishStore.For(_player));
        }
        catch (Exception)
        {
        }

        RebuildCharItems();
        RebuildFilterItems();
        if (_charDropdown.ItemCount > 0)
        {
            _charDropdown.Select(0);
        }

        RebuildDropdown();
        RefreshInfo();
        _ = LogPanelRect();
    }

    /// <summary>把面板挪到某个控件（许愿卡）正下方，居中。布局要等一帧才稳。</summary>
    public void PlaceUnder(Control anchor)
    {
        _ = PlaceUnderAsync(anchor);
    }

    private async System.Threading.Tasks.Task PlaceUnderAsync(Control anchor)
    {
        try
        {
            for (int i = 0; i < 3 && GodotObject.IsInstanceValid(anchor); i++)
            {
                await anchor.ToSignal(anchor.GetTree(), SceneTree.SignalName.ProcessFrame);
            }

            if (_root == null || !GodotObject.IsInstanceValid(_root) || !GodotObject.IsInstanceValid(anchor))
            {
                return;
            }

            Rect2 rect = anchor.GetGlobalRect();
            Vector2 size = _root.Size;
            Vector2 viewport = _root.GetViewportRect().Size;
            float x = rect.Position.X + rect.Size.X / 2f - size.X / 2f;
            float y = rect.Position.Y + rect.Size.Y + 26f;
            x = Math.Max(16f, Math.Min(x, viewport.X - size.X - 16f));
            y = Math.Max(16f, Math.Min(y, viewport.Y - size.Y - 16f));
            _root.Position = new Vector2(x, y);
            Log.Info($"[WishRoulette] 面板贴到许愿卡下方 ({x},{y})，卡 rect={rect.Position} {rect.Size}");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 贴面板位置出错：" + ex.Message);
        }
    }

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
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 报面板位置出错：" + ex.Message);
        }
    }

    /// <summary>入口按钮（原生火堆卡走不到这里时用的兜底自绘按钮）。</summary>
    public Button CreateEntryButton()
    {
        var button = new Button();
        button.Text = "许愿";
        button.CustomMinimumSize = new Vector2(170, 210);
        button.Pressed += ToggleCurrent;
        return button;
    }

    // ---------------------------------------------------------------- 池子与下拉框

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
                RebuildFilterItems();
                WishPersistence.Save();
                Log.Info($"[WishRoulette] 解锁无色牌池（{WishMath.ColorlessUnlock} 金）");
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
                Log.Info($"[WishRoulette] 解锁其他角色池（{WishMath.OthersUnlock} 金）");
            }

            _source = source;
            _cards = WishPool.BuildFor(_player, source);
            Log.Info($"[WishRoulette] 心愿池切成 {source}，{_cards.Count} 张");
            RebuildDropdown();
            RefreshInfo();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 切池子出错：" + ex);
        }
    }

    private void RebuildDropdown()
    {
        if (_wishDropdown == null)
        {
            return;
        }

        _wishDropdown.Clear();
        WishState state = WishStore.For(_player);

        // 遗物模式：下拉里列遗物，不是卡
        if (_source == WishPoolSource.Relics && _relics != null)
        {
            int relicSel = -1;
            for (int i = 0; i < _relics.Count; i++)
            {
                WishRelicOption relic = _relics[i];
                _wishDropdown.AddItem($"{relic.Title} [{relic.Tag}]", i);
                if (relic.Id == state.WishedCardId)
                {
                    relicSel = i;
                }
            }

            if (relicSel >= 0)
            {
                _wishDropdown.Select(relicSel);
                _descId = _relics[relicSel].Id;
            }
            else if (_relics.Count > 0)
            {
                _descId = _relics[0].Id;
            }

            return;
        }

        int selectIndex = -1;
        for (int i = 0; i < _cards.Count; i++)
        {
            WishCardOption option = _cards[i];
            _wishDropdown.AddItem(string.IsNullOrEmpty(option.Owner) ? $"{option.Title} [{option.Tag}]" : $"[{option.Owner}] {option.Title} [{option.Tag}]", i);
            if (option.Id == state.WishedCardId)
            {
                selectIndex = i;
            }
        }

        if (selectIndex >= 0)
        {
            _wishDropdown.Select(selectIndex);
            _descId = _cards[selectIndex].Id;
        }
        else if (_cards.Count > 0)
        {
            _descId = _cards[0].Id;
        }
    }

    private void SwitchToRelics()
    {
        _source = WishPoolSource.Relics;
        _relics = WishRelicPool.Build(_player);
        Log.Info($"[WishRoulette] 心愿池切成遗物，{_relics.Count} 件");
        RebuildDropdown();
        RefreshInfo();
        SetResult($"遗物池共 {_relics.Count} 件（安慰奖不会发遗物）");
    }

    private void RebuildCharItems()
    {
        if (_charDropdown == null)
        {
            return;
        }

        WishState state = WishStore.For(_player);

        // 清掉历史脏数据：解锁列表里不属于任何角色的 id（早前把 "relics" 写进去过）
        try
        {
            var valid = new HashSet<string>();
            foreach (MegaCrit.Sts2.Core.Models.CharacterModel c in MegaCrit.Sts2.Core.Models.ModelDb.AllCharacters)
            {
                if (c != null)
                {
                    valid.Add(c.Id.ToString());
                }
            }

            int before = state.UnlockedCharacterPools.Count;
            state.UnlockedCharacterPools.RemoveWhere(id => !valid.Contains(id));
            int removed = before - state.UnlockedCharacterPools.Count;
            if (removed > 0)
            {
                WishPersistence.Save();
                Log.Info($"[WishRoulette] 清掉 {removed} 个无效解锁 id");
            }
        }
        catch (Exception)
        {
        }

        _charDropdown.Clear();

        _charDropdown.AddItem("本角色", 0);
        _charDropdown.SetItemMetadata(0, "self");

        _charDropdown.AddItem(state.UnlockedColorless
                ? "无色牌（已解锁）"
                : $"无色牌（{WishMath.ColorlessUnlock} 金）", 1);
        _charDropdown.SetItemMetadata(1, "colorless");

        _charDropdown.AddItem(state.UnlockedRelics
                ? "遗物（已解锁）"
                : $"遗物（{WishMath.RelicUnlock} 金）", _charDropdown.ItemCount);
        _charDropdown.SetItemMetadata(_charDropdown.ItemCount - 1, "relics");

        foreach ((string id, string name) in WishPool.OtherCharacters(_player))
        {
            bool unlocked = state.UnlockedCharacterPools.Contains(id);
            _charDropdown.AddItem(unlocked ? $"{name}（已解锁）" : $"{name}（{WishMath.OthersUnlock} 金）",
                _charDropdown.ItemCount);
            _charDropdown.SetItemMetadata(_charDropdown.ItemCount - 1, id);
        }
    }

    private void OnPoolPicked(int index)
    {
        try
        {
            string meta = _charDropdown.GetItemMetadata(index).AsString();
            _pendingUnlock = meta;
            SetResult($"已选中「{meta}」，点右边「解锁」；已在下面的筛选里选分类看奖励");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 选池子出错：" + ex);
        }
    }

    private async void OnPoolPickedLegacy(int index)
    {
        try
        {
            string meta = _charDropdown.GetItemMetadata(index).AsString();
            WishState state = WishStore.For(_player);
            if (meta == "self")
            {
                _source = WishPoolSource.Character;
                _cards = WishPool.BuildFor(_player, _source);
                RebuildDropdown();
                RefreshInfo();
                return;
            }

            if (meta == "relics")
            {
                if (!state.UnlockedRelics)
                {
                    SetResult($"遗物还没解锁，点右边的「解锁」（{WishMath.RelicUnlock} 金）");
                    return;
                }

                SwitchToRelics();
                return;
            }

            if (meta == "colorless")
            {
                if (!state.UnlockedColorless)
                {
                    SetResult($"无色牌还没解锁，点右边的「解锁」（{WishMath.ColorlessUnlock} 金）");
                    return;
                }

                SwitchSource(WishPoolSource.Colorless);
                return;
            }

            if (!state.UnlockedCharacterPools.Contains(meta))
            {
                SetResult("这个角色还没解锁，点右边的「解锁」再切");
                return;
            }

            await SwitchToCharacter(meta);
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 选池子出错：" + ex);
        }
    }

    private void OnFilterPicked(int index)
    {
        try
        {
            if (_filterDropdown == null)
            {
                return;
            }

            string meta = _filterDropdown.GetItemMetadata(index).AsString();
            if (meta == "relics")
            {
                SwitchToRelics();
                return;
            }

            _relics = null;
            if (meta == "self")
            {
                _source = WishPoolSource.Character;
                _cards = WishPool.BuildFor(_player, _source);
            }
            else if (meta == "colorless")
            {
                _source = WishPoolSource.Colorless;
                _cards = WishPool.BuildFor(_player, _source);
            }
            else
            {
                _source = WishPoolSource.Others;
                _cards = WishPool.BuildFor(_player, _source, meta);
            }

            Log.Info($"[WishRoulette] 筛选切成 {meta}，{_cards.Count} 张");
            RebuildDropdown();
            RefreshInfo();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 筛选出错：" + ex);
        }
    }

    private void RebuildFilterItems()
    {
        if (_filterDropdown == null)
        {
            return;
        }

        WishState state = WishStore.For(_player);
        _filterDropdown.Clear();
        _filterDropdown.AddItem("本角色", 0);
        _filterDropdown.SetItemMetadata(0, "self");

        if (state.UnlockedColorless)
        {
            _filterDropdown.AddItem("无色牌", _filterDropdown.ItemCount);
            _filterDropdown.SetItemMetadata(_filterDropdown.ItemCount - 1, "colorless");
        }

        foreach ((string id, string name) in WishPool.OtherCharacters(_player))
        {
            if (!state.UnlockedCharacterPools.Contains(id))
            {
                continue;
            }

            _filterDropdown.AddItem(name, _filterDropdown.ItemCount);
            _filterDropdown.SetItemMetadata(_filterDropdown.ItemCount - 1, id);
        }

        if (state.UnlockedRelics)
        {
            _filterDropdown.AddItem("遗物", _filterDropdown.ItemCount);
            _filterDropdown.SetItemMetadata(_filterDropdown.ItemCount - 1, "relics");
        }

        _filterDropdown.Select(0);
    }

    private async void UnlockSelectedPool()
    {
        try
        {
            string meta = _pendingUnlock;
            WishState state = WishStore.For(_player);
            if (meta == "self")
            {
                SetResult("本角色不用解锁");
                return;
            }

            if (meta == "relics")
            {
                if (state.UnlockedRelics)
                {
                    SetResult("遗物已经解锁过了");
                    return;
                }

                if (_player.Gold < WishMath.RelicUnlock)
                {
                    SetResult($"解锁遗物要 {WishMath.RelicUnlock} 金，身上只有 {_player.Gold}");
                    return;
                }

                await PlayerCmd.LoseGold((decimal)WishMath.RelicUnlock, _player, GoldLossType.Spent);
                state.UnlockedRelics = true;
                RebuildFilterItems();
                WishPersistence.Save();
                RebuildCharItems();
                SwitchToRelics();
                SetResult($"解锁遗物池（{WishMath.RelicUnlock} 金，本局有效）");
                Log.Info($"[WishRoulette] 解锁遗物池（{WishMath.RelicUnlock} 金）");
                return;
            }

            if (meta == "colorless")
            {
                if (state.UnlockedColorless)
                {
                    SetResult("无色牌已经解锁过了");
                    return;
                }

                SwitchSource(WishPoolSource.Colorless);
                RebuildCharItems();
                return;
            }

            if (state.UnlockedCharacterPools.Contains(meta))
            {
                SetResult("这个角色已经解锁过了");
                return;
            }

            await SwitchToCharacter(meta);
            RebuildCharItems();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 解锁出错：" + ex);
        }
    }

    /// <summary>
    /// 游戏的行内图在文本里就是 res:// 贴图路径（有时包在 &lt;img src="..."&gt; 里）。
    /// 包成 BBCode 交给 RichTextLabel 画——这就是官方那条路，不用一张张画图标。
    /// </summary>
    private static string ResolvePlaceholders(string s, MegaCrit.Sts2.Core.Models.CardModel card)
    {
        if (string.IsNullOrEmpty(s) || s.IndexOf('\u300a') < 0)
        {
            return s;
        }

        return System.Text.RegularExpressions.Regex.Replace(s, "\u300a(\\w+)\u300b", m =>
        {
            try
            {
                object v = LookupDynamic(card.DynamicVars, m.Groups[1].Value);
                return v != null ? v.ToString() : "?";
            }
            catch (Exception)
            {
                return "?";
            }
        });
    }

    private static object LookupDynamic(object set, string name)
    {
        if (set == null)
        {
            return null;
        }

        Type t = set.GetType();
        object raw = null;

        System.Reflection.PropertyInfo idx = t.GetProperty("Item", new[] { typeof(string) });
        if (idx != null)
        {
            raw = idx.GetValue(set, new object[] { name });
        }

        if (raw == null && set is System.Collections.IDictionary dict)
        {
            foreach (object k in dict.Keys)
            {
                if (string.Equals(k as string, name, StringComparison.OrdinalIgnoreCase))
                {
                    raw = dict[k];
                    break;
                }
            }
        }

        if (raw == null)
        {
            System.Reflection.PropertyInfo p = t.GetProperty(name,
                System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.IgnoreCase);
            if (p != null)
            {
                raw = p.GetValue(set);
            }
        }

        if (raw == null)
        {
            System.Reflection.FieldInfo f = t.GetField(name,
                System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.IgnoreCase);
            if (f != null)
            {
                raw = f.GetValue(set);
            }
        }

        if (raw == null)
        {
            return null;
        }

        foreach (string n in new[] { "Value", "BaseValue", "IntValue", "Amount" })
        {
            System.Reflection.PropertyInfo p = raw.GetType().GetProperty(n);
            if (p != null)
            {
                object v = p.GetValue(raw);
                if (v is int || v is long || v is decimal || v is double)
                {
                    return v;
                }
            }
        }

        return raw;
    }

    /// <summary>取遗物图标：先试 Instance 上的 Icon，再回退到 PackedIconPath / IconPath 资源路径。</summary>
    private static Texture2D RelicIcon(RelicModel model)
    {
        try
        {
            System.Reflection.PropertyInfo iconProp = model.GetType().GetProperty(
                "Icon",
                System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance);
            object icon = iconProp?.GetValue(model);
            if (icon is Texture2D tex && tex != null)
            {
                return tex;
            }
        }
        catch (Exception)
        {
            // Canonical 模型上读 Icon 会抛，正常，退回路径加载
        }

        foreach (string name in new[] { "PackedIconPath", "IconPath", "ResolvedBigIconPath", "BigIconPath" })
        {
            try
            {
                System.Reflection.PropertyInfo p = model.GetType().GetProperty(
                    name,
                    System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance);
                string path = p?.GetValue(model) as string;
                if (string.IsNullOrEmpty(path))
                {
                    continue;
                }

                string res = path.StartsWith("res://", StringComparison.Ordinal) ? path : "res://" + path.TrimStart('/');
                if (ResourceLoader.Exists(res))
                {
                    Texture2D loaded = ResourceLoader.Load<Texture2D>(res);
                    if (loaded != null)
                    {
                        return loaded;
                    }
                }
            }
            catch (Exception)
            {
            }
        }

        return null;
    }

    /// <summary>按属性名反射取遗物文本（RelicModel 的 Description 不是公开属性）。</summary>
    private static string RelicText(RelicModel model, string propName)
    {
        try
        {
            System.Reflection.PropertyInfo p = model.GetType().GetProperty(
                propName,
                System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Instance);
            object v = p?.GetValue(model);
            if (v == null)
            {
                return string.Empty;
            }

            System.Reflection.MethodInfo fmt = v.GetType().GetMethod("GetFormattedText", System.Type.EmptyTypes);
            if (fmt != null)
            {
                return fmt.Invoke(v, null) as string ?? string.Empty;
            }

            return v.ToString() ?? string.Empty;
        }
        catch (Exception)
        {
            return string.Empty;
        }
    }

    private void FillDescription(string text)
    {
        _wishDesc.Clear();
        if (string.IsNullOrEmpty(text))
        {
            return;
        }

        Texture2D icon = TryGetEnergyTexture();
        Log.Info($"[WishRoulette] 描述诊断：含标记={text.Contains('\u0001')}，图标={((icon == null) ? "null" : icon.ResourcePath)}，角色类型={_player?.Character?.GetType().FullName}");
        DumpTextures(_player?.Character);
        string[] parts = text.Split('\u0001');
        for (int i = 0; i < parts.Length; i++)
        {
            if (i > 0 && icon != null)
            {
                _wishDesc.AddImage(icon, 18, 18);
            }

            if (!string.IsNullOrEmpty(parts[i]))
            {
                _wishDesc.AppendText(parts[i]);
            }
        }
    }

    private static void DumpTextures(object obj)
    {
        if (obj == null)
        {
            Log.Info("[WishRoulette] 角色对象为空");
            return;
        }

        var names = new System.Collections.Generic.List<string>();
        const System.Reflection.BindingFlags F =
            System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance;
        foreach (System.Reflection.PropertyInfo p in obj.GetType().GetProperties(F))
        {
            if (typeof(Texture2D).IsAssignableFrom(p.PropertyType))
            {
                names.Add("P:" + p.Name);
            }
        }

        foreach (System.Reflection.FieldInfo f2 in obj.GetType().GetFields(F))
        {
            if (typeof(Texture2D).IsAssignableFrom(f2.FieldType))
            {
                names.Add("F:" + f2.Name);
            }
        }

        Log.Info("[WishRoulette] 角色上的纹理成员：" + (names.Count == 0 ? "（没有）" : string.Join(",", names)));
    }

    private Texture2D TryGetEnergyTexture()
    {
        try
        {
            return FindTexture(_player?.Character, "energy") ?? FindTexture(_player, "energy");
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static Texture2D FindTexture(object obj, string keyword)
    {
        if (obj == null)
        {
            return null;
        }

        const System.Reflection.BindingFlags F =
            System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Instance;

        foreach (System.Reflection.PropertyInfo p in obj.GetType().GetProperties(F))
        {
            if (p.GetIndexParameters().Length != 0 || !typeof(Texture2D).IsAssignableFrom(p.PropertyType))
            {
                continue;
            }

            if (p.Name.ToLowerInvariant().Contains(keyword))
            {
                Texture2D v = p.GetValue(obj) as Texture2D;
                if (v != null)
                {
                    return v;
                }
            }
        }

        foreach (System.Reflection.FieldInfo f in obj.GetType().GetFields(F))
        {
            if (!typeof(Texture2D).IsAssignableFrom(f.FieldType))
            {
                continue;
            }

            if (f.Name.ToLowerInvariant().Contains(keyword))
            {
                Texture2D v = f.GetValue(obj) as Texture2D;
                if (v != null)
                {
                    return v;
                }
            }
        }

        return null;
    }

    private static string InlineIconsToBbcode(string s)
    {
        if (string.IsNullOrEmpty(s))
        {
            return s;
        }

        // 只认到 .png 为止：SmartFormat 吐出来的两段路径会粘在一起
        // （a.pngres:/images/... 这种），按扩展名切才切得干净
        string bb = System.Text.RegularExpressions.Regex.Replace(
            s, @"res://[\w\-/\.]+\.png", m => "[img]" + m.Value + "[/img]");
        // SmartFormat 有时把同一个图吐两遍（路径粘在一起），这里把相邻重复的合并成一个
        bb = System.Text.RegularExpressions.Regex.Replace(bb, @"(\[img\][^\[]+\[/img\])\1+", "$1");
        return bb;
    }

    private void PersistRun()
    {
        try
        {
            _ = MegaCrit.Sts2.Core.Saves.SaveManager.Instance.SaveRun(null);
            Log.Info("[WishRoulette] 已把当前局写回存档（金币变化落盘）");
            try
            {
                // 存档写完，把「这份存档 → 当时的解锁」记下来
                WishState st = WishStore.For(_player);
                WishPersistence.SnapshotUnlocks(st);
            }
            catch (Exception)
            {
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 写存档失败：" + ex.Message);
        }
    }

    private async System.Threading.Tasks.Task SwitchToCharacter(string characterId)
    {
        try
        {
            WishState state = WishStore.For(_player);
            if (!state.UnlockedCharacterPools.Contains(characterId))
            {
                if (_player.Gold < WishMath.OthersUnlock)
                {
                    SetResult($"解锁这个角色要 {WishMath.OthersUnlock} 金，身上只有 {_player.Gold}");
                    return;
                }

                await PlayerCmd.LoseGold((decimal)WishMath.OthersUnlock, _player, GoldLossType.Spent);
                state.UnlockedCharacterPools.Add(characterId);
                WishPersistence.Save();
                // 不在这里强制写档：让「金币」留在内存里，SL 才能把它一起回滚
                Log.Info($"[WishRoulette] 解锁角色池 {characterId}（{WishMath.OthersUnlock} 金）");
            }

            _charId = characterId;
            _source = WishPoolSource.Others;
            _cards = WishPool.BuildFor(_player, WishPoolSource.Others, characterId);
            Log.Info($"[WishRoulette] 心愿池切成其他角色 {characterId}，{_cards.Count} 张");
            RebuildDropdown();
            RefreshInfo();
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 切角色池出错：" + ex);
        }
    }

    // ---------------------------------------------------------------- 投入

    /// <summary>投钱是一个开关：一个火堆只能「开/关」一次，不能叠多层。</summary>
    private void OnAddGoldStack()
    {
        WishState state = WishStore.For(_player);
        if (state.RolledThisRestSite && !DebugNoRestSiteLimit)
        {
            return;
        }

        state.GoldStacks = state.GoldStacks > 0 ? 0 : 1;
        RefreshInfo();
    }

    private static int HpCostNow(Player player)
    {
        int maxHp = player?.Creature?.MaxHp ?? 0;
        return Math.Max(1, maxHp * WishMath.HpCostPercent / 100);
    }

    private int GoldCostNow(WishState state) => WishMath.GoldPrice(state.HalfPriceNext) * state.GoldStacks;

    private int ChanceWith(WishState state, int goldStacks, bool payHp, bool payMaxHp)
    {
        int baseChance = WishMath.BaseChance;
        CardModel card = WishPool.FindCard(_player, state.WishedCardId);
        if (card != null)
        {
            baseChance = WishPool.BaseChanceOf(card);
        }

        return WishMath.Chance(baseChance, goldStacks, payHp, payMaxHp, state.Pity);
    }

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

    // ---------------------------------------------------------------- 刷新

    private void RefreshInfo()
    {
        WishState state = WishStore.For(_player);
        string wish = string.IsNullOrEmpty(state.WishedCardId) ? "（还没选）" : CardTitle(state.WishedCardId);
        _info.Text = $"心愿：{wish}　愿力：{state.Pity}　金币：{_player.Gold}　" +
                     $"生命：{_player.Creature?.CurrentHp}/{_player.Creature?.MaxHp}　" +
                     $"这次概率：{CurrentChance(state)}%" +
                     (state.GotWishThisRun ? "　（本局已拿过心愿）" : string.Empty) +
                     (state.RolledThisRestSite && !DebugNoRestSiteLimit ? "　（本火堆已抽）" : string.Empty);

        // 遗物模式：信息行与描述都换成遗物的
        if (_source == WishPoolSource.Relics && _relics != null)
        {
            string rid = string.IsNullOrEmpty(_descId) ? state.WishedCardId : _descId;
            WishRelicOption picked = _relics.Find(r => r.Id == rid);
            if (picked != null)
            {
                string relicDesc = RelicText(picked.Model, "Description");
                if (string.IsNullOrEmpty(relicDesc))
                {
                    relicDesc = RelicText(picked.Model, "DynamicDescription");
                }

                _info.Text = $"心愿：{picked.Title}　愿力：{state.Pity}　金币：{_player.Gold}　" +
                             $"生命：{_player.Creature?.CurrentHp}/{_player.Creature?.MaxHp}　" +
                             $"这次概率：{CurrentChance(state)}%" +
                             (state.GotWishThisRun ? "　（本局已拿过心愿）" : string.Empty) +
                     (state.RolledThisRestSite && !DebugNoRestSiteLimit ? "　（本火堆已抽）" : string.Empty);

                FillDescription(string.IsNullOrEmpty(relicDesc)
                        ? $"[{picked.Tag}] {picked.Title}\n（这件遗物没有描述文本）"
                        : $"[{picked.Tag}] {picked.Title}\n{relicDesc}");
                if (_cardArt != null)
                {
                    _cardArt.Texture = RelicIcon(picked.Model);
                }

                UpdateRollButton(state);
                return;
            }
        }

        FillDescription(DescribeWish(string.IsNullOrEmpty(_descId) ? state.WishedCardId : _descId));
        if (_cardArt != null)
        {
            string artId = string.IsNullOrEmpty(_descId) ? state.WishedCardId : _descId;
            try
            {
                _cardArt.Texture = WishPool.FindCard(_player, artId)?.Portrait;
            }
            catch (Exception)
            {
                _cardArt.Texture = null;
            }
        }

        int nowChance = CurrentChance(state);
        int afterGold = ChanceWith(state, state.GoldStacks > 0 ? 0 : 1, state.PayHp, state.PayMaxHp);
        int afterHp = ChanceWith(state, state.GoldStacks, !state.PayHp, state.PayMaxHp);
        int afterMaxHp = ChanceWith(state, state.GoldStacks, state.PayHp, !state.PayMaxHp);

        _goldButton.Text = (state.GoldStacks > 0 ? "✓ " : string.Empty)
            + $"投钱 {WishMath.GoldPrice(state.HalfPriceNext)} 金（{nowChance}% → {afterGold}%）";
        _goldButton.Disabled = state.RolledThisRestSite && !DebugNoRestSiteLimit;

        _hpCheck.Text = (state.PayHp ? "✓ " : string.Empty)
                        + $"付血 -{HpCostNow(_player)}（{nowChance}% → {afterHp}%）";
        _hpCheck.AddThemeColorOverride("font_color",
            state.PayHp ? new Color(1f, 0.55f, 0.45f) : new Color(0.9f, 0.9f, 0.9f));
        _hpCheck.Disabled = state.RolledThisRestSite && !DebugNoRestSiteLimit;

        _maxHpCheck.Text = (state.PayMaxHp ? "✓ " : string.Empty)
                           + $"扣血上限 -{WishMath.MaxHpCost}（{nowChance}% → {afterMaxHp}%）";
        _maxHpCheck.AddThemeColorOverride("font_color",
            state.PayMaxHp ? new Color(1f, 0.55f, 0.45f) : new Color(0.9f, 0.9f, 0.9f));
        _maxHpCheck.Disabled = state.RolledThisRestSite && !DebugNoRestSiteLimit;

        if (_colorlessBtn != null)
        {
            _colorlessBtn.Text = state.UnlockedColorless ? "无色牌 ✓" : $"无色牌（{WishMath.ColorlessUnlock} 金）";
        }

        if (_charDropdown != null && !string.IsNullOrEmpty(_charId) && state.UnlockedCharacterPools.Contains(_charId))
        {
            Log.Info($"[WishRoulette] 当前其他角色池 {_charId} 已解锁");
        }

        UpdateRollButton(state);
    }

    /// <summary>抽奖按钮的可用状态与外观（遗物分支提前 return，必须单独抽出来调用）。</summary>
    private void UpdateRollButton(WishState state)
    {
        if (_rollButton == null)
        {
            return;
        }

        bool usedUp = state.GotWishThisRun;
        _rollButton.Disabled = usedUp ||
                               (state.RolledThisRestSite && !DebugNoRestSiteLimit) ||
                               string.IsNullOrEmpty(state.WishedCardId);
        int cost = GoldCostNow(state);
        _rollButton.Text = usedUp
            ? "本局已用完"
            : (cost > 0 ? $"抽一次（{cost} 金）" : "抽一次（免费）");
        _rollButton.Modulate = usedUp ? new Color(1f, 1f, 1f, 0.4f) : new Color(1f, 1f, 1f, 1f);
    }

    private string CardTitle(string id)
    {
        foreach (WishCardOption option in _cards)
        {
            if (option.Id == id)
            {
                return option.Title;
            }
        }

        CardModel card = WishPool.FindCard(_player, id);
        try
        {
            return card?.Title ?? id;
        }
        catch (Exception)
        {
            return id;
        }
    }

    /// <summary>
    /// 玩家这一格的能量图标（卡面「0 🔵 费」中间那颗）。游戏把它当行内图，
    /// 这里按角色 id 拼贴图路径，存在就插 BBCode，不存在就留空。
    /// </summary>
    private string EnergyIconBbcode()
    {
        try
        {
            string id = _player?.Character?.Id.ToString()?.ToLowerInvariant();
            if (string.IsNullOrEmpty(id))
            {
                return string.Empty;
            }

            string path = $"res://images/packed/sprite_fonts/{id}_energy_icon.png";
            return ResourceLoader.Exists(path) ? $"[img]{path}[/img]" : string.Empty;
        }
        catch (Exception)
        {
            return string.Empty;
        }
    }

    private string DescribeWish(string id)
    {
        if (string.IsNullOrEmpty(id))
        {
            return "还没选牌。上面下拉框里挑一张，下面会显示它的效果。";
        }

        // 同一张牌只解析一次：之前每次 RefreshInfo 都会往 card.Description 上再 AddTo 一
        // 遍动态变量，同一张牌反复选中时绑定会不断累积（腐化这类能力牌尤其容易把界面拖死）
        if (_descCache.TryGetValue(id, out string cached))
        {
            return cached;
        }

        Log.Info($"[WishRoulette] 解析描述开始 {id}");
        CardModel card = WishPool.FindCard(_player, id);
        if (card == null)
        {
            return id;
        }

        string type = card.Type switch
        {
            CardType.Attack => "攻击",
            CardType.Skill => "技能",
            CardType.Power => "能力",
            _ => card.Type.ToString(),
        };

        string desc = string.Empty;
        try
        {
            // 关键：把卡牌的动态数值（伤害/格挡/层数…）绑到 LocString 上再取文本，
            // 否则占位符 {Damage:diff()} 会原样显示成 X。这是卡牌 UI 自己走的同一条路。
            MegaCrit.Sts2.Core.Localization.LocString loc = card.Description;
            card.DynamicVars.AddTo(loc);
            desc = loc.GetFormattedText() ?? string.Empty;
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 取牌面描述失败：" + ex.Message);
            try
            {
                desc = card.Description?.GetFormattedText() ?? string.Empty;
            }
            catch (Exception)
            {
                desc = string.Empty;
            }
        }

        // 能量图标是 SmartFormat 的行内图，Label 里画不出来，直接去掉（前面的数字还在，读起来就是「0费攻击牌」）
        // 能量图标不是贴图路径，是角色资源里的 Texture2D；这里留标记，渲染时插图片
        // {IfUpgraded:show:升级后|升级前} —— 我们给的是未升级的牌，取竖线后面那段
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"[{(]IfUpgraded:show:([^{}]*)[})]", m =>
        {
            string[] parts = m.Groups[1].Value.Split('|');
            return parts[parts.Length - 1].TrimEnd('+');
        });
        // 其它没展开的花括号占位一律清掉，别再漏原文
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"\{[^{}]*\}", string.Empty);
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"[{(]energyPrefix:energyIcons\(\d+\)[})]", "能量");
        // 其它行内图标（星辰、能量球之类）画不出图，用一个符号占位，别让句子变成「获得。」
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"[{(][^{}()]*Icons\([^{}]*\)[})]", "✦");
        // 没绑定上的动态变量（mod 卡的变量名不固定）用 ? 代替，别再吐出「:diff()」这种噪声
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"[({]([A-Za-z][\w]*):diff\(\)[})]", "\u300a$1\u300b");

        // 只去富文本标签，保留真实数值；同时清掉 res:// 贴图路径和 <img> 这类标记
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"<[^>]*>", string.Empty);
        // 先把游戏富文本标签清掉，最后再把贴图路径包成 BBCode（顺序反了 [img] 会被当标签删掉）
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"\[/?[a-zA-Z][^\]]*\]", string.Empty);
        desc = System.Text.RegularExpressions.Regex.Replace(desc, @"\s+", " ").Trim();
        desc = ResolvePlaceholders(desc, card);
        desc = InlineIconsToBbcode(desc);

        string final = string.IsNullOrEmpty(desc) ? $"[{type}]" : $"[{type}] {desc}";
        _descCache[id] = final;
        Log.Info($"[WishRoulette] 解析描述完成 {id}（{final.Length} 字）");
        return final;
    }

    // ---------------------------------------------------------------- 抽

    private async void OnRollPressed()
    {
        try
        {
            WishState state = WishStore.For(_player);
            if (state.GotWishThisRun)
            {
                SetResult("本局已经拿过心愿了（一局一张）");
                RefreshInfo();
                return;
            }

            if ((state.RolledThisRestSite && !DebugNoRestSiteLimit) || string.IsNullOrEmpty(state.WishedCardId))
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

            if (goldCost > 0)
            {
                await PlayerCmd.LoseGold((decimal)goldCost, _player, GoldLossType.Spent);
                PersistRun();
            }

            if (hpCost > 0)
            {
                int afterHp = Math.Max(1, (_player.Creature?.CurrentHp ?? 1) - hpCost);
                await CreatureCmd.SetCurrentHp(_player.Creature, afterHp);
            }

            if (state.PayMaxHp)
            {
                int newMax = Math.Max(1, (_player.Creature?.MaxHp ?? 1) - WishMath.MaxHpCost);
                await CreatureCmd.SetMaxHp(_player.Creature, newMax);
                if ((_player.Creature?.CurrentHp ?? 0) > newMax)
                {
                    await CreatureCmd.SetCurrentHp(_player.Creature, newMax);
                }
            }

            int chance = CurrentChance(state);
            state.HalfPriceNext = false;

            var rng = new Random(System.Environment.TickCount ^ (int)_player.NetId);
            bool hit = WishMath.Hit(chance, rng);
            state.RolledThisRestSite = true;
            state.LastRolledKey = WishStore.CurrentKey;
            WishPersistence.Save();

            if (hit)
            {
                state.Pity = WishMath.AfterHit(state.Pity);
                state.GotWishThisRun = true;
                SetResult($"中了！（{chance}%）");
                Log.Info($"[WishRoulette] 抽中 {state.WishedCardId}（{chance}%），立刻开奖励界面");
                if (_root != null)
                {
                    _root.Visible = false;
                }

                WishRelicOption pickedRelic = null;
                if (_relics != null)
                {
                    pickedRelic = _relics.Find(r => r.Id == state.WishedCardId);
                }

                if (pickedRelic != null)
                {
                    await WishGrant.OfferWishRelic(_player, pickedRelic.Model);
                }
                else
                {
                    await WishGrant.OfferWishCard(_player, state.WishedCardId);
                }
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

    private void SetResult(string text)
    {
        if (_result != null)
        {
            _result.Text = text;
        }
    }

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

            return ThemeDB.GetProjectTheme();
        }
        catch (Exception)
        {
            return null;
        }
    }
}
