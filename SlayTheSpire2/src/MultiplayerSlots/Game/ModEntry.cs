using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using Godot;
using HarmonyLib;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Modding;
using MegaCrit.Sts2.Core.Nodes.Screens.MainMenu;
using MegaCrit.Sts2.Core.Saves;
using MegaCrit.Sts2.Core.Saves.Managers;

namespace MultiplayerSlots;

﻿/// <summary>
/// 有多人存档时原版会藏起「创建多人游戏」，这里把它放回来。
/// </summary>
[HarmonyPatch(typeof(NMultiplayerSubmenu), "_Ready")]
internal static class ShowHostButtonPatch
{
    private static void Postfix(NMultiplayerSubmenu __instance)
    {
        Apply(__instance, "Ready");
    }

    internal static void Apply(NMultiplayerSubmenu instance, string where)
    {
        try
        {
            System.Reflection.FieldInfo field = typeof(NMultiplayerSubmenu).GetField(
                "_hostButton",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public);
            if (field?.GetValue(instance) is Control host)
            {
                if (!host.Visible)
                {
                    host.Visible = true;
                    Log.Info($"[MultiplayerSlots] 已把「创建多人游戏」按钮放出来（{where}）");
                }
            }
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 放出创建按钮出错：" + ex.Message);
        }
    }
}

[HarmonyPatch(typeof(NMultiplayerSubmenu), "OnSubmenuOpened")]
internal static class ShowHostButtonOnOpenPatch
{
    private static void Postfix(NMultiplayerSubmenu __instance)
    {
        ShowHostButtonPatch.Apply(__instance, "Opened");
    }
}

[ModInitializer("Initialize")]
public static class ModEntry
{
    public const string ModId = "MultiplayerSlots";
    public const string Version = "0.8.0";

    public static void Initialize()
    {
        // 越早越好：有排好的槽就在游戏读档之前盖回去
        try
        {
            SlotBank.ApplyPending();
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 启动切槽出错：" + ex.Message);
        }

        int ok = 0;
        int bad = 0;
        try
        {
            var harmony = new Harmony(ModId);
            foreach (Type type in typeof(ModEntry).Assembly.GetTypes())
            {
                if (!type.IsClass || type.GetCustomAttributes(typeof(HarmonyPatch), true).Length == 0)
                {
                    continue;
                }

                try
                {
                    harmony.CreateClassProcessor(type).Patch();
                    ok++;
                    Log.Info($"[MultiplayerSlots] 补丁已挂：{type.Name}");
                }
                catch (Exception ex)
                {
                    bad++;
                    Log.Error($"[MultiplayerSlots] 补丁挂不上：{type.Name} —— {ex.Message}");
                }
            }

            Log.Info($"[MultiplayerSlots] 已加载 v{Version}：补丁 {ok} 成功 / {bad} 失败");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 初始化失败：" + ex);
        }
    }
}

/// <summary>
/// 每次写出多人存档（SaveRun(SerializableRun, isMultiplayer=true)）之后，
/// 把文件抓进当前槽位。单机存档不动。
/// </summary>
[HarmonyPatch(typeof(RunSaveManager), nameof(RunSaveManager.SaveRun), new[] { typeof(SerializableRun), typeof(bool) })]
internal static class CaptureMultiplayerSave
{
    private static void Postfix(Task __result, SerializableRun save, bool isMultiplayer)
    {
        if (!isMultiplayer || __result == null)
        {
            return;
        }

        __result.ContinueWith(_ =>
        {
            try
            {
                int actIndex = save?.CurrentActIndex ?? 0;
                int players = save?.Players?.Count ?? 0;
                // 记参与玩家：角色 + NetId。顺序必须跟 SlotBank.ReadPlayersFromSave 一致
                // （角色在前、netId 在后、/ 分隔），否则同一个槽两种格式混着写，面板解析会错。
                string names = string.Empty;
                if (save?.Players != null)
                {
                    names = string.Join("/", save.Players.Select(p =>
                        (p?.CharacterId?.Entry ?? "?") + ":" + (p?.NetId.ToString() ?? "?")));
                }

                string id = SlotBank.ActiveSlotId;
                // 先看是不是开了新的一局：是的话把旧局另存出去，别让新局把它冲掉
                SlotBank.ArchiveActiveIfNewRun(names);
                SlotBank.Capture(id, id, actIndex, players, names);
            }
            catch (Exception ex)
            {
                Log.Error("[MultiplayerSlots] 抓存档出错：" + ex);
            }
        });
    }
}

