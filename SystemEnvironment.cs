using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.NetworkInformation;
using System.Security.Principal;
using System.Text.RegularExpressions;

namespace Shoy.Core.Infrastructure
{
    /// <summary>Erkennung der Hardware- und Systemumgebung (PC/Laptop, SSD, RAM, VM, Domäne, Funk-Hardware). Ergebnisse werden zwischengespeichert.</summary>
    public static class SystemEnvironment
    {
        private static bool? _isLaptop;
        private static bool? _isSsd;
        private static bool? _isVm;
        private static bool? _isDomain;
        private static double? _ramGb;
        private static HardwareFlags _hw;

        public sealed class HardwareFlags
        {
            public bool Bluetooth = true;
            public bool WiFi = true;
            public bool Biometric = true;
            public bool Touch = true;
        }

        public static bool IsAdministrator()
        {
            try
            {
                using (WindowsIdentity id = WindowsIdentity.GetCurrent())
                {
                    WindowsPrincipal pr = new WindowsPrincipal(id);
                    return pr.IsInRole(WindowsBuiltInRole.Administrator);
                }
            }
            catch (Exception) { return false; }
        }

        /// <summary>Laptop-Erkennung über das Gehäuse (WMI). Bei Fehlern wird vorsichtshalber "Laptop" angenommen (PC-Tweaks werden dann übersprungen).</summary>
        public static bool IsLaptop
        {
            get
            {
                if (_isLaptop.HasValue) return _isLaptop.Value;
                bool laptop = true;
                try
                {
                    var rows = Wmi.Query("SELECT ChassisTypes FROM Win32_SystemEnclosure");
                    if (rows.Count > 0)
                    {
                        laptop = false;
                        int[] laptopTypes = { 8, 9, 10, 11, 14, 30, 31, 32 };
                        foreach (var row in rows)
                        {
                            object v;
                            if (row.TryGetValue("ChassisTypes", out v) && v is ushort[])
                            {
                                foreach (ushort t in (ushort[])v)
                                {
                                    if (Array.IndexOf(laptopTypes, (int)t) >= 0) laptop = true;
                                }
                            }
                        }
                    }
                }
                catch (Exception) { laptop = true; }
                _isLaptop = laptop;
                return laptop;
            }
        }

        public static double TotalRamGb
        {
            get
            {
                if (_ramGb.HasValue) return _ramGb.Value;
                double gb = 0;
                try
                {
                    NativeMethods.MemoryStatusEx m = new NativeMethods.MemoryStatusEx();
                    if (NativeMethods.GlobalMemoryStatusEx(m)) gb = m.ullTotalPhys / 1073741824.0;
                }
                catch (Exception) { }
                _ramGb = gb;
                return gb;
            }
        }

        public static bool IsDomainJoined
        {
            get
            {
                if (!_isDomain.HasValue) LoadComputerSystem();
                return _isDomain.Value;
            }
        }

        public static bool IsVirtualMachine
        {
            get
            {
                if (!_isVm.HasValue) LoadComputerSystem();
                return _isVm.Value;
            }
        }

        private static void LoadComputerSystem()
        {
            bool domain = false, vm = false;
            try
            {
                var rows = Wmi.Query("SELECT Manufacturer, Model, PartOfDomain FROM Win32_ComputerSystem");
                if (rows.Count > 0)
                {
                    object d;
                    if (rows[0].TryGetValue("PartOfDomain", out d) && d is bool) domain = (bool)d;
                    string text = Wmi.Str(rows[0], "Manufacturer") + " " + Wmi.Str(rows[0], "Model");
                    vm = Regex.IsMatch(text, "Virtual|VMware|KVM|QEMU|Hyper-V", RegexOptions.IgnoreCase);
                }
            }
            catch (Exception) { }
            _isDomain = domain;
            _isVm = vm;
        }

        /// <summary>True, wenn das Laufwerk mit Windows auf einer SSD liegt (WMI Storage-Namespace). Bei Zweifel false.</summary>
        public static bool IsSystemDriveSsd
        {
            get
            {
                if (_isSsd.HasValue) return _isSsd.Value;
                bool ssd = false;
                try
                {
                    string drive = Environment.GetEnvironmentVariable("SystemDrive") ?? "C:";
                    char letter = char.ToUpperInvariant(drive[0]);
                    long diskNumber = -1;
                    foreach (var part in Wmi.Query("SELECT DriveLetter, DiskNumber FROM MSFT_Partition", @"root\Microsoft\Windows\Storage"))
                    {
                        object dl;
                        if (!part.TryGetValue("DriveLetter", out dl) || dl == null) continue;
                        int code;
                        try { code = Convert.ToInt32(dl); } catch (Exception) { continue; }
                        if (code == letter) { diskNumber = Wmi.Long(part, "DiskNumber"); break; }
                    }
                    if (diskNumber >= 0)
                    {
                        foreach (var disk in Wmi.Query("SELECT DeviceId, MediaType FROM MSFT_PhysicalDisk", @"root\Microsoft\Windows\Storage"))
                        {
                            if (Wmi.Str(disk, "DeviceId") == diskNumber.ToString())
                            {
                                ssd = Wmi.Long(disk, "MediaType") == 4;
                            }
                        }
                    }
                }
                catch (Exception) { ssd = false; }
                _isSsd = ssd;
                return ssd;
            }
        }

        public static HardwareFlags Hardware
        {
            get
            {
                if (_hw != null) return _hw;
                HardwareFlags f = new HardwareFlags();
                try
                {
                    f.Bluetooth = Wmi.Query("SELECT PNPDeviceID FROM Win32_PnPEntity WHERE PNPClass = 'Bluetooth'")
                        .Any(r => Regex.IsMatch(Wmi.Str(r, "PNPDeviceID"), @"^(USB|PCI|ACPI)\\", RegexOptions.IgnoreCase));
                    f.WiFi = NetworkInterface.GetAllNetworkInterfaces().Any(n => n.NetworkInterfaceType == NetworkInterfaceType.Wireless80211);
                    f.Biometric = Wmi.Query("SELECT Name FROM Win32_PnPEntity WHERE PNPClass = 'Biometric'").Count > 0;
                    f.Touch = Wmi.Query("SELECT Name FROM Win32_PnPEntity WHERE PNPClass = 'HIDClass'")
                        .Any(r => Regex.IsMatch(Wmi.Str(r, "Name"), "touch screen|Digitizer|Pen", RegexOptions.IgnoreCase));
                }
                catch (Exception) { }
                _hw = f;
                return f;
            }
        }

        /// <summary>Nur für Tests.</summary>
        public static void ResetCache()
        {
            _isLaptop = null; _isSsd = null; _isVm = null; _isDomain = null; _ramGb = null; _hw = null;
        }

        public static string SystemDriveRoot
        {
            get
            {
                string drive = Environment.GetEnvironmentVariable("SystemDrive");
                if (string.IsNullOrEmpty(drive)) drive = "C:";
                return drive.TrimEnd('\\') + "\\";
            }
        }
    }
}
