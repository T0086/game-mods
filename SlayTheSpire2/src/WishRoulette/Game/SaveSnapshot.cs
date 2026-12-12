using System;
using System.IO;
using System.Linq;
using Godot;
using MegaCrit.Sts2.Core.Logging;

namespace WishRoulette.Game;

/// <summary>
/// 多人局内 SL 的第一层：存档快照。
///
/// 做法是文件层的——把「本局的存档文件」复制一份到 mod 自己的目录里，需要的时候再盖回去。
/// 恢复之后游戏里的内存状态不会自己倒带，所以要靠玩家回主菜单「继续」读完档；
/// 多人房则要房主重新开房、大家读同一个档（游戏本身只支持同一批人继续同一局）。
///
/// 快照时机：每场战斗开始前自动拍一张（覆盖同名文件，只留一层），F8 手动拍，F9 盖回去。
/// </summary>
internal static class SaveSnapshot
{
    private static readonly string[] RunFiles = { "current_run.save", "current_run_mp.save" };

    public static string Dir
    {
        get
        {
            string saves = WishPersistence.SavesDir;
            return saves == null ? null : Path.Combine(saves, "wishroulette-snap");
        }
    }

    /// <summary>拍一张快照。返回拍到了几个文件。</summary>
    public static int Snapshot(string reason)
    {
        try
        {
            string saves = WishPersistence.SavesDir;
            string dir = Dir;
            if (saves == null || dir == null)
            {
                Log.Info("[WishRoulette] SL：找不到存档目录，这次没拍快照");
                return 0;
            }

            Directory.CreateDirectory(dir);
            int copied = 0;
            foreach (string name in RunFiles)
            {
                string src = Path.Combine(saves, name);
                if (!File.Exists(src))
                {
                    continue;
                }

                File.Copy(src, Path.Combine(dir, name + ".snap"), true);
                copied++;
            }

            Log.Info($"[WishRoulette] SL：拍了快照（{reason}，{copied} 个文件）→ {dir}");
            return copied;
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] SL：拍快照出错：" + ex);
            return 0;
        }
    }

    /// <summary>把最近一次快照盖回存档。返回还原了几个文件。</summary>
    public static int RestoreLatest()
    {
        try
        {
            string saves = WishPersistence.SavesDir;
            string dir = Dir;
            if (saves == null || dir == null || !Directory.Exists(dir))
            {
                Log.Info("[WishRoulette] SL：还没有快照可还原");
                return 0;
            }

            int restored = 0;
            foreach (string name in RunFiles)
            {
                string snap = Path.Combine(dir, name + ".snap");
                if (!File.Exists(snap))
                {
                    continue;
                }

                File.Copy(snap, Path.Combine(saves, name), true);
                restored++;
            }

            Log.Info($"[WishRoulette] SL：已还原 {restored} 个存档文件。" +
                     "回主菜单点「继续」才会读回来；多人房要房主重开、大家读同一份");
            return restored;
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] SL：还原出错：" + ex);
            return 0;
        }
    }
}

/// <summary>F7 = 开关心愿面板（兜底，按钮画不出来时也能用）；F8 = 手动拍快照；F9 = 还原最近一次快照。</summary>
internal sealed class SlHotkeyNode : Node
{
    private bool _f7Down;
    private bool _f8Down;
    private bool _f9Down;

    public override void _Process(double delta)
    {
        try
        {
            bool f7 = Input.IsKeyPressed(Key.F7);
            if (f7 && !_f7Down)
            {
                WishPanel.ToggleCurrent();
            }

            _f7Down = f7;

            bool f8 = Input.IsKeyPressed(Key.F8);
            if (f8 && !_f8Down)
            {
                SaveSnapshot.Snapshot("F8 手动");
            }

            _f8Down = f8;

            bool f9 = Input.IsKeyPressed(Key.F9);
            if (f9 && !_f9Down)
            {
                SaveSnapshot.RestoreLatest();
            }

            _f9Down = f9;
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] SL 热键出错：" + ex);
        }
    }
}