/// <summary>
/// 主菜单「多人模式」里多一个入口：复制游戏自己的 NSubmenuButton（就是「创建 / 加入」那种卡），
/// 文案改成「多人存档槽」，点开槽位面板。复制出来的节点不会带上原按钮连到子菜单的信号。
/// </summary>
[HarmonyPatch(typeof(NMultiplayerSubmenu), "_Ready")]
internal static class HostSubmenuSlotsButton
{
    private static void Postfix(NMultiplayerSubmenu __instance)
    {
        // 挂在「创建 / 加入」这个界面，作为第三张卡追加到末尾。
        // 追加（AddChild）而不是插到固定位置，原生两张卡不会被顶掉。
        try
        {
            if (__instance.HasNode("MultiplayerSlotsButton"))
            {
                return;
            }

            // 0.111 起 NMultiplayerHostSubmenu 上的 _hostButton 字段没了，
            // 于是改成在节点树里找任意一个原生子菜单按钮当模板复制，
            // 不再依赖任何私有字段名，版本一换也不会整条挂不上。
            Node load = FindTemplateButton(__instance);
            Node container = load?.GetParent();
            if (load == null || container == null)
            {
                Log.Info("[MultiplayerSlots] 创建子菜单里没找到按钮容器");
                return;
            }

            var button = load.Duplicate() as NSubmenuButton;
            if (button == null)
            {
                Log.Info("[MultiplayerSlots] 复制 NSubmenuButton 失败");
                return;
            }

            button.Name = "MultiplayerSlotsButton";
            button.Visible = true;
            container.AddChild(button);
            _ = FixTextsNextFrame(button);
            button.Connect("Released",
                Callable.From<MegaCrit.Sts2.Core.Nodes.GodotExtensions.NClickableControl>(_ =>
                {
                    try
                    {
                        SlotsPanel.Toggle(__instance);
                    }
                    catch (Exception ex)
                    {
                        Log.Error("[MultiplayerSlots] 打开槽位面板出错：" + ex);
                    }
                }));

            Log.Info("[MultiplayerSlots] 创建菜单已加「多人存档槽」（原生卡样式）");
            FitCardsToViewport(__instance, container);
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 挂菜单按钮出错：" + ex);
        }
    }


    /// <summary>
    /// 五张卡并排会超出屏宽（1723px 下就会切边）。这里按可用宽度整体缩一下，
    /// 卡片和间距一起缩，不改任何布局参数，也不动原生的两张卡。
    /// </summary>
    private static void FitCardsToViewport(Node instance, Node container)
    {
        try
        {
            // 不再要求 instance 是 Control：NMultiplayerSubmenu 不是 Control，
            // 之前那行一判断就 return 了，整套缩放从来没跑过。
            if (container is not Control box)
            {
                Log.Info("[MultiplayerSlots] 卡片容器不是 Control，跳过缩放");
                return;
            }

            // 要读「内容最小尺寸」，不是容器当前尺寸。
            // 容器会被父级压缩（实测 Size.X=1560），但五张卡真实需要 2000+，
            // 拿 Size 来比就会算成「够用」而不缩——所以优先取最小尺寸。
            float need = box.GetCombinedMinimumSize().X;
            if (need <= 1f)
            {
                need = box.Size.X;
            }

            float have = box.GetViewportRect().Size.X - 60f;
            Log.Info($"[MultiplayerSlots] 卡片布局：需要 {need:0}px，可用 {have:0}px");
            if (need <= 1f || have <= 1f || need <= have)
            {
                return;
            }

            float s = have / need;
            // Scale 只是视觉变换，不改布局；要真让它们排得下，得缩每张卡的最小宽度。
            foreach (Node child in box.GetChildren())
            {
                if (child is Control card && card.CustomMinimumSize.X > 1f)
                {
                    card.CustomMinimumSize = new Vector2(card.CustomMinimumSize.X * s, card.CustomMinimumSize.Y);
                }
            }

            box.Scale = new Vector2(s, s);
            Log.Info($"[MultiplayerSlots] 卡片整体缩到 {s:0.##}（需要 {need:0}px，可用 {have:0}px）");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 缩放卡片出错：" + ex.Message);
        }
    }

    private static Node FindTemplateButton(Node root)
    {
        if (root == null)
        {
            return null;
        }

        foreach (Node child in root.GetChildren())
        {
            if (child is NSubmenuButton)
            {
                return child;
            }

            Node deep = FindTemplateButton(child);
            if (deep != null)
            {
                return deep;
            }
        }

        return null;
    }

    private static async System.Threading.Tasks.Task FixTextsNextFrame(NSubmenuButton button)
    {
        try
        {
            if (button == null || !button.IsInsideTree())
            {
                return;
            }

            await button.ToSignal(button.GetTree(), SceneTree.SignalName.ProcessFrame);
            if (!GodotObject.IsInstanceValid(button))
            {
                return;
            }

            Type t = typeof(NSubmenuButton);
            if (HarmonyLib.AccessTools.Field(t, "_title")?.GetValue(button) is Label title)
            {
                title.Text = "多人存档槽";
            }

            if (HarmonyLib.AccessTools.Field(t, "_description")?.GetValue(button) is RichTextLabel desc)
            {
                desc.Text = "查看 / 载入 / 删除多人存档槽。";
            }

            if (button.GetNodeOrNull<TextureRect>("%Lock") is TextureRect lockIcon)
            {
                lockIcon.Visible = false;
            }


            Log.Info("[MultiplayerSlots] 菜单卡文案已改好");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 改菜单卡文案出错：" + ex.Message);
        }
    }
}
