using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    public enum ProtectionLevel { None, Caution, Critical }

    public sealed class ProtectionInfo
    {
        public ProtectionLevel Level;
        public string Reason = "";
    }

    /// <summary>Schutz vor dem versehentlichen Beenden kritischer Windows-Prozesse.</summary>
    public static class ProcessProtection
    {
        private static readonly string[] Critical =
        {
            "system", "idle", "system idle process", "registry", "memory compression", "memcompression", "secure system", "smss", "csrss", "wininit", "winlogon",
            "services", "lsass", "lsm", "svchost", "dwm", "fontdrvhost", "msmpeng", "nissrv", "securityhealthservice", "wudfhost", "sgrmbroker",
            "easyanticheat*", "beservice*", "vgc", "vgtray", "faceit*", "shoy"
        };

        private static readonly string[] Caution =
        {
            "explorer", "audiodg", "sihost", "ctfmon", "taskhostw", "runtimebroker", "shellexperiencehost", "startmenuexperiencehost", "searchhost",
            "searchindexer", "spoolsv", "conhost", "dllhost", "textinputhost", "applicationframehost", "lockapp", "logonui", "taskmgr", "securityhealthsystray"
        };

        public static ProtectionInfo Evaluate(string name, int pid)
        {
            string n = (name ?? "").ToLowerInvariant();
            if (n.EndsWith(".exe")) n = n.Substring(0, n.Length - 4);
            if (pid <= 4) return new ProtectionInfo { Level = ProtectionLevel.Critical, Reason = "Kernel-Prozess von Windows" };
            if (pid == Environment.ProcessId) return new ProtectionInfo { Level = ProtectionLevel.Critical, Reason = "Das ist shoy selbst" };
            foreach (string c in Critical)
                if (Wildcard.IsMatch(n, c))
                    return new ProtectionInfo { Level = ProtectionLevel.Critical, Reason = n == "svchost" ? "Dienst-Host. Beenden kann Windows abstürzen lassen – verwalte stattdessen den Dienst auf der Seite „Dienste“." : "Kritischer Windows- bzw. Sicherheitsprozess" };
            foreach (string c in Caution)
                if (n == c)
                    return new ProtectionInfo { Level = ProtectionLevel.Caution, Reason = "Windows-Komponente. Beenden kann Bedienelemente kurzzeitig ausfallen lassen." };
            return new ProtectionInfo { Level = ProtectionLevel.None };
        }
    }

    public sealed class ProcessSample
    {
        public int Pid;
        public string Name;
        public double Cpu;
        public long WorkingSet;
        public long PrivateBytes;
        public int Threads;
        public int Handles;
        public double IoReadBps;
        public double IoWriteBps;
        public string Path;
        public ProtectionLevel Protection;
        public string ProtectionReason;
    }

    public sealed class ProcessDetails
    {
        public string Name, Path, CommandLine, Company, Description, Version, StartTime, Priority, ParentPid;
        public string Protection;
    }

    /// <summary>Liest laufende Prozesse samt CPU-, RAM- und Datenträgerwerten und beendet Prozesse (mit Schutzliste).</summary>
    public sealed class ProcessService
    {
        private sealed class Prev { public TimeSpan Cpu; public ulong Read, Write; public DateTime Stamp; }

        private readonly Dictionary<int, Prev> _prev = new Dictionary<int, Prev>();
        private readonly Dictionary<int, string> _paths = new Dictionary<int, string>();
        private readonly int _cores = Math.Max(1, Environment.ProcessorCount);

        public List<ProcessSample> Sample()
        {
            List<ProcessSample> list = new List<ProcessSample>();
            DateTime now = DateTime.UtcNow;
            HashSet<int> alive = new HashSet<int>();
            Process[] all;
            try { all = Process.GetProcesses(); }
            catch (Exception ex) { Log.Error("Prozessliste", ex); return list; }

            foreach (Process p in all)
            {
                try
                {
                    int pid = p.Id;
                    alive.Add(pid);
                    ProcessSample s = new ProcessSample { Pid = pid, Name = pid == 0 ? "System Idle Process" : p.ProcessName };
                    try { s.WorkingSet = p.WorkingSet64; } catch (Exception) { }
                    try { s.PrivateBytes = p.PrivateMemorySize64; } catch (Exception) { }
                    try { s.Handles = p.HandleCount; } catch (Exception) { }
                    try { s.Threads = p.Threads.Count; } catch (Exception) { }

                    TimeSpan cpuTime = TimeSpan.Zero; bool haveCpu = false;
                    try { cpuTime = p.TotalProcessorTime; haveCpu = true; } catch (Exception) { }

                    ulong rd = 0, wr = 0; bool haveIo = false;
                    IntPtr h = IntPtr.Zero;
                    if (pid > 4)
                    {
                        try
                        {
                            h = NativeMethods.OpenProcess(0x1000, false, pid);
                            if (h != IntPtr.Zero)
                            {
                                NativeMethods.IoCounters io;
                                if (NativeMethods.GetProcessIoCounters(h, out io)) { rd = io.ReadTransferCount; wr = io.WriteTransferCount; haveIo = true; }
                                if (!_paths.ContainsKey(pid))
                                {
                                    StringBuilder sb = new StringBuilder(1024);
                                    int size = sb.Capacity;
                                    _paths[pid] = NativeMethods.QueryFullProcessImageName(h, 0, sb, ref size) ? sb.ToString() : "";
                                }
                            }
                        }
                        finally { if (h != IntPtr.Zero) NativeMethods.CloseHandle(h); }
                    }
                    string path; s.Path = _paths.TryGetValue(pid, out path) ? path : "";

                    Prev prev;
                    if (_prev.TryGetValue(pid, out prev))
                    {
                        double secs = (now - prev.Stamp).TotalSeconds;
                        if (secs > 0.05)
                        {
                            if (haveCpu && cpuTime >= prev.Cpu) s.Cpu = Math.Min(100, (cpuTime - prev.Cpu).TotalSeconds / secs / _cores * 100.0);
                            if (haveIo)
                            {
                                if (rd >= prev.Read) s.IoReadBps = (rd - prev.Read) / secs;
                                if (wr >= prev.Write) s.IoWriteBps = (wr - prev.Write) / secs;
                            }
                        }
                    }
                    _prev[pid] = new Prev { Cpu = cpuTime, Read = rd, Write = wr, Stamp = now };

                    ProtectionInfo pr = ProcessProtection.Evaluate(s.Name, pid);
                    s.Protection = pr.Level; s.ProtectionReason = pr.Reason;
                    list.Add(s);
                }
                catch (Exception) { }
                finally { p.Dispose(); }
            }

            foreach (int dead in _prev.Keys.Where(k => !alive.Contains(k)).ToList()) { _prev.Remove(dead); _paths.Remove(dead); }
            return list;
        }

        public static bool Kill(int pid, bool entireTree, out string message)
        {
            message = "";
            string name = "";
            try { using (Process p0 = Process.GetProcessById(pid)) { name = p0.ProcessName; } }
            catch (Exception) { message = "Der Prozess läuft nicht mehr."; return false; }
            ProtectionInfo pi = ProcessProtection.Evaluate(name, pid);
            if (pi.Level == ProtectionLevel.Critical) { message = "Geschützt: " + pi.Reason; Log.Warn("Beenden verweigert: " + name + " (" + pid + ")"); return false; }
            try
            {
                using (Process p = Process.GetProcessById(pid))
                {
                    p.Kill(entireTree);
                    p.WaitForExit(3000);
                }
                Log.Info("Prozess beendet: " + name + " (PID " + pid + ")" + (entireTree ? " samt Prozessbaum" : ""));
                message = name + " wurde beendet.";
                return true;
            }
            catch (Exception ex)
            {
                message = "Konnte nicht beendet werden: " + ex.Message;
                Log.Warn("Beenden fehlgeschlagen: " + name + " (" + pid + ") " + ex.Message);
                return false;
            }
        }

        public static bool SetPriority(int pid, ProcessPriorityClass priority, out string message)
        {
            message = "";
            try
            {
                using (Process p = Process.GetProcessById(pid)) { p.PriorityClass = priority; }
                message = "Priorität gesetzt: " + priority;
                Log.Info("Priorität PID " + pid + " → " + priority);
                return true;
            }
            catch (Exception ex) { message = "Priorität nicht änderbar: " + ex.Message; return false; }
        }

        public static ProcessDetails GetDetails(int pid)
        {
            ProcessDetails d = new ProcessDetails();
            try
            {
                using (Process p = Process.GetProcessById(pid))
                {
                    d.Name = p.ProcessName;
                    try { d.StartTime = p.StartTime.ToString("dd.MM.yyyy HH:mm:ss"); } catch (Exception) { d.StartTime = "–"; }
                    try { d.Priority = p.PriorityClass.ToString(); } catch (Exception) { d.Priority = "–"; }
                }
                var rows = Wmi.Query("SELECT ExecutablePath, CommandLine, ParentProcessId FROM Win32_Process WHERE ProcessId = " + pid);
                if (rows.Count > 0)
                {
                    d.Path = Wmi.Str(rows[0], "ExecutablePath");
                    d.CommandLine = Wmi.Str(rows[0], "CommandLine");
                    d.ParentPid = Wmi.Str(rows[0], "ParentProcessId");
                }
                if (!string.IsNullOrEmpty(d.Path) && File.Exists(d.Path))
                {
                    FileVersionInfo v = FileVersionInfo.GetVersionInfo(d.Path);
                    d.Company = v.CompanyName; d.Description = v.FileDescription; d.Version = v.FileVersion;
                }
                ProtectionInfo pi = ProcessProtection.Evaluate(d.Name, pid);
                d.Protection = pi.Level == ProtectionLevel.None ? "Kein Schutz – kann beendet werden" : (pi.Level == ProtectionLevel.Caution ? "Vorsicht: " + pi.Reason : "Geschützt: " + pi.Reason);
            }
            catch (Exception ex) { d.Name = d.Name ?? "?"; d.Protection = "Details nicht lesbar: " + ex.Message; }
            return d;
        }
    }
}
