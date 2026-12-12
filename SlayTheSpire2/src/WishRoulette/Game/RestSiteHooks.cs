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
            WishStore.OnRestSiteEntered();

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

            var panel = new WishPanel(me);
            panel.AttachTo(host);
            Button entry = panel.CreateEntryButton();
            entry.Name = "WishRouletteEntry";

            Control choices = __instance.GetNodeOrNull<Control>("%ChoicesContainer")
                              ?? __instance.GetNodeOrNull<Control>("ChoicesContainer");
            if (choices != null)
            {
                entry.Position = NextSlotPosition(choices);
                entry.Size = new Vector2(190, 64);
                entry.ZIndex = 50;
                choices.AddChild(entry);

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

        return any ? new Vector2(maxX + 40f, y) : new Vector2(400f, 140f);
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
