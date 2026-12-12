using System;
using Godot;
using MegaCrit.Sts2.Core.Logging;

namespace WishRoulette.Game;

/// <summary>
/// 给面板套一层「游戏自己那种」底：优先借当前界面主题里的 PanelContainer 样式，
/// 借不到就用一块暗色羊皮纸风格的自绘底。
/// </summary>
internal static class PanelSkin
{
    public static void Apply(PanelContainer panel, Node context)
    {
        try
        {
            Theme theme = FindTheme(context);
            if (theme != null)
            {
                StyleBox fromTheme = theme.GetStylebox("panel", "PanelContainer");
                if (fromTheme != null)
                {
                    panel.AddThemeStyleboxOverride("panel", fromTheme);
                    Log.Info("[WishRoulette] 面板底用了游戏主题的 PanelContainer 样式");
                    return;
                }
            }

            var style = new StyleBoxFlat();
            style.BgColor = new Color(0.13f, 0.11f, 0.09f, 0.97f);
            style.BorderColor = new Color(0.62f, 0.52f, 0.33f, 1f);
            style.SetBorderWidthAll(3);
            style.SetCornerRadiusAll(6);
            style.SetContentMarginAll(14);
            panel.AddThemeStyleboxOverride("panel", style);
            Log.Info("[WishRoulette] 面板底用自绘羊皮纸风格（没借到主题样式）");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] 套面板底出错：" + ex.Message);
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
