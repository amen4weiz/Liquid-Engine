// This file is subject to the terms and conditions defined
// in file 'LICENSE', which is part of this source code package.

// Liquid Engine's entry point for the modified SteamRE DepotDownloader 3.4.0.
// GPL-2.0. No user passwords, credential files, command-line keys or login logs.
using System;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using SteamKit2;

namespace DepotDownloader
{
    internal static class LiquidMain
    {
        internal static TextWriter Output { get; private set; }
        internal static bool Expired;
        internal static void Progress(float value) =>
            Output.WriteLine(FormattableString.Invariant($"Downloaded {value:0.00}%"));

        private static async Task<int> Main(string[] args)
        {
            if (!Console.IsOutputRedirected || args.Length < 1 ||
                args[0] is not ("login" or "favorites" or "subscriptions" or "download"))
                return 22;
            Output = Console.Out;
            Console.SetOut(TextWriter.Null);
            Console.SetError(TextWriter.Null);
            DebugLog.Enabled = false;
            var mode = args[0];
            try
            {
                var config = ContentDownloader.Config;
                config.UseQrCode = mode == "login";
                config.RememberPassword = true;
                config.LoginID = (uint)Random.Shared.Next(1, int.MaxValue);
                config.MaxDownloads = 4;
                string username = null;
                if (!config.UseQrCode)
                {
                    if (!Console.IsInputRedirected) return 20;
                    var line = Console.ReadLine();
                    if (string.IsNullOrEmpty(line) || line.Length > 16384) return 20;
                    using var data = JsonDocument.Parse(line);
                    username = data.RootElement.GetProperty("username").GetString();
                    var token = data.RootElement.GetProperty("token").GetString();
                    if (string.IsNullOrWhiteSpace(username) || string.IsNullOrWhiteSpace(token)) return 20;
                    AccountSettingsStore.Instance.LoginTokens[username] = token;
                }
                if (!ContentDownloader.InitializeSteam3(username, null))
                    return Expired ? 20 : 1;
                var session = ContentDownloader.steam3;
                if (config.UseQrCode)
                {
                    var pair = AccountSettingsStore.Instance.LoginTokens.Single();
                    Output.WriteLine("SESSION " + JsonSerializer.Serialize(new { username = pair.Key, token = pair.Value }));
                }
                else if (mode == "download")
                {
                    if (args.Length != 2 || !ulong.TryParse(args[1], out var id) || id == 0) return 22;
                    config.InstallDirectory = Path.Combine(Environment.CurrentDirectory, "files");
                    Output.WriteLine("Logged on");
                    await ContentDownloader.DownloadPubfileAsync(431960, id);
                    if (!File.Exists(Path.Combine(config.InstallDirectory, "project.json"))) return 21;
                }
                else
                {
                    var items = await LiquidLists.ReadAsync(session, mode == "subscriptions");
                    Output.WriteLine("IDS " + JsonSerializer.Serialize(items.Select(i => i.ToString())));
                }
                Output.Flush();
                return 0;
            }
            catch (Exception)
            {
                return Expired ? 20 : mode is "subscriptions" or "favorites" ? 22 : 1;
            }
            finally
            {
                try { ContentDownloader.ShutdownSteam3(); } catch { }
            }
        }
    }
}
