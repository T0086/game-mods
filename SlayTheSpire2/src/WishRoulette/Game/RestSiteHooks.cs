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

    private static bool _startupRestoreTried;

    /// <summary>启动时（游戏读档之前）把上次 F9 登记的还原执行掉，只跑一次。</summary>
    public static void TryStartupRestore()
    {
        if (_startupRestoreTried)
        {
            return;
        }

        _startupRestoreTried = true;
        SaveSnapshot.ApplyPendingRestoreIfAny();
    }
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

            var hotkeys = new SlHotkeyNode();
            hotkeys.Name = "SlHotkey";
            layer.AddChild(hotkeys);
            Button entry = panel.CreateEntryButton();
            entry.Name = "WishRouletteEntry";

            Control choices = __instance.GetNodeOrNull<Control>("%ChoicesContainer")
                              ?? __instance.GetNodeOrNull<Control>("ChoicesContainer");
            if (choices != null)
            {
                entry.Position = NextSlotPosition(choices);
                entry.Size = new Vector2(170, 210);
                choices.AddChild(entry);
                WishUi.Entry = entry;

                Log.Info($"[WishRoulette] 许愿按钮放进 ChoicesContainer，位置 {entry.Position}，" +
                         $"容器里原有 {choices.GetChildCount() - 1} 个选项");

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

    private static async System.Threading.Tasks.Task LogButtonRectNextFrame(Button entry)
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
