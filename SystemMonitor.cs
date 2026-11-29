using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Text.RegularExpressions;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    public sealed class DriveUsage
    {
        public string Name { get; set; }
        public string Label { get; set; }
        public double TotalGb { get; set; }
        public double FreeGb { get; set; }
        public double UsedPercent { get { return TotalGb <= 0 ? 0 : (TotalGb - FreeGb) / TotalGb * 100.0; } }
    }

    public sealed class SystemSnapshot
    {
        public double CpuPercent;
        public double RamPercent;
        public double RamTotalGb, RamUsedGb, RamAvailGb;
        public double CommitUsedGb, CommitLimitGb;
        public double? GpuPercent;
        public double? DiskActivityPercent;
        public double NetDownBytesPerSec, NetUpBytesPerSec;
        public int ProcessCount, ThreadCount, HandleCount;
        public TimeSpan Uptime;
        public List<DriveUsage> Drives = new List<DriveUsage>();
    }

    /// <summary>Echte Systemdaten von Windows (GetSystemTimes, GlobalMemoryStatusEx, GetPerformanceInfo, WMI-Leistungsindikatoren). Nichts davon ist simuliert.</summary>
    public sealed class SystemMonitor
    {
        private ulong _lastIdle, _lastKernel, _lastUser;
        private bool _haveCpu;
        private long _lastRecv, _lastSent;
        private DateTime _lastNet = DateTime.MinValue;
        private double _lastCpu;
        private double? _gpu;
        private double? _disk;
        private readonly object _slowGate = new object();

        public SystemSnapshot Sample(bool includeDrives)
        {
            SystemSnapshot s = new SystemSnapshot();
            s.CpuPercent = SampleCpu();

            NativeMethods.MemoryStatusEx m = new NativeMethods.MemoryStatusEx();
            if (NativeMethods.GlobalMemoryStatusEx(m))
            {
                s.RamTotalGb = m.ullTotalPhys / 1073741824.0;
                s.RamAvailGb = m.ullAvailPhys / 1073741824.0;
                s.RamUsedGb = s.RamTotalGb - s.RamAvailGb;
                s.RamPercent = s.RamTotalGb <= 0 ? 0 : s.RamUsedGb / s.RamTotalGb * 100.0;
            }

            NativeMethods.PerformanceInformation pi = new NativeMethods.PerformanceInformation();
            pi.cb = (uint)System.Runtime.InteropServices.Marshal.SizeOf(typeof(NativeMethods.PerformanceInformation));
            if (NativeMethods.GetPerformanceInfo(out pi, pi.cb))
            {
                s.ProcessCount = (int)pi.ProcessCount; s.ThreadCount = (int)pi.ThreadCount; s.HandleCount = (int)pi.HandleCount;
                double page = (double)(ulong)pi.PageSize;
                s.CommitUsedGb = (double)(ulong)pi.CommitTotal * page / 1073741824.0;
                s.CommitLimitGb = (double)(ulong)pi.CommitLimit * page / 1073741824.0;
            }

            lock (_slowGate) { s.GpuPercent = _gpu; s.DiskActivityPercent = _disk; }
            SampleNetwork(s);
            s.Uptime = TimeSpan.FromMilliseconds(Environment.TickCount64);
            if (includeDrives) s.Drives = Drives();
            return s;
        }

        private double SampleCpu()
        {
            NativeMethods.FileTime idle, kernel, user;
            if (!NativeMethods.GetSystemTimes(out idle, out kernel, out user)) return _lastCpu;
            ulong i = idle.ToUInt64(), k = kernel.ToUInt64(), u = user.ToUInt64();
            double result = _lastCpu;
            if (_haveCpu)
            {
                ulong total = (k - _lastKernel) + (u - _lastUser);
                ulong idl = i - _lastIdle;
                if (total > 0) result = Math.Max(0, Math.Min(100, (total - idl) * 100.0 / total));
            }
            _lastIdle = i; _lastKernel = k; _lastUser = u; _haveCpu = true;
            _lastCpu = result;
            return result;
        }

        private void SampleNetwork(SystemSnapshot s)
        {
            try
            {
                long recv = 0, sent = 0;
                foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (n.OperationalStatus != OperationalStatus.Up) continue;
                    if (n.NetworkInterfaceType == NetworkInterfaceType.Loopback || n.NetworkInterfaceType == NetworkInterfaceType.Tunnel) continue;
                    IPv4InterfaceStatistics st = n.GetIPv4Statistics();
                    recv += st.BytesReceived; sent += st.BytesSent;
                }
                DateTime now = DateTime.UtcNow;
                if (_lastNet != DateTime.MinValue)
                {
                    double sec = (now - _lastNet).TotalSeconds;
                    if (sec > 0.05)
                    {
                        s.NetDownBytesPerSec = Math.Max(0, (recv - _lastRecv) / sec);
                        s.NetUpBytesPerSec = Math.Max(0, (sent - _lastSent) / sec);
                    }
                }
                _lastRecv = recv; _lastSent = sent; _lastNet = now;
            }
            catch (Exception) { }
        }

        public static List<DriveUsage> Drives()
        {
            List<DriveUsage> list = new List<DriveUsage>();
            foreach (DriveInfo d in DriveInfo.GetDrives())
            {
                try
                {
                    if (d.DriveType != DriveType.Fixed || !d.IsReady) continue;
                    list.Add(new DriveUsage { Name = d.Name.TrimEnd('\\'), Label = d.VolumeLabel, TotalGb = d.TotalSize / 1073741824.0, FreeGb = d.AvailableFreeSpace / 1073741824.0 });
                }
                catch (Exception) { }
            }
            return list;
        }

        /// <summary>Langsamere WMI-Zähler (GPU-Auslastung, Datenträgeraktivität). Wird vom Aufrufer im Hintergrund alle paar Sekunden aufgerufen.</summary>
        public void RefreshSlowCounters()
        {
            double? gpu = null, disk = null;
            try
            {
                var rows = Wmi.Query("SELECT Name, UtilizationPercentage FROM Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine");
                if (rows.Count > 0)
                {
                    Dictionary<string, double> perAdapter = new Dictionary<string, double>();
                    foreach (var r in rows)
                    {
                        string name = Wmi.Str(r, "Name");
                        if (name.IndexOf("engtype_3D", StringComparison.OrdinalIgnoreCase) < 0) continue;
                        Match m = Regex.Match(name, "luid_(0x[0-9A-Fa-f]+_0x[0-9A-Fa-f]+)");
                        string key = m.Success ? m.Groups[1].Value : "x";
                        double v = Wmi.Long(r, "UtilizationPercentage");
                        double cur; perAdapter.TryGetValue(key, out cur);
                        perAdapter[key] = cur + v;
                    }
                    gpu = perAdapter.Count == 0 ? 0 : Math.Min(100, perAdapter.Values.Max());
                }
            }
            catch (Exception) { }
            try
            {
                var rows = Wmi.Query("SELECT PercentDiskTime FROM Win32_PerfFormattedData_PerfDisk_PhysicalDisk WHERE Name = '_Total'");
                if (rows.Count > 0) disk = Math.Min(100, Wmi.Long(rows[0], "PercentDiskTime"));
            }
            catch (Exception) { }
            lock (_slowGate) { _gpu = gpu; _disk = disk; }
        }
    }
}
