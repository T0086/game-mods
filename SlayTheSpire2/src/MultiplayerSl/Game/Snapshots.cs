using System;
using System.IO;
using System.Linq;
using MegaCrit.Sts2.Core.Logging;

namespace MultiplayerSl;

/// <summary>
/// 多人局内 SL 的存档层：
///   - 每次自动存档写完，把当前存档复制一份到 saves\multiplayersl-snap\
///   - 暂停菜单按钮登记「下次启动还原」，启动时（读档前）把快照盖回去
/// </summary>
internal static class Snapshots
{
    private static readonly string[] RunFiles = { "current_run.save", "current_run_mp.save" };
    private const string PendingName = "restore.pending";

    public static string Dir
    {
        get
        {
            string saves = SavePaths.SavesDir;
            return saves == null ? null : Path.Combine(saves, "multiplayersl-snap");
        }
    }

    public static int Take(string reason)
    {
        try
        {
            string saves = SavePaths.SavesDir;
            string dir = Dir;
            if (saves == null || dir == null)
            {
                return 0;
            }

            // 已经登记了还原时，这次存档写完就立刻拿快照盖回去——
            // 「保存并退出」会写出新存档，不盖回去的话回档等于回到按下按钮那一刻。
            string pending = Path.Combine(dir, PendingName);
            if (File.Exists(pending))
            {
                RestoreLatest("按下快速SL后");
                try
                {
                    File.Delete(pending);
                }
                catch (Exception ex)
                {
                    Log.Error("[MultiplayerSl] 删标记失败：" + ex.Message);
                }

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

            if (copied > 0)
            {
                Log.Info($"[MultiplayerSl] 快照（{reason}，{copied} 个文件）");
            }

            return copied;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 拍快照出错：" + ex);
            return 0;
        }
    }

    public static int RestoreLatest(string reason = "手动")
    {
        try
        {
            string saves = SavePaths.SavesDir;
            string dir = Dir;
            if (saves == null || dir == null || !Directory.Exists(dir))
            {
                Log.Info("[MultiplayerSl] 还没有快照可还原");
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

            Log.Info($"[MultiplayerSl] 已还原 {restored} 个存档文件（{reason}）");
            return restored;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 还原出错：" + ex);
            return 0;
        }
    }

    /// <summary>登记：下次启动、读档之前还原到最近一次快照。</summary>
    public static void MarkPendingRestore()
    {
        try
        {
            string dir = Dir;
            if (dir == null || !Directory.Exists(dir))
            {
                Log.Info("[MultiplayerSl] 还没有快照，不能登记还原");
                return;
            }

            bool any = RunFiles.Any(n => File.Exists(Path.Combine(dir, n + ".snap")));
            if (!any)
            {
                Log.Info("[MultiplayerSl] 快照目录是空的，不能登记还原");
                return;
            }

            File.WriteAllText(Path.Combine(dir, PendingName), DateTime.Now.ToString("O"));
            Log.Info("[MultiplayerSl] 已登记「下次启动还原」：退出游戏，再启动时会把存档盖回最近一次快照");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 登记还原出错：" + ex);
        }
    }

    /// <summary>启动时调用（早于游戏读档）：有标记就覆盖。</summary>
    public static void ApplyPendingRestore()
    {
        try
        {
            string dir = Dir;
            if (dir == null)
            {
                return;
            }

            string marker = Path.Combine(dir, PendingName);
            if (!File.Exists(marker))
            {
                return;
            }

            RestoreLatest("启动时");
            File.Delete(marker);
            Log.Info("[MultiplayerSl] 启动时已把存档还原到快照，点「继续」就是那一刻");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 启动还原出错：" + ex);
        }
    }
}
