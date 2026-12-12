using System;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Context;
using MegaCrit.Sts2.Core.Entities.Players;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Nodes.Rooms;
using MegaCrit.Sts2.Core.Rooms;
using MegaCrit.Sts2.Core.Runs;

namespace WishRoulette.Game;

/// <summary>
/// 记下当前局的 IRunState：LocalContext.GetMe 需要它才能找到本地玩家。
/// </summary>
[HarmonyPatch(typeof(RestSiteRoom), "EnterInternal")]
internal static class CaptureRunState
{
    private static void Prefix(IRunState runState)
    {
        Shared.CurrentRun = runState;
    }
}

internal static class Shared
{
    public static IRunState CurrentRun;

}

/// <summary>
/// 火堆界面挂载点。
///
/// 反编译确认的节点结构（NRestSiteRoom）：
///   %Header / %Description / %ChoicesContainer / %ChoicesScreen / %ProceedButton / BgContainer
///
/// 第一版把按钮直接加到房间根节点下，实机看不见（被背景/HUD 盖住或坐标系不对）。
/// 这一版改为塞进 %ChoicesContainer —— 就是放「休息 / 锻造」那两张卡的地方，
/// 跟着那排一起显示，天然在最上层。面板仍然放独立的 CanvasLayer（层 100）。
/// </summary>
[HarmonyPatch(typeof(NRestSiteRoom), "UpdateRestSiteOptions")]
internal static class RestSiteUiHook
{
    private static void Postfix(NRestSiteRoom __instance)
    {
        try
        {
            if (__instance.HasNode("WishRouletteLayer"))
            {
                Log.Info("[WishRoulette] 火堆层已存在，跳过");
                return;
            }

            Player me = SafeLocalPlayer();
            if (me == null)
            {
                Log.Info("[WishRoulette] 拿不到本地玩家，这次不挂许愿入口");
                return;
            }

            WishStore.EnsureRun(me.RunState);
            WishPersistence.EnsureLoaded(me.RunState);
            WishStore.OnRestSiteEntered(WishStore.KeyOf(Shared.CurrentRun));

            // 面板放高层 CanvasLayer，保证在房间 UI 之上
            var layer = new CanvasLayer();
            layer.Name = "WishRouletteLayer";
            layer.Layer = 100;
            __instance.AddChild(layer);

            var host = new Control();
            host.Name = "WishRouletteHost";
            host.SetAnchorsPreset(Control.LayoutPreset.FullRect);
            host.MouseFilter = Control.MouseFilterEnum.Ignore;
            layer.AddChild(host);
            WishUi.Host = host;

            var panel = new WishPanel(me);
            panel.AttachTo(host);

            // 优先用游戏自己的火堆选项按钮：和「休息 / 锻造」同一套场景，样式完全一致。
            // 先把「许愿」的名字/说明并进词条表，否则界面会显示 OPTION_WishRoulette.*
            WishLoc.Ensure();
            Control entry = TryCreateNativeEntry(me) ?? panel.CreateEntryButton();
            entry.Name = "WishRouletteEntry";

            Control choices = __instance.GetNodeOrNull<Control>("%ChoicesContainer")
                              ?? __instance.GetNodeOrNull<Control>("ChoicesContainer");
            if (choices != null)
            {
                entry.Position = NextSlotPosition(choices);
                entry.Size = new Vector2(170, 210);
                choices.AddChild(entry);
                WishUi.Entry = entry;
                if (entry is MegaCrit.Sts2.Core.Nodes.RestSite.NRestSiteButton native)
                {
                    FixNativeEntryNow(native);
                    if (WishStore.For(me).GotWishThisRun)
                    {
                        native.Disable();
                        if (native.GetNodeOrNull<Label>("Label") is Label usedLabel)
                        {
                            usedLabel.Text = "许愿（本局已用）";
                        }

                        Log.Info("[WishRoulette] 本局已用过心愿，许愿卡置灰");
                    }
                    // 画幅收一点：和另外两张一样大太抢眼
                    native.Scale = new Vector2(0.85f, 0.85f);
                    Log.Info("[WishRoulette] 许愿卡缩放到 0.85");
                }

                Log.Info($"[WishRoulette] 许愿按钮放进 ChoicesContainer，位置 {entry.Position}，" +
                         $"容器里原有 {choices.GetChildCount() - 1} 个选项");

                // 面板贴到「许愿」卡正下方
                panel.PlaceUnder(entry);

                // 容器有布局的话，位置会被它接管；再把面板也挂回这里没意义，保持 CanvasLayer
            }
            else
            {
                entry.Position = new Vector2(48, 150);
                entry.Size = new Vector2(160, 52);
                host.AddChild(entry);
                Log.Info("[WishRoulette] 没找到 ChoicesContainer，按钮退回 CanvasLayer");
            }

            Log.Info($"[WishRoulette] 火堆入口已挂上（玩家 net={me.NetId}，" +
                     $"房间尺寸 {__instance.Size.X}x{__instance.Size.Y}）");

            // 下一帧再报一次按钮的真实屏幕矩形：容器可能接管布局、也可能把它挤出可视区，
            // 只有布局跑完之后拿到的 rect 才是玩家真正看到的位置。
            _ = LogButtonRectNextFrame(entry);
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 挂火堆入口出错：" + ex);
        }
    }


