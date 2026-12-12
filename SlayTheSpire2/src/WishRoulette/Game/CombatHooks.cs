using System;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Nodes.Rooms;

namespace WishRoulette.Game;

/// <summary>
/// 战斗开始时自动拍一张存档快照，并把 F8/F9 热键节点挂到这一场的 UI 里。
/// 挂节点要有现成的 Node，战斗房间正好是——它的 _Ready 一定在场景树里。
/// </summary>
[HarmonyPatch(typeof(NCombatRoom), "_Ready")]
internal static class CombatStartSnapshot
{
    private static void Postfix(NCombatRoom __instance)
    {
        try
        {
            SaveSnapshot.Snapshot("战斗开始前");

            if (__instance.HasNode("WishRouletteSlLayer"))
            {
                return;
            }

            var layer = new CanvasLayer();
            layer.Name = "WishRouletteSlLayer";
            layer.Layer = 120;
            __instance.AddChild(layer);

            var hotkeys = new SlHotkeyNode();
            hotkeys.Name = "SlHotkey";
            layer.AddChild(hotkeys);

            Log.Info("[WishRoulette] SL 热键已挂（F8 快照 / F9 还原）");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 战斗快照挂载出错：" + ex);
        }
    }
}
