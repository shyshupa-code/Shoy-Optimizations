using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    /// <summary>Findet Spiele und Launcher (Fortnite, Roblox, FiveM, Discord, Steam/Epic-Bibliotheken).</summary>
    public static class GameLocator
    {
        private static string Env(string n) { return Environment.GetEnvironmentVariable(n) ?? ""; }

        public static List<string> EpicInstallLocations()
        {
            List<string> list = new List<string>();
            try
            {
                string f = Path.Combine(Env("ProgramData"), @"Epic\UnrealEngineLauncher\LauncherInstalled.dat");
                if (!File.Exists(f)) return list;
                using (JsonDocument doc = JsonDocument.Parse(File.ReadAllText(f)))
                {
                    JsonElement arr;
                    if (!doc.RootElement.TryGetProperty("InstallationList", out arr)) return list;
                    foreach (JsonElement e in arr.EnumerateArray())
                    {
                        JsonElement loc, app;
                        string name = e.TryGetProperty("AppName", out app) ? app.GetString() : "";
                        if (e.TryGetProperty("InstallLocation", out loc) && !string.IsNullOrEmpty(loc.GetString()))
                            list.Add((name ?? "") + "|" + loc.GetString());
                    }
                }
            }
            catch (Exception ex) { Log.Warn("Epic-Bibliothek nicht lesbar: " + ex.Message); }
            return list;
        }

        public static string FortniteExe()
        {
            const string exe = "FortniteClient-Win64-Shipping.exe";
            string dir = null;
            foreach (string entry in EpicInstallLocations())
            {
                string[] p = entry.Split(new[] { '|' }, 2);
                if (p[0] == "Fortnite") { dir = p[1]; break; }
            }
            if (dir == null && Directory.Exists(@"C:\Program Files\Epic Games\Fortnite\FortniteGame")) dir = @"C:\Program Files\Epic Games\Fortnite";
            if (dir == null) return null;
            string path = Path.Combine(dir, @"FortniteGame\Binaries\Win64\" + exe);
            return File.Exists(path) ? path : null;
        }

        public static List<string> GameExes()
        {
            List<string> list = new List<string>();
            string la = Env("LOCALAPPDATA");
            try
            {
                string versions = Path.Combine(la, @"Roblox\Versions");
                if (Directory.Exists(versions))
                    foreach (string d in Directory.GetDirectories(versions)) { string e = Path.Combine(d, "RobloxPlayerBeta.exe"); if (File.Exists(e)) list.Add(e); }
                string fm = Path.Combine(la, @"FiveM\FiveM.exe");
                if (File.Exists(fm)) list.Add(fm);
                foreach (string dir in new[] { Path.Combine(la, @"FiveM\FiveM.app"), Path.Combine(la, @"FiveM\FiveM.app\data\cache\subprocess") })
                    if (Directory.Exists(dir)) list.AddRange(Directory.GetFiles(dir, "*GTAProcess*.exe"));
                string discord = Path.Combine(la, "Discord");
                if (Directory.Exists(discord))
                    foreach (string d in Directory.GetDirectories(discord, "app-*")) { string e = Path.Combine(d, "Discord.exe"); if (File.Exists(e)) list.Add(e); }
            }
            catch (Exception ex) { Log.Warn("Spielsuche: " + ex.Message); }
            return list;
        }

        public static List<string> GameFolders()
        {
            List<string> dirs = new List<string>();
            try
            {
                string steam = Reg.GetString(@"HKCU\Software\Valve\Steam", "SteamPath");
                if (!string.IsNullOrEmpty(steam))
                {
                    steam = steam.Replace('/', '\\');
                    List<string> libs = new List<string> { steam };
                    string vdf = Path.Combine(steam, @"steamapps\libraryfolders.vdf");
                    if (File.Exists(vdf))
                        foreach (Match m in Regex.Matches(File.ReadAllText(vdf), "\"path\"\\s+\"([^\"]+)\""))
                            libs.Add(m.Groups[1].Value.Replace("\\\\", "\\"));
                    foreach (string l in libs.Distinct())
                    {
                        string c = Path.Combine(l, @"steamapps\common");
                        if (Directory.Exists(c)) dirs.Add(c);
                    }
                }
            }
            catch (Exception) { }
            foreach (string e in EpicInstallLocations())
            {
                string loc = e.Split(new[] { '|' }, 2)[1];
                if (Directory.Exists(loc)) dirs.Add(loc);
            }
            foreach (string p in new[] { Path.Combine(Env("LOCALAPPDATA"), "FiveM"), Path.Combine(Env("LOCALAPPDATA"), "Roblox") })
                if (Directory.Exists(p)) dirs.Add(p);
            return dirs.Distinct().ToList();
        }
    }
}
