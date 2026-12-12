using System;
using System.IO;
using System.Linq;
using MegaCrit.Sts2.Core.Logging;

namespace MultiplayerSl;

/// <summary>存档目录定位：steam/&lt;id&gt;/{modded|vanilla}/profileN/saves，取最近写过的那个。</summary>
internal static class SavePaths
{
    private static string _dir;

    public static string SavesDir
    {
        get
        {
            if (_dir != null)
            {
                return _dir.Length == 0 ? null : _dir;
            }

            _dir = Find() ?? string.Empty;
            Log.Info($"[MultiplayerSl] 存档目录：{(_dir.Length == 0 ? "没找到" : _dir)}");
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

            var candidates = new System.Collections.Generic.List<string>();
            foreach (string idDir in Directory.GetDirectories(root))
            {
                foreach (string branch in Directory.GetDirectories(idDir))
                {
                    foreach (string profile in Directory.GetDirectories(branch, "profile*"))
                    {
                        string saves = Path.Combine(profile, "saves");
                        if (Directory.Exists(saves))
                        {
                            candidates.Add(saves);
                        }
                    }
                }
            }

            return candidates.OrderByDescending(Directory.GetLastWriteTimeUtc).FirstOrDefault();
        }
        catch (Exception ex)
        {
            Log.Error("[MultiplayerSl] 找存档目录出错：" + ex);
            return null;
        }
    }
}
