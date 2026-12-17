import Foundation
import JavaScriptCore

@main
struct WebPropertiesTests {
    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let html = folder.appendingPathComponent("index.html")
        let manifest = folder.appendingPathComponent("project.json")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { WebProperties.save([:], for: html); try? fm.removeItem(at: folder) }
        precondition(WebProperties.script(for: html) == nil)
        let project = """
        {"type":"web","general":{
          "localization":{"ru-ru":{"user_label":"Звёзды"},"en-us":{"user_color":"Tint"}},
          "properties":{
            "stars":{"order":1,"type":"bool","value":true,"text":"user_label"},
            "tint":{"order":2,"type":"color","value":"1 0.1 0.2","text":"user_color"},
            "amount":{"order":3,"type":"slider","value":24,"min":10,"max":100,"precision":2},
            "option":{"order":4,"type":"combo","options":[{"label":"A","value":"0"},{"label":"B","value":"1"}],"value":"1"},
            "title":{"order":5,"type":"textinput","value":"Hello"},
            "path":{"type":"directory","value":"/secret"},
            "file":{"type":"file","value":"/secret"},
            "__proto__":{"type":"textinput","value":"no"},
            "info":{"type":"text","text":"Title"}
          }
        }}
        """
        try Data(project.utf8).write(to: manifest)
        let fields = WebProperties.fields(for: html)
        precondition(fields.count == 5 && fields[0].title == "Звёзды" && fields[1].title == "Tint" && fields[2].step == 0.1)
        let context = JSContext()!
        context.evaluateScript("var window = this; var wallpaperPropertyListener = { applyUserProperties: x => { got = x; } };")
        context.evaluateScript(WebProperties.script(for: html)!)
        precondition(context.evaluateScript("got.stars.value === true && got.amount.value === 24 && got.option.value === '1'").toBool())
        let attack = "\"}); hacked=true; // </script>\u{2028}"
        WebProperties.save(["stars": "false", "title": attack, "amount": "150", "option": "0"], for: html)
        let script = WebProperties.script(for: html)!
        precondition(!script.contains("/secret") && !script.contains("</script>"))
        context.evaluateScript(script)
        precondition(context.evaluateScript("typeof hacked === 'undefined' && got.stars.value === false && got.amount.value === 100 && got.option.value === '0'").toBool())
        precondition(context.evaluateScript("got.title.value").toString() == attack)
        precondition(WebProperties.saved(folder.appendingPathComponent("other.html")).isEmpty)
        let original = folder.appendingPathComponent("other.json")
        try fm.moveItem(at: manifest, to: original)
        try fm.createSymbolicLink(at: manifest, withDestinationURL: original)
        precondition(WebProperties.script(for: html) == nil)
        print("Web property tests passed. Translation, typed defaults, saved preferences, JavaScript escaping and file isolation.")
    }
}
