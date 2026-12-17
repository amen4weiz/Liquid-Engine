import Foundation

@main
struct LibraryTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("LiquidEngineLibraryTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        func url(_ path: String) -> URL { root.appendingPathComponent(path) }
        func file(_ path: String, _ text: String = "") throws {
            let item = url(path)
            try fm.createDirectory(at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: item)
        }
        let workshop = "Steam/steamapps/workshop/content/431960"
        let external = "Other Library/steamapps/common/wallpaper_engine/projects"
        try file("Steam/steamapps/libraryfolders.vdf", """
            "libraryfolders" {
               "0" { "path" "\(url("Steam").path)" }
               "1" { "path" "\(url("Other Library").path)" }
               "2" "\(url("Other Library").path)"
            }
            """)
        try file("\(workshop)/10/project.json", #"{"type":"Video","file":"folder\\clip.MP4","title":"Lumen","preview":"thumb.jpg"}"#)
        try file("\(workshop)/10/folder/clip.MP4")
        try file("\(workshop)/10/thumb.jpg")
        try file("\(workshop)/20/project.json", #"{"type":"Scene","file":"scene.json","title":"Birds"}"#)
        try file("\(workshop)/20/scene.pkg")
        try file("\(workshop)/20/scene.json")
        try file("\(workshop)/20/Preview.GIF")
        try file("\(workshop)/30/project.json", #"{"type":"application","file":"run.exe","title":"App"}"#)
        try file("\(workshop)/30/run.exe")
        try file("Steam/steamapps/workshop/content/42/forbidden.mp4")
        try file("Steam/steamapps/common/game/game.mp4")
        try file("\(external)/backup/40/project.json", #"{"type":"web","title":"Canvas"}"#)
        try file("\(external)/backup/40/Index.HTML")
        try file("\(external)/myprojects/Moon/Project.Json", #"{"type":"video","workshopid":50}"#)
        try file("\(external)/myprojects/Moon/moon.MOV")
        try file("\(external)/defaultprojects/Lake/scene.json")
        let roots = LibraryScanner.steamRoots(in: url("Steam"))
        precondition(roots.count == 4, "Roots \(roots)")
        let items = LibraryScanner.scan(roots: roots + [url("Steam"), url("Other Library"), url("\(workshop)/10/project.json")])
        precondition(items.count == 6, "Unexpected imports \(items)")
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.title, $0) })
        let video = byName["Lumen"]!
        precondition(video.url.lastPathComponent == "clip.MP4" && video.issue == nil && video.workshopID == "10")
        precondition(video.kind == .video && video.preview?.lastPathComponent == "thumb.jpg")
        let scene = byName["Birds"]!
        precondition(scene.kind == .scene && scene.url.lastPathComponent == "scene.pkg" && scene.issue == nil)
        precondition(scene.preview?.lastPathComponent == "Preview.GIF")
        precondition(byName["App"]?.issue != nil && byName["App"]?.kind == .application)
        precondition(byName["Moon"]?.workshopID == "50" && byName["Moon"]?.kind == .video)
        precondition(byName["Lake"]?.kind == .scene && byName["Canvas"]?.kind == .web)
        precondition(LibraryScanner.scan(roots: [url("\(workshop)/10/project.json")]) == [video])

        try file("local/alpha.MOV")
        try file("local/β.jpg")
        try file("local/raw.exe")
        try file("local/hidden/nested/game.mp4")
        let local = LibraryScanner.scan(roots: [url("local"), url("local/alpha.MOV"), url("local/raw.exe")])
        precondition(local.count == 2 && Set(local.map(\.kind)) == [.video, .image])

        let downloads = "Liquid Engine/431960"
        let pins = "Liquid Engine/Pinterest"
        try file("\(downloads)/60/project.json", #"{"type":"video","title":"Zen","file":"media/movie.mp4"}"#)
        try file("\(downloads)/60/media/movie.mp4")
        try file("\(pins)/Pin.jpg")
        func added(_ path: String, _ offset: Int) throws {
            let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(offset))
            try (url(path) as NSURL).setResourceValue(date, forKey: .addedToDirectoryDateKey)
        }
        // The newest download contains the oldest media. Changing a file in
        // an older project must not push that project to the front.
        try added("\(downloads)/60/media/movie.mp4", 0)
        try added("\(workshop)/20", 1)
        try added("local/alpha.MOV", 2)
        try added("local/β.jpg", 2)
        try added("\(workshop)/10", 3)
        try added("\(pins)/Pin.jpg", 4)
        try added("\(downloads)/60", 5)
        try added("\(workshop)/20/scene.pkg", 6)
        let recentRoots = [url(downloads), url(pins), url("local"), url("\(workshop)/10"), url("\(workshop)/20")]
        func recent(_ sources: [URL]) -> [String] {
            let scanned = LibraryScanner.scan(roots: sources)
            return LibraryScanner.recentFirst(scanned, workshopRoots: [url(downloads)] + roots, pinFolder: url(pins)).map(\.title)
        }
        let expected = ["Zen", "Pin", "Lumen"] + local.map(\.title) + ["Birds"]
        precondition(recent(recentRoots) == expected)
        precondition(recent(recentRoots.reversed()) == expected)

        try file("outside/clip.mp4")
        try file("outside/secret.png")
        try file("evil/1/project.json", #"{"type":"video","file":"../../outside/clip.mp4","preview":"../../outside/secret.png"}"#)
        try file("evil/2/project.json", #"{"type":"video","file":"alias/clip.mp4","preview":"alias/secret.png"}"#)
        try fm.createSymbolicLink(at: url("evil/2/alias"), withDestinationURL: url("outside"))
        try file("evil/3/project.json", #"{"type":"video","file":"file.mp4"}"#)
        try fm.createSymbolicLink(at: url("evil/3/file.mp4"), withDestinationURL: url("outside/clip.mp4"))
        try file("evil/4/project.json", #"{"type":"video","file":"../missing.mp4"}"#)
        try file("evil/5/project.json", "{broken")
        try file("evil/6/project.json", #"{"type":"video","file":"bad.exe"}"#)
        try file("evil/6/bad.exe")
        try fm.createSymbolicLink(at: url("evil/7"), withDestinationURL: url("outside"))
        let rejected = LibraryScanner.scan(roots: [url("evil")])
        precondition(rejected.count == 6 && rejected.allSatisfy { $0.issue != nil && $0.preview == nil && $0.url.lastPathComponent == "project.json" }, "Unsafe entries \(rejected)")
        print("Library tests passed")
    }
}
