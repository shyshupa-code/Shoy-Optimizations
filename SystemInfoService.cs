using System;
using System.Collections.Generic;
using System.Linq;
using System.Net.NetworkInformation;
using System.Text.RegularExpressions;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Services
{
    public sealed class InfoItem
    {
        public string Label { get; set; }
        public string Value { get; set; }
        public InfoItem(string label, string value) { Label = label; Value = string.IsNullOrWhiteSpace(value) ? "–" : value; }
    }

    public sealed class InfoSection
    {
        public string Title { get; set; }
        public string Icon { get; set; }
        public List<InfoItem> Items { get; private set; }
        public InfoSection(string title, string icon) { Title = title; Icon = icon; Items = new List<InfoItem>(); }
    }

    public sealed class StaticSystemInfo
    {
        public string CpuName = "–";
        public string GpuName = "–";
        public string OsName = "–";
        public string OsVersion = "–";
        public string ComputerName = Environment.MachineName;
        public int Cores, LogicalProcessors;
    }

    /// <summary>Liest Hardware- und Systeminformationen über WMI und .NET.</summary>
    public static class SystemInfoService
    {
        public static StaticSystemInfo GetSummary()
        {
            StaticSystemInfo i = new StaticSystemInfo();
            try
            {
                var cpu = Wmi.Query("SELECT Name, NumberOfCores, NumberOfLogicalProcessors FROM Win32_Processor");
                if (cpu.Count > 0)
                {
                    i.CpuName = Regex.Replace(Wmi.Str(cpu[0], "Name"), "\\s+", " ").Trim();
                    i.Cores = (int)cpu.Sum(c => Wmi.Long(c, "NumberOfCores"));
                    i.LogicalProcessors = (int)cpu.Sum(c => Wmi.Long(c, "NumberOfLogicalProcessors"));
                }
                var gpus = Wmi.Query("SELECT Name FROM Win32_VideoController").Select(g => Wmi.Str(g, "Name")).Where(n => n.Length > 0).ToList();
                if (gpus.Count > 0) i.GpuName = string.Join(" / ", gpus);
                var os = Wmi.Query("SELECT Caption, Version, BuildNumber FROM Win32_OperatingSystem");
                if (os.Count > 0)
                {
                    i.OsName = Wmi.Str(os[0], "Caption").Replace("Microsoft ", "");
                    i.OsVersion = Wmi.Str(os[0], "Version");
                    string display = Reg.GetString(@"HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion", "DisplayVersion");
                    if (!string.IsNullOrEmpty(display)) i.OsVersion = display + " (Build " + Wmi.Str(os[0], "BuildNumber") + ")";
                }
            }
            catch (Exception ex) { Log.Warn("Systemübersicht: " + ex.Message); }
            return i;
        }

        public static List<InfoSection> GetAll()
        {
            List<InfoSection> sections = new List<InfoSection>();

            InfoSection os = new InfoSection("Betriebssystem", "\uE770");
            var o = Wmi.Query("SELECT Caption, Version, BuildNumber, OSArchitecture, InstallDate, LastBootUpTime, RegisteredUser FROM Win32_OperatingSystem");
            if (o.Count > 0)
            {
                os.Items.Add(new InfoItem("Edition", Wmi.Str(o[0], "Caption")));
                os.Items.Add(new InfoItem("Version", Wmi.Str(o[0], "Version") + " (Build " + Wmi.Str(o[0], "BuildNumber") + ")"));
                os.Items.Add(new InfoItem("Architektur", Wmi.Str(o[0], "OSArchitecture")));
            }
            os.Items.Add(new InfoItem("Computername", Environment.MachineName));
            os.Items.Add(new InfoItem("Benutzer", Environment.UserName));
            os.Items.Add(new InfoItem("Gerätetyp", SystemEnvironment.IsLaptop ? "Laptop / Tablet" : "Desktop-PC"));
            os.Items.Add(new InfoItem("Virtuelle Maschine", SystemEnvironment.IsVirtualMachine ? "Ja" : "Nein"));
            os.Items.Add(new InfoItem("Administratorrechte", SystemEnvironment.IsAdministrator() ? "Ja" : "Nein"));
            sections.Add(os);

            InfoSection cpu = new InfoSection("Prozessor", "\uE950");
            foreach (var c in Wmi.Query("SELECT Name, NumberOfCores, NumberOfLogicalProcessors, MaxClockSpeed, L2CacheSize, L3CacheSize, SocketDesignation FROM Win32_Processor"))
            {
                cpu.Items.Add(new InfoItem("Modell", Regex.Replace(Wmi.Str(c, "Name"), "\\s+", " ").Trim()));
                cpu.Items.Add(new InfoItem("Kerne / Threads", Wmi.Str(c, "NumberOfCores") + " / " + Wmi.Str(c, "NumberOfLogicalProcessors")));
                cpu.Items.Add(new InfoItem("Maximaler Takt", Wmi.Long(c, "MaxClockSpeed") + " MHz"));
                cpu.Items.Add(new InfoItem("Cache L2 / L3", Wmi.Long(c, "L2CacheSize") + " KB / " + Wmi.Long(c, "L3CacheSize") + " KB"));
                cpu.Items.Add(new InfoItem("Sockel", Wmi.Str(c, "SocketDesignation")));
            }
            sections.Add(cpu);

            InfoSection gpu = new InfoSection("Grafik", "\uE7F4");
            foreach (var g in Wmi.Query("SELECT Name, DriverVersion, CurrentRefreshRate, CurrentHorizontalResolution, CurrentVerticalResolution, AdapterRAM FROM Win32_VideoController"))
            {
                gpu.Items.Add(new InfoItem("Grafikkarte", Wmi.Str(g, "Name")));
                gpu.Items.Add(new InfoItem("Treiberversion", Wmi.Str(g, "DriverVersion")));
                long w = Wmi.Long(g, "CurrentHorizontalResolution"), h = Wmi.Long(g, "CurrentVerticalResolution");
                if (w > 0) gpu.Items.Add(new InfoItem("Auflösung / Bildrate", w + " × " + h + " @ " + Wmi.Long(g, "CurrentRefreshRate") + " Hz"));
                long vram = Wmi.Long(g, "AdapterRAM");
                if (vram > 0) gpu.Items.Add(new InfoItem("VRAM (WMI, max. 4 GB sichtbar)", CleanupService.FormatBytes(vram)));
            }
            string smi = NvidiaSmi.FindExe();
            if (smi != null)
            {
                RunResult r = ProcessRunner.Run(smi, "--query-gpu=name,clocks.current.graphics,clocks.max.graphics,power.draw,power.limit,temperature.gpu,utilization.gpu,memory.total --format=csv,noheader", 8000);
                if (r.Ok)
                {
                    string[] f = r.Output.Trim().Split(',').Select(x => x.Trim()).ToArray();
                    if (f.Length >= 8)
                    {
                        gpu.Items.Add(new InfoItem("NVIDIA Takt (aktuell / max)", f[1] + " / " + f[2]));
                        gpu.Items.Add(new InfoItem("NVIDIA Leistung (Aufnahme / Limit)", f[3] + " / " + f[4]));
                        gpu.Items.Add(new InfoItem("NVIDIA Temperatur / Last", f[5] + " °C / " + f[6]));
                        gpu.Items.Add(new InfoItem("NVIDIA VRAM", f[7]));
                    }
                }
            }
            sections.Add(gpu);

            InfoSection ram = new InfoSection("Arbeitsspeicher", "\uE964");
            ram.Items.Add(new InfoItem("Gesamt", SystemEnvironment.TotalRamGb.ToString("0.0") + " GB"));
            foreach (var m in Wmi.Query("SELECT Capacity, Speed, ConfiguredClockSpeed, Manufacturer, PartNumber, DeviceLocator FROM Win32_PhysicalMemory"))
            {
                long speed = Wmi.Long(m, "ConfiguredClockSpeed"); if (speed == 0) speed = Wmi.Long(m, "Speed");
                ram.Items.Add(new InfoItem(Wmi.Str(m, "DeviceLocator"), (Wmi.Long(m, "Capacity") / 1073741824) + " GB, " + speed + " MHz, " + Wmi.Str(m, "Manufacturer").Trim() + " " + Wmi.Str(m, "PartNumber").Trim()));
            }
            sections.Add(ram);

            InfoSection board = new InfoSection("Mainboard & BIOS", "\uE950");
            foreach (var b in Wmi.Query("SELECT Manufacturer, Product FROM Win32_BaseBoard")) board.Items.Add(new InfoItem("Mainboard", Wmi.Str(b, "Manufacturer") + " " + Wmi.Str(b, "Product")));
            foreach (var b in Wmi.Query("SELECT Manufacturer, SMBIOSBIOSVersion, ReleaseDate FROM Win32_BIOS"))
            {
                board.Items.Add(new InfoItem("BIOS", Wmi.Str(b, "Manufacturer") + " " + Wmi.Str(b, "SMBIOSBIOSVersion")));
            }
            sections.Add(board);

            InfoSection disks = new InfoSection("Datenträger", "\uEDA2");
            foreach (var d in Wmi.Query("SELECT Model, Size, MediaType, InterfaceType FROM Win32_DiskDrive"))
                disks.Items.Add(new InfoItem(Wmi.Str(d, "Model"), CleanupService.FormatBytes(Wmi.Long(d, "Size")) + ", " + Wmi.Str(d, "InterfaceType")));
            foreach (DriveUsage d in SystemMonitor.Drives())
                disks.Items.Add(new InfoItem("Laufwerk " + d.Name, d.FreeGb.ToString("0.0") + " GB frei von " + d.TotalGb.ToString("0.0") + " GB (" + d.UsedPercent.ToString("0") + " % belegt)"));
            disks.Items.Add(new InfoItem("Systemlaufwerk ist SSD", SystemEnvironment.IsSystemDriveSsd ? "Ja" : "Nein / nicht erkennbar"));
            sections.Add(disks);

            InfoSection net = new InfoSection("Netzwerk", "\uE839");
            try
            {
                foreach (NetworkInterface n in NetworkInterface.GetAllNetworkInterfaces())
                {
                    if (n.NetworkInterfaceType == NetworkInterfaceType.Loopback || n.NetworkInterfaceType == NetworkInterfaceType.Tunnel) continue;
                    string ip = "";
                    foreach (UnicastIPAddressInformation u in n.GetIPProperties().UnicastAddresses)
                        if (u.Address.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork) { ip = u.Address.ToString(); break; }
                    string speed = n.Speed > 0 ? (n.Speed / 1000000) + " Mbit/s" : "";
                    net.Items.Add(new InfoItem(n.Name, n.OperationalStatus + (ip.Length > 0 ? ", " + ip : "") + (speed.Length > 0 ? ", " + speed : "") + " (" + n.NetworkInterfaceType + ")"));
                }
            }
            catch (Exception) { }
            sections.Add(net);

            InfoSection input = new InfoSection("Eingabegeräte", "\uE765");
            foreach (var k in Wmi.Query("SELECT Name FROM Win32_Keyboard")) input.Items.Add(new InfoItem("Tastatur", Wmi.Str(k, "Name")));
            foreach (var m in Wmi.Query("SELECT Name FROM Win32_PointingDevice")) input.Items.Add(new InfoItem("Maus / Zeigegerät", Wmi.Str(m, "Name")));
            sections.Add(input);

            return sections.Where(s => s.Items.Count > 0).ToList();
        }

        public static string ExportText(List<InfoSection> sections)
        {
            System.Text.StringBuilder sb = new System.Text.StringBuilder();
            sb.AppendLine("shoy – Systeminformationen   " + DateTime.Now.ToString("yyyy-MM-dd HH:mm"));
            foreach (InfoSection s in sections)
            {
                sb.AppendLine(); sb.AppendLine("== " + s.Title + " ==");
                foreach (InfoItem i in s.Items) sb.AppendLine(i.Label + ": " + i.Value);
            }
            return sb.ToString();
        }
    }
}