    /// <summary>
    /// 用 NRestSiteButton 场景造一个真选项按钮。拿不到就返回 null，调用方退回自绘按钮。
    /// 造出来后要么在两帧后改标题/图标（此时子节点已就绪）。
    /// </summary>
    private static Control TryCreateNativeEntry(Player me)
    {
        try
        {
            System.Reflection.FieldInfo pathField = AccessTools.Field(
                typeof(MegaCrit.Sts2.Core.Nodes.RestSite.NRestSiteButton), "_scenePath");
            string scenePath = pathField?.GetValue(null) as string;
            if (string.IsNullOrEmpty(scenePath))
            {
                Log.Info("[WishRoulette] 拿不到火堆按钮场景路径，退回自绘按钮");
                return null;
            }

            PackedScene scene = MegaCrit.Sts2.Core.Assets.PreloadManager.Cache.GetScene(scenePath);
            if (scene == null)
            {
                Log.Info($"[WishRoulette] 场景加载失败：{scenePath}");
                return null;
            }

            var button = scene.Instantiate<MegaCrit.Sts2.Core.Nodes.RestSite.NRestSiteButton>(
                PackedScene.GenEditState.Disabled);
            button.Option = new WishRestSiteOption(me);

            Log.Info("[WishRoulette] 用游戏原生火堆按钮造「许愿」");
            return button;
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 造原生火堆按钮失败，退回自绘：" + ex);
            return null;
        }
    }

