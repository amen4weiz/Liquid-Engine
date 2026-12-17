"""Apply the Liquid Engine changes to the pinned, unmodified upstream tree."""
from pathlib import Path
import shutil
import sys
import re

base = Path(sys.argv[1])
def change(file, pairs):
    path = base / file
    data = path.read_text(encoding="utf-8-sig")
    for before, after in pairs:
        assert before in data, before
        data = data.replace(before, after)
    path.write_text(data)

change("DepotDownloader.csproj", [("net9.0", "net10.0"), ("<OutputType>Exe</OutputType>", """<OutputType>Exe</OutputType>
    <StartupObject>DepotDownloader.LiquidMain</StartupObject>""")])
change("Steam3Session.cs", [
    ("readonly PublishedFile steamPublishedFile;", """readonly PublishedFile steamPublishedFile;
        internal PublishedFile Files => steamPublishedFile;
        internal ulong AccountID => steamClient.SteamID.ConvertToUInt64();"""),
    ("DeviceFriendlyName = nameof(DepotDownloader)", 'DeviceFriendlyName = "Liquid Engine"'),
    ('Console.WriteLine("Use the Steam Mobile App', 'LiquidMain.Output.WriteLine("Use the Steam Mobile App'),
    ('Console.WriteLine(line);','LiquidMain.Output.WriteLine(line);'),
])
p = base/"Steam3Session.cs"
s = p.read_text()
a = s.index("            if (isSteamGuard || is2FA || isAccessToken)")
b = s.index("            if (loggedOn.Result == EResult.TryAnotherCM)",a)
s = s[:a]+"""            if (isSteamGuard || is2FA || isAccessToken)
            {
                LiquidMain.Expired = true;
                Abort(false);
                return;
            }

"""+s[b:]
p.write_text(s)
# The CLI stores account data in a compressed file. Remove its I/O entirely:
# the app exchanges the session over anonymous pipes and owns the keychain item.
p = base/"AccountSettingsStore.cs"
s = p.read_text()
s = s[:s.index("        static bool Loaded")] + """        public static AccountSettingsStore Instance = new();
        public static void LoadFromFile(string filename) { }
        public static void Save() { }
    }
}
"""
p.write_text(s.replace("        string FileName;", ""))
change("ContentDownloader.cs", [("private static Steam3Session steam3;", "internal static Steam3Session steam3;")])
p = base/"ContentDownloader.cs"
s = p.read_text()
s, n = re.subn(r'Console\.WriteLine\("\{0,6:#00.00\}% \{1\}", (.+), fileFinalPath\);',r'LiquidMain.Progress(\1);',s)
assert n == 2
p.write_text(s)
for file in ["LiquidMain.cs", "LiquidLists.cs", "packages.lock.json"]:
    shutil.copyfile(Path(__file__).parent/file, base/file)
