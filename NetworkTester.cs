using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Threading;

namespace Shoy.Core.Services
{
    public sealed class NetworkTestResult
    {
        public string Target;
        public int Sent, Received;
        public double AvgMs, MinMs, MaxMs, JitterMs;
        public double LossPercent { get { return Sent == 0 ? 0 : (Sent - Received) * 100.0 / Sent; } }
        public double? DnsMs;
        public string Verdict;
    }

    /// <summary>Echte Netzwerkmessung: Ping-Serie (Latenz, Jitter, Verlust) und DNS-Auflösungszeit.</summary>
    public static class NetworkTester
    {
        public static NetworkTestResult Run(string host, int count, CancellationToken ct)
        {
            NetworkTestResult r = new NetworkTestResult { Target = host };
            List<double> times = new List<double>();
            try
            {
                IPAddress ip;
                if (!IPAddress.TryParse(host, out ip))
                {
                    Stopwatch sw = Stopwatch.StartNew();
                    IPAddress[] addrs = Dns.GetHostAddresses(host);
                    sw.Stop();
                    r.DnsMs = sw.Elapsed.TotalMilliseconds;
                    ip = addrs.FirstOrDefault(a => a.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork) ?? addrs.First();
                }
                using (Ping ping = new Ping())
                {
                    for (int i = 0; i < count; i++)
                    {
                        if (ct.IsCancellationRequested) break;
                        r.Sent++;
                        try
                        {
                            PingReply reply = ping.Send(ip, 2000);
                            if (reply.Status == IPStatus.Success) { r.Received++; times.Add(reply.RoundtripTime); }
                        }
                        catch (Exception) { }
                        Thread.Sleep(150);
                    }
                }
                if (times.Count > 0)
                {
                    r.AvgMs = times.Average(); r.MinMs = times.Min(); r.MaxMs = times.Max();
                    double sum = 0;
                    for (int i = 1; i < times.Count; i++) sum += Math.Abs(times[i] - times[i - 1]);
                    r.JitterMs = times.Count > 1 ? sum / (times.Count - 1) : 0;
                }
                if (r.Received == 0) r.Verdict = "Keine Antwort – keine Verbindung oder Ping wird blockiert.";
                else if (r.LossPercent > 2) r.Verdict = "Paketverlust – instabile Verbindung (WLAN/Kabel/Anbieter prüfen).";
                else if (r.AvgMs > 80) r.Verdict = "Hohe Latenz.";
                else if (r.JitterMs > 15) r.Verdict = "Schwankende Latenz (Jitter) – kann Ruckler in Online-Spielen verursachen.";
                else r.Verdict = "Verbindung stabil und schnell.";
            }
            catch (Exception ex) { r.Verdict = "Test fehlgeschlagen: " + ex.Message; }
            return r;
        }
    }
}
