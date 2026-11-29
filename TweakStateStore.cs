using System;
using System.IO;
using System.Text.Json;
using Shoy.Core.Infrastructure;

namespace Shoy.Core.Tweaks
{
    /// <summary>Speichert pro Tweak, was vor dem Anwenden im System stand (JSON-Datei je Tweak). Grundlage für echtes "Rückgängig".</summary>
    public sealed class TweakStateStore
    {
        private readonly string _dir;
        private static readonly JsonSerializerOptions Options = new JsonSerializerOptions { WriteIndented = true };
        private readonly object _gate = new object();

        public TweakStateStore(string directory) { _dir = directory; }

        public static TweakStateStore Default() { return new TweakStateStore(AppPaths.StateDir); }

        private string FileFor(string id) { return Path.Combine(_dir, id + ".json"); }

        public bool Exists(string id) { return File.Exists(FileFor(id)); }

        public TweakRecord Load(string id)
        {
            lock (_gate)
            {
                try
                {
                    string f = FileFor(id);
                    if (!File.Exists(f)) return null;
                    return JsonSerializer.Deserialize<TweakRecord>(File.ReadAllText(f), Options);
                }
                catch (Exception ex)
                {
                    Log.Warn("Sicherung von " + id + " nicht lesbar: " + ex.Message);
                    return null;
                }
            }
        }

        public void Save(TweakRecord record)
        {
            lock (_gate)
            {
                Directory.CreateDirectory(_dir);
                string tmp = FileFor(record.TweakId) + ".tmp";
                File.WriteAllText(tmp, JsonSerializer.Serialize(record, Options));
                File.Copy(tmp, FileFor(record.TweakId), true);
                File.Delete(tmp);
            }
        }

        public void Delete(string id)
        {
            lock (_gate)
            {
                try { if (File.Exists(FileFor(id))) File.Delete(FileFor(id)); } catch (Exception) { }
            }
        }
    }
}
