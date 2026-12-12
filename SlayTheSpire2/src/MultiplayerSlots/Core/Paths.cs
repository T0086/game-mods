using System;
using System.IO;
using MegaCrit.Sts2.Core.Logging;

namespace MultiplayerSlots;

/// <summary>复用 MultiplayerSl 那套目录定位（steam/&lt;id&gt;/{modded|vanilla}/profileN/saves）。</summary>
internal static class Paths
{
    private static string _dir;

    public static string SavesDir
    {
        get
        {
            if (_dir == null)
            {
                _dir = Find() ?? string.Empty;
                Log.Info($"[MultiplayerSlots] 存档目录：{(_dir.Length == 0 ? "没找到" : _dir)}");
            }

            return _dir.Length == 0 ? null : _dir;
        }
    }

    private static string Find()
    {
        try
        {
            string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            string root = Path.Combine(appData, "SlayTheSpire2", "steam");
            if (!Directory.Exists(root))
            {
                return null;
            }

            string best = null;
            DateTime bestTime = DateTime.MinValue;
            foreach (string idDir in Directory.GetDirectories(root))
            {
                foreach (string branch in Directory.GetDirectories(idDir))
                {
                    foreach (string profile in Directory.GetDirectories(branch, "profile*"))
                    {
                        string saves = Path.Combine(profile, "saves");
                        if (!Directory.Exists(saves))
                        {
                            continue;
                        }

                        DateTime t = Directory.GetLastWriteTimeUtc(saves);
                        if (t > bestTime)
                        {
                            bestTime = t;
                            best = saves;
                        }
                    }
                }
            }

            return best;
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSlots] 找存档目录出错：" + ex.Message);
            return null;
        }
    }
}
