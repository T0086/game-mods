using System;
using System.IO;
using System.Threading.Tasks;
using Godot;
using MegaCrit.Sts2.Core.Logging;
using MegaCrit.Sts2.Core.Runs;
using MegaCrit.Sts2.Core.Saves;

namespace MultiplayerSl;

/// <summary>
/// 「回到刚进当前节点」用的房间入口快照。
///
/// 做法：
///   进房间（RunManager.RoomEntered）→ 让游戏写一次档 → 把存档复制进 room-snap\
///   按 SL → 读 room-snap 的存档 → RunState.FromSerializable → RunManager.State 换掉
///          → CombatStateSynchronizer.StartSync() 把战斗状态推给所有人
///
/// 只回退一个房间，所以需要重对齐的东西很少：地图、幕、事件都不会变。
/// 不碰 SetUpSavedMultiplayer / lobby —— 那条会把存档写成损坏。
/// </summary>
internal static class RoomSnap
{
    private const string DirName = "multiplayersl-room";
    private const string RoomFile = "room_enter.save";

    private static bool _busy;

    public static string Dir
    {
        get
        {
            string saves = SavePaths.SavesDir;
            return saves == null ? null : Path.Combine(saves, DirName);
        }
    }


    private static RunState GetState(RunManager run)
    {
        try
        {
            System.Reflection.PropertyInfo p = typeof(RunManager).GetProperty("State",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic);
            return p?.GetValue(run) as RunState;
        }
        catch (Exception)
        {
            return null;
        }
    }

    private static void SetState(RunManager run, RunState state)
    {
        System.Reflection.PropertyInfo p = typeof(RunManager).GetProperty("State",
            System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic);
        p?.SetValue(run, state);
    }

    private static bool GetShouldSave(RunManager run)
    {
        try
        {
            System.Reflection.PropertyInfo p = typeof(RunManager).GetProperty("ShouldSave",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic);
            object v = p?.GetValue(run);
            return v is bool b && b;
        }
        catch (Exception)
        {
            return true;
        }
    }

    private static void SetShouldSave(RunManager run, bool value)
    {
        try
        {
            System.Reflection.PropertyInfo p = typeof(RunManager).GetProperty("ShouldSave",
                System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic);
            p?.SetValue(run, value);
        }
        catch (Exception)
        {
        }
    }

    /// <summary>进房间时调用：写档并留一份「刚进来」的副本。</summary>
    public static async Task CaptureOnRoomEnter()
    {
        try
        {
            string dir = Dir;
            if (dir == null)
            {
                return;
            }

            RunManager run = RunManager.Instance;
            if (run == null || !run.IsInProgress)
            {
                return;
            }

            Directory.CreateDirectory(dir);
            // 让游戏把这一刻写进存档
            await SaveManager.Instance.SaveRun(null);

            int copied = 0;
            foreach (string name in new[] { "current_run_mp.save", "current_run.save" })
            {
                string src = Path.Combine(SavePaths.SavesDir, name);
                if (!File.Exists(src))
                {
                    continue;
                }

                File.Copy(src, Path.Combine(dir, name), true);
                copied++;
            }

            // 记一层浅信息，便于日志判断
            File.WriteAllLines(Path.Combine(dir, "room.txt"), new[]
            {
                "floor=" + GetState(run)?.TotalFloor,
                "act=" + GetState(run)?.CurrentActIndex,
                "room=" + GetState(run)?.CurrentRoom?.GetType().Name,
                "at=" + DateTime.Now.ToString("O"),
            });

            Log.Info($"[MultiplayerSl] 房间入口快照已存（{copied} 个文件，层 {GetState(run)?.TotalFloor}）");
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 房间入口快照出错：" + ex);
        }
    }

    /// <summary>按 SL：回到刚进这个房间的那一刻。</summary>
    public static async Task<bool> RestoreRun()
    {
        if (_busy)
        {
            Log.Info("[MultiplayerSl] 房间回滚已在跑，忽略");
            return false;
        }

        _busy = true;
        bool oldShouldSave = true;
        RunManager run = null;
        try
        {
            string dir = Dir;
            if (dir == null)
            {
                return false;
            }

            string snap = Path.Combine(dir, "current_run_mp.save");
            if (!File.Exists(snap))
            {
                snap = Path.Combine(dir, "current_run.save");
            }

            if (!File.Exists(snap))
            {
                Log.Info("[MultiplayerSl] 还没有房间入口快照");
                return false;
            }

            run = RunManager.Instance;
            if (run == null || !run.IsInProgress)
            {
                Log.Info("[MultiplayerSl] 没有进行中的局");
                return false;
            }

            // 回滚期间别写档，避免把半新半旧的状态落盘
            oldShouldSave = GetShouldSave(run);
            SetShouldSave(run, false);

            // 先把快照复制回正式位置，再从正式位置读
            File.Copy(snap, Path.Combine(SavePaths.SavesDir, "current_run_mp.save"), true);
            ReadSaveResult<SerializableRun> result = SaveManager.Instance.LoadRunSave();
            if (!result.Success || result.SaveData == null)
            {
                Log.Error($"[MultiplayerSl] 读房间快照失败：{result.Status}");
                return false;
            }

            RunState restored = RunState.FromSerializable(result.SaveData);
            Log.Info($"[MultiplayerSl] 房间快照已读入（层 {restored.TotalFloor}，幕 {restored.CurrentActIndex}）");

            RunState old = GetState(run);
            SetState(run, restored);
            Log.Info("[MultiplayerSl] RunManager.State 已替换");

            // 战斗内状态推给所有人
            try
            {
                run.CombatStateSynchronizer?.StartSync();
                Log.Info("[MultiplayerSl] CombatStateSynchronizer.StartSync 已调");
            }
            catch (Exception ex)
            {
                Log.Error("[MultiplayerSl] StartSync 失败：" + ex.Message);
            }

            Log.Info($"[MultiplayerSl] 房间回滚完成（旧层 {old?.TotalFloor} → 新层 {restored.TotalFloor}）");
            return true;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 房间回滚失败：" + ex);
            return false;
        }
        finally
        {
            if (run != null)
            {
                try
                {
                    SetShouldSave(run, oldShouldSave);
                }
                catch (Exception)
                {
                }
            }

            _busy = false;
        }
    }
}