    /// <summary>
    /// 原生按钮进树之后（_Ready 已经跑过，_label / _icon 都有值）把文案和图标改掉：
    /// 文案本是本地化 key（OPTION_WishRoulette.name），图标按 OptionId 拼路径、我们没这张图。
    /// </summary>
    private static void FixNativeEntryNow(MegaCrit.Sts2.Core.Nodes.RestSite.NRestSiteButton button)
    {
        try
        {
            Type t = typeof(MegaCrit.Sts2.Core.Nodes.RestSite.NRestSiteButton);

            object label = AccessTools.Field(t, "_label")?.GetValue(button);
            if (label is Godot.Label l)
            {
                l.Text = "许愿";
                Log.Info("[WishRoulette] 原生按钮文案改成「许愿」");
            }
            else if (label != null)
            {
                Traverse.Create(label).Property("Text").SetValue("许愿");
                Log.Info($"[WishRoulette] 原生按钮文案改成「许愿」（{label.GetType().Name}）");
            }
            else
            {
                Log.Info("[WishRoulette] 找不到原生按钮的 _label");
            }

            // 悬停说明：房间的 hover 只认它自己建的按钮，我们这张要自己接管说明文字
            try
            {
                button.MouseEntered += () =>
                {
                    var label = button.GetTree()?.Root?.GetNodeOrNull<RichTextLabel>("%Description");
                    if (label == null)
                    {
                        return;
                    }

                    label.Text = WishHoverDescription.WishDescription;
                };
            }
            catch (Exception ex)
            {
                Log.Error("[WishRoulette] 连悬停说明失败：" + ex.Message);
            }

            // 点击：房间只给它自己建的按钮接信号，我们这个是外挂的，得自己连
            try
            {
                button.Connect("Released",
                    Callable.From<MegaCrit.Sts2.Core.Nodes.GodotExtensions.NClickableControl>(_ =>
                    {
                        Log.Info("[WishRoulette] 原生许愿卡被点击");
                        WishPanel.ToggleCurrent();
                    }));
            }
            catch (Exception ex)
            {
                Log.Error("[WishRoulette] 连点击信号失败：" + ex.Message);
            }
            Texture2D portrait = WishUi.JackpotPortrait();
            object icon = AccessTools.Field(t, "_icon")?.GetValue(button);
            if (icon is TextureRect rect && portrait != null)
            {
                rect.Texture = portrait;
                rect.ExpandMode = TextureRect.ExpandModeEnum.IgnoreSize;
                rect.StretchMode = TextureRect.StretchModeEnum.KeepAspectCovered;
                Log.Info("[WishRoulette] 原生按钮图标换成大奖立绘");
            }
            else
            {
                Log.Info($"[WishRoulette] 原生按钮图标没换（icon={icon?.GetType().Name ?? "null"} portrait={(portrait != null)}）");
            }
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 改原生按钮出错：" + ex);
        }
    }

    /// <summary>把按钮排在现有选项右边（现有卡是横排）。</summary>
    private static Vector2 NextSlotPosition(Control container)
    {
        float maxX = 0f;
        float y = 0f;
        bool any = false;
        foreach (Node child in container.GetChildren())
        {
            if (child is Control c)
            {
                maxX = Math.Max(maxX, c.Position.X + c.Size.X);
                y = c.Position.Y;
                any = true;
            }
        }

        // y 可能是 -1（容器里的卡是按锚点摆的，Position 不代表可视坐标），
        // 直接照抄会让按钮贴到容器顶边甚至外面；夹一个下限，保证在火堆画面里看得见。
        if (!any)
        {
            return new Vector2(400f, 160f);
        }

        // 让按钮和其它两张卡垂直居中对齐，而不是只看第一张的 Position.Y
        float centerY = 0f;
        int count = 0;
        foreach (Node child in container.GetChildren())
        {
            if (child is Control c && c.Size.Y > 0f)
            {
                centerY += c.Position.Y + c.Size.Y / 2f;
                count++;
            }
        }

        float cardCenter = count > 0 ? centerY / count : y;
        return new Vector2(maxX + 40f, Math.Max(140f, cardCenter - 105f));
    }

    private static async System.Threading.Tasks.Task LogButtonRectNextFrame(Control entry)
    {
        try
        {
            if (entry == null || !entry.IsInsideTree())
            {
                return;
            }

            await entry.ToSignal(entry.GetTree(), SceneTree.SignalName.ProcessFrame);
            await entry.ToSignal(entry.GetTree(), SceneTree.SignalName.ProcessFrame);
            if (!entry.IsInsideTree())
            {
                return;
            }

            Rect2 rect = entry.GetGlobalRect();
            bool onScreen = rect.Size.X > 0 && rect.Size.Y > 0;
            Log.Info($"[WishRoulette] 许愿按钮 rect={rect.Position.X},{rect.Position.Y} {rect.Size.X}x{rect.Size.Y}" +
                     (onScreen ? string.Empty : "（尺寸为 0，可能没画出来）"));
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 报按钮位置出错：" + ex.Message);
        }
    }

    private static Player SafeLocalPlayer()
    {
        try
        {
            return LocalContext.GetMe(Shared.CurrentRun);
        }
        catch (Exception)
        {
            return null;
        }
    }
}
