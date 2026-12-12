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

    private const string PendingName = "restore.pending";

    /// <summary>
    /// F9 走这条路：不在快照当场覆盖存档。
    ///
    /// 原因：游戏退出/回主菜单时会自己再存一次，当场覆盖会被它冲掉。
    /// 所以只留一个标记，等下次启动、在读档之前由 ApplyPendingRestoreIfAny 覆盖。
    /// </summary>
    public static void MarkRestorePending()
    {
        try
        {
            string dir = Dir;
            if (dir == null || !Directory.Exists(dir))
            {
                Log.Info("[WishRoulette] SL：还没有快照可还原");
                return;
            }

            bool any = RunFiles.Any(n => File.Exists(Path.Combine(dir, n + ".snap")));
            if (!any)
            {
                Log.Info("[WishRoulette] SL：还没有快照可还原");
                return;
            }

            File.WriteAllText(Path.Combine(dir, PendingName), DateTime.Now.ToString("O"));
            Log.Info("[WishRoulette] SL：已登记「下次启动还原」。现在退出游戏，再启动时会把存档盖回最近一次快照");
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] SL：登记还原出错：" + ex);
        }
    }

    /// <summary>启动时调用：有还原标记就把快照盖回去（此时游戏还没读档）。</summary>
    public static bool ApplyPendingRestoreIfAny()
    {
        try
        {
            string dir = Dir;
            if (dir == null)
            {
                return false;
            }

            string marker = Path.Combine(dir, PendingName);
            if (!File.Exists(marker))
            {
                return false;
            }

            int restored = RestoreLatest();
            File.Delete(marker);
            Log.Info($"[WishRoulette] SL：启动时已把存档还原到快照（{restored} 个文件），点「继续」就是战斗前那一局");
            return restored > 0;
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] SL：启动还原出错：" + ex);
            return false;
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

/// <summary>F5 = 自测（跳过一次抽奖，直接发心愿牌看奖励界面）；F6 = 把心愿状态写进日志；F7 = 开关心愿面板（兜底）；F8 = 手动拍快照；F9 = 登记「下次启动还原」。</summary>
internal sealed class SlHotkeyNode : Node
{
    private bool _f5Down;
    private bool _f6Down;
    private bool _f7Down;
    private bool _f8Down;
    private bool _f9Down;

    public override void _Process(double delta)
    {
        try
        {
            bool f5 = Input.IsKeyPressed(Key.F5);
            if (f5 && !_f5Down)
            {
                WishSelfTest.Run();
            }

            _f5Down = f5;

            bool f6 = Input.IsKeyPressed(Key.F6);
            if (f6 && !_f6Down)
            {
                WishDebugDump.Dump();
            }

            _f6Down = f6;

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
                SaveSnapshot.MarkRestorePending();
            }

            _f9Down = f9;
        }
        catch (Exception ex)
        {
            Log.Error("[WishRoulette] SL 热键出错：" + ex);
        }
    }
}
