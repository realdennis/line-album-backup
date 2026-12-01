// Test runner: compiled together with scripts/ParsingCore.swift. Reads a fixture JSON, prints parsed JSON.
import Foundation

struct FxLine: Codable { let text: String; let x: Double?; let y: Double }
struct FxBox: Codable { let text: String; let cx: Double; let cy: Double }
struct Fixture: Codable {
    let kind: String
    let lines: [FxLine]?
    let boxes: [FxBox]?
    let strings: [String]?
}
struct Out: Codable {
    var card: ParsedMetadata? = nil
    var header: HeaderParse? = nil
    var albumTotal: Int? = nil
    var saveAll: [Bool]? = nil
    var safeName: [String]? = nil
    var normTitle: [String]? = nil
}

let args = CommandLine.arguments
guard args.count == 3, args[1] == "--selftest",
      let data = FileManager.default.contents(atPath: args[2]),
      let fx = try? JSONDecoder().decode(Fixture.self, from: data) else {
    fputs("usage: --selftest <fixture.json>\n", stderr); exit(2)
}
var out = Out()
switch fx.kind {
case "card":
    out.card = parseCardMetadata(lines: (fx.lines ?? []).map {
        OcrLine(text: $0.text, y: $0.y, x: $0.x ?? 0, height: 0.03, confidence: 1) })
case "header":
    out.header = parseHeaderBoxes((fx.boxes ?? []).map {
        Box(text: $0.text, cx: $0.cx, cy: $0.cy, x: $0.cx, y: $0.cy) })
case "album_total":
    out.albumTotal = parseExpectedAlbumTotal(from: fx.strings ?? [])
case "save_all":
    out.saveAll = (fx.strings ?? []).map(isSaveAllLabel)
case "names":
    out.safeName = (fx.strings ?? []).map(safeName)
    out.normTitle = (fx.strings ?? []).map(normTitle)
default:
    fputs("unknown kind\n", stderr); exit(2)
}
let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
print(String(data: try! enc.encode(out), encoding: .utf8)!)
