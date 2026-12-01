import ApplicationServices
import Cocoa
import CoreGraphics
import Foundation
import Vision

// MARK: - Accessibility Helpers

func axString(_ el: AXUIElement, _ attr: String) -> String {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let v = val else {
        return ""
    }
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return ""
}

func axDouble(_ el: AXUIElement, _ attr: String) -> Double? {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success, let v = val else {
        return nil
    }
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return nil
}

func axRect(_ el: AXUIElement) -> CGRect {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, "AXFrame" as CFString, &val) == .success, let v = val else {
        return .zero
    }
    var rect = CGRect.zero
    if CFGetTypeID(v) == AXValueGetTypeID() {
        AXValueGetValue(v as! AXValue, .cgRect, &rect)
    }
    return rect
}

func axChildren(_ el: AXUIElement, _ attr: String = kAXChildrenAttribute) -> [AXUIElement] {
    var val: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success,
          let arr = val as? [AXUIElement]
    else {
        return []
    }
    return arr
}

func findAllAlbumsWindow(pid: pid_t) -> (window: AXUIElement, frame: CGRect, list: AXUIElement, scrollBar: AXUIElement?)? {
    let axApp = AXUIElementCreateApplication(pid)
    let wins = axChildren(axApp, kAXWindowsAttribute)
    var fallback: AXUIElement?
    for w in wins {
        let title = axString(w, kAXTitleAttribute)
        if title == "All albums" {
            return extractGrid(from: w)
        }
        if title.localizedCaseInsensitiveContains("album") || title.contains("相簿") {
            fallback = w
        }
    }
    if let fb = fallback {
        return extractGrid(from: fb)
    }
    return nil
}

func extractGrid(from win: AXUIElement) -> (window: AXUIElement, frame: CGRect, list: AXUIElement, scrollBar: AXUIElement?)? {
    let winFrame = axRect(win)
    let topChildren = axChildren(win)
    var foundList: AXUIElement?
    var foundScrollBar: AXUIElement?

    for c in topChildren {
        let role = axString(c, kAXRoleAttribute)
        if role == kAXListRole as String, foundList == nil {
            foundList = c
        } else if role == kAXScrollBarRole as String, foundScrollBar == nil {
            foundScrollBar = c
        }
    }
    guard let list = foundList else { return nil }
    return (win, winFrame, list, foundScrollBar)
}

func findCGWindowID(pid: pid_t, frame: CGRect) -> CGWindowID? {
    guard let infoList = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        return nil
    }
    var bestID: CGWindowID?
    var bestScore = Double.greatestFiniteMagnitude
    for info in infoList {
        guard let wPid = info[kCGWindowOwnerPID as String] as? Int32, wPid == pid else { continue }
        guard let b = info[kCGWindowBounds as String] as? [String: Any] else { continue }
        let x = b["X"] as? Double ?? 0
        let y = b["Y"] as? Double ?? 0
        let w = b["Width"] as? Double ?? 0
        let h = b["Height"] as? Double ?? 0
        let score = abs(w - Double(frame.width)) + abs(h - Double(frame.height))
            + abs(x - Double(frame.origin.x)) + abs(y - Double(frame.origin.y))
        if abs(w - Double(frame.width)) < 8 && abs(h - Double(frame.height)) < 8 && score < bestScore {
            bestScore = score
            bestID = info[kCGWindowNumber as String] as? CGWindowID
        }
    }
    return bestID
}

// BEGIN PARSING_CORE
struct OcrLine: Codable {
    let text: String
    let y: Double
    let x: Double
    let height: Double
    let confidence: Float
}

struct ParsedMetadata: Codable {
    let title: String?
    let chat_name: String?
    let photo_count: Int?
    let date_text: String?
}

struct Box { let text: String; let cx: Double; let cy: Double; let x: Double; let y: Double }  // normalized, y from top

struct HeaderParse: Codable {
    var hasSave = false
    var saveCx = 0.0
    var saveCy = 0.0
    var title = ""
    var count: Int? = nil
    var date: String? = nil
}

func parseCardMetadata(lines: [OcrLine]) -> ParsedMetadata {
    let dateRegex = try! NSRegularExpression(pattern: #"(20\d{2}[./-]\d{1,2}[./-]\d{1,2})"#)
    let pureCountRegex = try! NSRegularExpression(pattern: #"^(\d{1,5})$"#)

    var countIdx: Int?
    var photoCount: Int?
    for (idx, line) in lines.enumerated() {
        let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if line.y >= 0.78 && line.y <= 0.88,
           let m = pureCountRegex.firstMatch(in: trimmed, range: nsRange),
           let r = Range(m.range(at: 1), in: trimmed),
           let val = Int(trimmed[r]) {
            countIdx = idx
            photoCount = val
            break
        }
    }

    var titleParts: [String] = []
    var chatParts: [String] = []

    if let ci = countIdx {
        let countY = lines[ci].y
        for (idx, line) in lines.enumerated() {
            if idx == ci { continue }
            if line.y < countY - 0.015 {
                titleParts.append(line.text)
            } else if line.y > countY + 0.015 {
                chatParts.append(line.text)
            }
        }
    } else {
        for line in lines {
            if line.y < 0.795 {
                titleParts.append(line.text)
            } else if line.y >= 0.855 {
                chatParts.append(line.text)
            } else if photoCount == nil, let val = Int(line.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                photoCount = val
            }
        }
    }

    let title = titleParts.isEmpty ? nil : titleParts.joined(separator: " ")
    let chatName = chatParts.isEmpty ? nil : chatParts.joined(separator: " ")

    var dateText: String?
    if let t = title {
        let nsRange = NSRange(t.startIndex..<t.endIndex, in: t)
        if let m = dateRegex.firstMatch(in: t, range: nsRange),
           let r = Range(m.range(at: 1), in: t) {
            dateText = String(t[r])
        }
    }

    return ParsedMetadata(
        title: title,
        chat_name: chatName,
        photo_count: photoCount,
        date_text: dateText
    )
}

func parseExpectedAlbumTotal(from headerLines: [String]) -> Int? {
    let regex = try! NSRegularExpression(pattern: #"Albums?\s+(\d{1,5})"#, options: [.caseInsensitive])
    for line in headerLines {
        let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
        if let m = regex.firstMatch(in: line, range: nsRange),
           let r = Range(m.range(at: 1), in: line),
           let val = Int(line[r]) {
            return val
        }
    }
    return nil
}

let saveButtonLabels = ["save all", "全部儲存", "全部下載", "全部保存"]

func isSaveAllLabel(_ text: String) -> Bool {
    let low = text.lowercased()
    return saveButtonLabels.contains(where: { low.contains($0) })
}

func parseHeaderBoxes(_ boxes: [Box]) -> HeaderParse {
    var h = HeaderParse()
    for b in boxes {
        if isSaveAllLabel(b.text) && b.cy > 0.2 && b.cy < 0.5 && b.cx > 0.5 {
            h.hasSave = true
            h.saveCx = b.cx
            h.saveCy = b.cy
        }
    }
    h.title = boxes.first(where: { $0.cy < 0.2 })?.text ?? ""
    let re = try! NSRegularExpression(pattern: #"(\d{1,5})\s*(?:photos?|張|photo)?\s*(20\d{2})[./-](\d{1,2})[./-](\d{1,2})"#, options: .caseInsensitive)
    for b in boxes where b.cy > 0.5 {
        let s = b.text; let r = NSRange(s.startIndex..., in: s)
        if let m = re.firstMatch(in: s, range: r) {
            func g(_ i: Int) -> String { String(s[Range(m.range(at: i), in: s)!]) }
            h.count = Int(g(1))
            h.date = String(format: "%@-%02d-%02d", g(2), Int(g(3))!, Int(g(4))!)
        }
    }
    return h
}

func normTitle(_ s: String) -> String {
    String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)).lowercased()
}
func safeName(_ s: String) -> String {
    var r = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    r = r.trimmingCharacters(in: .whitespacesAndNewlines)
    while r.hasPrefix(".") { r.removeFirst() }
    return r
}

// END PARSING_CORE

// MARK: - OCR & Metadata Parsing

struct FrameRect: Codable {
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}

struct AlbumCardRecord: Codable {
    let row_index: Int
    let frame: FrameRect
    let ocr_lines: [OcrLine]
    let raw_text: String
    let parsed: ParsedMetadata
}

struct InventoryPayload: Codable {
    let scanned_at: String
    let expected_total_albums: Int?
    let total_rows_detected: Int
    let cards_scanned: Int
    let header_ocr: [String]
    let albums: [AlbumCardRecord]
}

let stripTopFraction = 0.71
let stripBottomFraction = 0.98
let stripHeightFraction = stripBottomFraction - stripTopFraction

func recognizeText(in cgImage: CGImage, mapYToCardFraction: Bool) -> [OcrLine] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.recognitionLanguages = ["zh-Hant", "en-US"]
    req.usesLanguageCorrection = true

    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    do {
        try handler.perform([req])
    } catch {
        return []
    }
    let obs = req.results ?? []
    let lines: [OcrLine] = obs.compactMap { o in
        guard let best = o.topCandidates(1).first else { return nil }
        let localTopY = 1.0 - Double(o.boundingBox.origin.y + o.boundingBox.height)
        let mappedY = mapYToCardFraction ? (stripTopFraction + localTopY * stripHeightFraction) : localTopY
        let mappedH = mapYToCardFraction
            ? Double(o.boundingBox.height) * stripHeightFraction
            : Double(o.boundingBox.height)
        return OcrLine(
            text: best.string.trimmingCharacters(in: .whitespacesAndNewlines),
            y: (mappedY * 1000).rounded() / 1000,
            x: (Double(o.boundingBox.origin.x) * 1000).rounded() / 1000,
            height: (mappedH * 1000).rounded() / 1000,
            confidence: (best.confidence * 1000).rounded() / 1000
        )
    }.filter { !$0.text.isEmpty }

    return lines.sorted { a, b in
        if abs(a.y - b.y) < 0.025 {
            return a.x < b.x
        }
        return a.y < b.y
    }
}

// MARK: - Helpers

func setScrollOffset(_ sb: AXUIElement, pixels: Int) -> Bool {
    AXUIElementSetAttributeValue(sb, kAXValueAttribute as CFString, NSNumber(value: max(0, pixels))) == .success
}

func atomicWriteJSON(_ payload: InventoryPayload, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    let parent = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(payload)

    let tmpURL = parent.appendingPathComponent(".\(url.lastPathComponent).tmp.\(ProcessInfo.processInfo.processIdentifier)")
    try data.write(to: tmpURL, options: .atomic)
    _ = try FileManager.default.replaceItemAt(url, withItemAt: tmpURL)
}

func isoNow() -> String {
    let fmt = ISO8601DateFormatter()
    fmt.formatOptions = [.withInternetDateTime]
    return fmt.string(from: Date())
}

func captureWindowImage(winID: CGWindowID) -> CGImage? {
    CGWindowListCreateImage(.null, .optionIncludingWindow, winID, [.boundsIgnoreFraming, .bestResolution])
}

func measureGridGeometry(list: AXUIElement, expectedTotal: Int?) -> (colXs: [Double], cardW: Double, cardH: Double, totalVisualRows: Int) {
    let rows = axChildren(list, kAXRowsAttribute)
    var cardW = 191.0
    var cardH = 370.0
    var colXs: [Double] = []

    if let first = rows.first {
        let firstRect = axRect(first)
        if firstRect.width > 20 && firstRect.height > 20 {
            cardW = Double(firstRect.width)
            cardH = Double(firstRect.height)
            let baseMinY = Double(firstRect.minY)
            for row in rows.prefix(12) {
                let r = axRect(row)
                if abs(Double(r.minY) - baseMinY) <= 5.0 {
                    colXs.append(Double(r.minX))
                } else if !colXs.isEmpty {
                    break
                }
            }
        }
    }
    colXs.sort()
    if colXs.isEmpty {
        let lf = axRect(list)
        colXs = [Double(lf.minX), Double(lf.minX) + cardW, Double(lf.minX) + cardW * 2]
    }
    let colsPerRow = max(1, colXs.count)

    var totalGridHeight = 0.0
    for child in axChildren(list) {
        if axString(child, kAXRoleAttribute) == kAXColumnRole as String {
            totalGridHeight = max(totalGridHeight, Double(axRect(child).height))
        }
    }

    let totalVisualRows: Int
    if totalGridHeight > cardH {
        totalVisualRows = max(1, Int((totalGridHeight / cardH).rounded()))
    } else if let expected = expectedTotal, expected > 0 {
        totalVisualRows = (expected + colsPerRow - 1) / colsPerRow
    } else {
        totalVisualRows = max(1, (rows.count + colsPerRow - 1) / colsPerRow)
    }
    return (colXs, cardW, cardH, totalVisualRows)
}

func cropStripOCR(
    img: CGImage,
    winFrame: CGRect,
    cardX: Double,
    cardY: Double,
    cardW: Double,
    cardH: Double
) -> [OcrLine] {
    let scale = Double(img.width) / max(1.0, Double(winFrame.width))
    let stripTopScreen = cardY + stripTopFraction * cardH
    let relX = max(0.0, (cardX - Double(winFrame.minX)) * scale)
    let relY = max(0.0, (stripTopScreen - Double(winFrame.minY)) * scale)
    let relW = min(Double(img.width) - relX, cardW * scale)
    let relH = min(Double(img.height) - relY, stripHeightFraction * cardH * scale)
    guard relW >= 10, relH >= 10 else { return [] }
    guard let crop = img.cropping(to: CGRect(x: relX, y: relY, width: relW, height: relH)) else { return [] }
    return recognizeText(in: crop, mapYToCardFraction: true)
}


// MARK: - Downloader (appended to shared AX/OCR helpers copied from scan_line_albums.swift)

struct Opts {
    var bundleId = ProcessInfo.processInfo.environment["LINE_BUNDLE_ID"] ?? "jp.naver.line.mac"
    var batchSize = 10
    var onlyRow: Int? = nil
    var dryRun = false
    var probePanel = false
    var retryFailed = false
    var trustCount = false
    var maxRetries = 3
    var inbox = NSString(string: "~/Downloads/LINE_Inbox").expandingTildeInPath
    var workDir = FileManager.default.currentDirectoryPath + "/data"
    var chats: [String] = []
    var priority = "P0"
    var chatTypes: [String: String] = [:]
    var rootBase = NSString(string: "~/Downloads/LINE_Albums").expandingTildeInPath
}
func pickLineApp(bundleId: String) -> NSRunningApplication? {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        .sorted { ($0.isActive ? 0 : 1, $0.processIdentifier) < ($1.isActive ? 0 : 1, $1.processIdentifier) }
    guard let app = apps.first else { return nil }
    print("Driving bundle=\(bundleId) pid=\(app.processIdentifier) (\(apps.count) matching process(es))")
    return app
}
let defaultBundleId = "jp.naver.line.mac"
var O = Opts()
do {
    let a = CommandLine.arguments; var i = 1
    while i < a.count {
        switch a[i] {
        case "--batch-size": i += 1; O.batchSize = Int(a[i]) ?? 10
        case "--only-row": i += 1; O.onlyRow = Int(a[i])
        case "--bundle-id": i += 1; O.bundleId = a[i]
        case "--dry-run": O.dryRun = true
        case "--probe-panel": O.probePanel = true
        case "--chats": i += 1; O.chats = a[i].components(separatedBy: ",")
        case "--priority": i += 1; O.priority = a[i]
        case "--work-dir": i += 1; O.workDir = (a[i] as NSString).expandingTildeInPath
        case "--dest-base": i += 1; O.rootBase = (a[i] as NSString).expandingTildeInPath
        case "--inbox": i += 1; O.inbox = (a[i] as NSString).expandingTildeInPath
        case "--chat-type": i += 1; let kv = a[i].split(separator: "=", maxSplits: 1).map(String.init); if kv.count == 2 { O.chatTypes[kv[0]] = kv[1] }
        case "--trust-count": O.trustCount = true
        case "--retry-failed": O.retryFailed = true
        case "-h", "--help":
            print("Usage: download-line-albums [--batch-size N] [--only-row N] [--dry-run] [--bundle-id ID (env LINE_BUNDLE_ID, default jp.naver.line.mac)]\nResumable LINE album downloader (ledger-driven, pending_download).\nRequired: --chats A,B [--priority P0] [--work-dir <dir, default ./data>] [--dest-base <dir, default ~/Downloads/LINE_Albums>] [--inbox <dir, default ~/Downloads/LINE_Inbox>] [--chat-type Name=Groups] [--retry-failed]")
            exit(0)
        default: fputs("unknown arg \(a[i])\n", stderr); exit(2)
        }
        i += 1
    }
}
let ledgerPath = O.workDir + "/ledger.sqlite"
let logPath = O.workDir + "/download-log.jsonl"
let statusPath = O.workDir + "/download-status.json"

var stopRequested = false
signal(SIGINT) { _ in stopRequested = true }
signal(SIGTERM) { _ in stopRequested = true }

func log(_ ev: String, _ f: [String: Any] = [:]) {
    var d = f; d["ts"] = isoNow(); d["event"] = ev
    guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]),
          var s = String(data: data, encoding: .utf8) else { return }
    s += "\n"
    print(s, terminator: "")
    if let h = FileHandle(forWritingAtPath: logPath) { h.seekToEndOfFile(); h.write(s.data(using: .utf8)!); h.closeFile() }
    else { try? s.write(toFile: logPath, atomically: true, encoding: .utf8) }
}

func sh(_ args: [String]) -> (Int32, String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: args[0]); p.arguments = Array(args.dropFirst())
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    do { try p.run() } catch { return (-1, "") }
    let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return (p.terminationStatus, String(data: d, encoding: .utf8) ?? "")
}
func sqlQuery(_ q: String) -> [[String: Any]] {
    let (_, out) = sh(["/usr/bin/sqlite3", "-json", ledgerPath, q])
    guard let d = out.data(using: .utf8), let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return [] }
    return a
}
func sqlExec(_ q: String) {
    let (c, out) = sh(["/usr/bin/sqlite3", "-cmd", ".timeout 10000", ledgerPath, q])
    if c != 0 { log("sql_error", ["out": out]) }
}
func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }

// MARK: input
func pressKey(_ code: CGKeyCode, flags: CGEventFlags = [], pid: pid_t) {
    for down in [true, false] {
        if let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) {
            e.flags = flags; e.post(tap: .cghidEventTap)
        }
        usleep(40_000)
    }
}
func clickAt(_ p: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(120_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(60_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
}

// MARK: AX utils
func findDesc(_ el: AXUIElement, depth: Int = 8, _ pred: (AXUIElement) -> Bool) -> AXUIElement? {
    if pred(el) { return el }
    if depth == 0 { return nil }
    for c in axChildren(el) { if let f = findDesc(c, depth: depth - 1, pred) { return f } }
    return nil
}
func allDesc(_ el: AXUIElement, depth: Int = 8, _ out: inout [AXUIElement]) {
    out.append(el); if depth == 0 { return }
    for c in axChildren(el) { allDesc(c, depth: depth - 1, &out) }
}
func dumpTree(_ e: AXUIElement, _ d: Int, _ mx: Int) {
    if d > mx { return }
    let r = axRect(e)
    log("ax", ["d": d, "role": axString(e, "AXRole"), "title": axString(e, "AXTitle"), "value": axString(e, "AXValue"), "desc": axString(e, "AXDescription"), "frame": "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height))"])
    for c in axChildren(e) { dumpTree(c, d + 1, mx) }
}
func detailWindows(_ app: AXUIElement) -> [AXUIElement] {
    axChildren(app, kAXWindowsAttribute).filter {
        let t = axString($0, "AXTitle"); let r = axRect($0)
        return t != "All albums" && t != "LINE" && r.height >= 650 && r.width >= 500 && r.width <= 700
    }
}
func closeWindow(_ w: AXUIElement) -> Bool {
    var v: CFTypeRef?
    if AXUIElementCopyAttributeValue(w, "AXCloseButton" as CFString, &v) == .success, let b = v {
        return AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) == .success
    }
    return false
}

// MARK: OCR with boxes
func ocrBoxes(_ img: CGImage) -> [Box] {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate; req.recognitionLanguages = ["zh-Hant", "en-US"]; req.usesLanguageCorrection = true
    try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
    return (req.results ?? []).compactMap { o in
        guard let s = o.topCandidates(1).first?.string else { return nil }
        let b = o.boundingBox
        return Box(text: s.trimmingCharacters(in: .whitespaces), cx: Double(b.midX), cy: 1 - Double(b.midY), x: Double(b.minX), y: 1 - Double(b.maxY))
    }.sorted { $0.cy < $1.cy }
}
// MARK: setup
guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
    fputs("Missing Accessibility or Screen Recording permission. Stopping.\n", stderr); exit(2)
}
guard let lineApp = pickLineApp(bundleId: O.bundleId) else {
    fputs("App \(O.bundleId) not running\n", stderr); exit(1)
}
let pid = lineApp.processIdentifier
let axApp = AXUIElementCreateApplication(pid)
guard let grid = findAllAlbumsWindow(pid: pid), let scrollBar = grid.scrollBar else {
    fputs("Cannot find 'All albums' window\n", stderr); exit(1)
}
let geom = measureGridGeometry(list: grid.list, expectedTotal: nil)
let cols = max(1, geom.colXs.count)
log("start", ["cols": cols, "colXs": geom.colXs, "cardW": geom.cardW, "cardH": geom.cardH, "dryRun": O.dryRun])
try? FileManager.default.createDirectory(atPath: O.inbox, withIntermediateDirectories: true)
try? FileManager.default.createDirectory(atPath: O.workDir, withIntermediateDirectories: true)

func writeStatus(_ d: [String: Any]) {
    if let data = try? JSONSerialization.data(withJSONObject: d.merging(["ts": isoNow()]) { a, _ in a }, options: [.prettyPrinted]) {
        try? data.write(to: URL(fileURLWithPath: statusPath), options: .atomic)
    }
}

/// Scroll so card idx is visible; return screen rect of card or nil.
func cardRect(_ idx: Int) -> CGRect? {
    let vr = idx / cols, col = idx % cols
    _ = setScrollOffset(scrollBar, pixels: vr * Int(geom.cardH.rounded()))
    usleep(700_000)
    let off = Int((axDouble(scrollBar, kAXValueAttribute) ?? 0).rounded())
    let list = axRect(grid.list)
    let y = Double(list.minY) + Double(vr) * geom.cardH - Double(off)
    let wf = axRect(grid.window)
    if y < Double(wf.minY) - 1 || y + 140 > Double(wf.maxY) { return nil }
    return CGRect(x: geom.colXs[col], y: y, width: geom.cardW, height: geom.cardH)
}

func verifyCard(_ idx: Int, rect: CGRect, chat: String, title: String, expected: Int?) -> (Bool, String) {
    guard let cg = findCGWindowID(pid: pid, frame: axRect(grid.window)) else { return (false, "no cgwin") }
    for attempt in 0..<3 {
        guard let img = captureWindowImage(winID: cg) else { return (false, "capture failed") }
        let lines = cropStripOCR(img: img, winFrame: axRect(grid.window), cardX: rect.minX, cardY: rect.minY, cardW: rect.width, cardH: rect.height)
        if lines.isEmpty { usleep(600_000 * UInt32(attempt + 1)); continue }
        let p = parseCardMetadata(lines: lines)
        let t = p.title ?? "", c = p.chat_name ?? ""
        let nc = normTitle(c), nw = normTitle(chat)
        let okChat = !nc.isEmpty && (nw.count <= 2 ? nc == nw : (nc.contains(nw) || nw.contains(nc)))
        let nt = normTitle(t), ne = normTitle(title)
        let okTitle = !nt.isEmpty && (nt == ne || nt.contains(ne) || ne.contains(nt))
        let okCount = expected == nil || expected == 0 || p.photo_count == nil || p.photo_count == expected
        let desc = "card title='\(t)' chat='\(c)' count=\(p.photo_count.map(String.init) ?? "-")"
        return (okChat && okTitle && okCount, desc)
    }
    return (false, "card OCR empty")
}

struct Header { var hasSave = false; var saveCenter = CGPoint.zero; var title = ""; var count: Int? = nil; var date: String? = nil; var raw = "" }
func readHeader(_ w: AXUIElement) -> Header? {
    let f = axRect(w)
    guard let cg = findCGWindowID(pid: pid, frame: f), let img = captureWindowImage(winID: cg) else { return nil }
    let scale = Double(img.width) / Double(f.width)
    guard let crop = img.cropping(to: CGRect(x: 0, y: 0, width: Double(img.width), height: 130 * scale)) else { return nil }
    let boxes = ocrBoxes(crop)
    var h = Header(); h.raw = boxes.map { $0.text }.joined(separator: " | ")
    let p = parseHeaderBoxes(boxes)
    h.hasSave = p.hasSave
    if p.hasSave { h.saveCenter = CGPoint(x: Double(f.minX) + p.saveCx * Double(f.width), y: Double(f.minY) + p.saveCy * 130) }
    h.title = p.title; h.count = p.count; h.date = p.date
    return h
}

// MARK: Save panel
func findSheet() -> AXUIElement? {
    for w in axChildren(axApp, kAXWindowsAttribute) {
        if let s = findDesc(w, depth: 4, { axString($0, "AXRole") == "AXSheet" }) { return s }
        if axString(w, "AXSubrole") == "AXDialog" || axString(w, "AXRole") == "AXSheet" { return w }
    }
    return nil
}
func sheetWhere(_ sheet: AXUIElement) -> String {
    var all: [AXUIElement] = []; allDesc(sheet, depth: 8, &all)
    for e in all where axString(e, "AXRole") == "AXPopUpButton" { 
        let v = axString(e, "AXValue"); let t = axString(e, "AXTitle")
        if !v.isEmpty { return v }; if !t.isEmpty { return t }
    }
    return ""
}
/// Drives the NSOpenPanel to choose `path` and presses Open only if Where matches.
func choosePanelFolder(_ path: String) -> Bool {
    guard let sheet = findSheet() else { log("panel_missing"); return false }
    let leaf = (path as NSString).lastPathComponent
    for _ in 0..<3 {
        pressKey(5, flags: [.maskCommand, .maskShift], pid: pid)   // Cmd+Shift+G
        usleep(900_000)
        var all: [AXUIElement] = []
        if let s2 = findSheet() { allDesc(s2, depth: 10, &all) }
        if let tf = all.last(where: { axString($0, "AXRole") == "AXTextField" || axString($0, "AXRole") == "AXComboBox" }) {
            log("panel_goto_field", ["frame": "\(axRect(tf))"])
            AXUIElementSetAttributeValue(tf, kAXValueAttribute as CFString, path as CFString)
            usleep(300_000)
            pressKey(36, pid: pid)   // Return -> go
            usleep(900_000)
        }
        if let s3 = findSheet(), sheetWhere(s3) == leaf {
            var all2: [AXUIElement] = []; allDesc(s3, depth: 10, &all2)
            if let open = all2.first(where: { axString($0, "AXRole") == "AXButton" && ["Open", "開啟", "打開"].contains(axString($0, "AXTitle")) }) {
                return AXUIElementPerformAction(open, kAXPressAction as CFString) == .success
            }
        }
        log("panel_retry", ["where": findSheet().map(sheetWhere) ?? "?"])
    }
    return false
}

func filesIn(_ dir: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasPrefix("LINE_ALBUM_") && !$0.hasSuffix(".download") && !$0.hasPrefix(".") }
}

enum Outcome { case done, mismatch(String), failed(String), skippedDry(String) }

func processAlbum(row: Int, chat: String, title: String, expected: Int?, folder: String) -> Outcome {
    lineApp.activate(options: [])
    _ = AXUIElementPerformAction(grid.window, kAXRaiseAction as CFString)
    // close stray detail windows
    for w in detailWindows(axApp) { _ = closeWindow(w); usleep(400_000) }
    guard let rect = cardRect(row) else { return .failed("card not visible after scroll") }
    let (ok, desc) = verifyCard(row, rect: rect, chat: chat, title: title, expected: expected)
    if !ok { return .mismatch(desc) }
    clickAt(CGPoint(x: rect.midX, y: rect.minY + 130))
    var win: AXUIElement?
    for _ in 0..<20 { usleep(400_000); if let w = detailWindows(axApp).first { win = w; break } }
    guard let dw = win else { return .failed("detail window did not open") }
    defer { for w in detailWindows(axApp) { _ = closeWindow(w) }; usleep(500_000) }
    usleep(800_000)
    var hdr: Header?
    for _ in 0..<4 { hdr = readHeader(dw); if let h = hdr, h.hasSave, h.date != nil { break }; usleep(700_000) }
    guard let h = hdr, h.hasSave else { return .failed("Save all not found by OCR: \(hdr?.raw ?? "nil")") }
    guard let date = h.date else { return .failed("header date not parsed: \(h.raw)") }
    let nt = normTitle(h.title), ne = normTitle(title)
    let countTrusted = O.trustCount && (expected ?? 0) > 0 && h.count == expected
    if !countTrusted && (!(nt.contains(ne) || ne.contains(nt)) || nt.isEmpty) { return .mismatch("detail title '\(h.title)' != ledger '\(title)'") }
    let target = h.count ?? expected ?? 0
    if let e = expected, e > 0, let c = h.count, c != e { log("count_note", ["row": row, "ledger": e, "header": c]) }
    log("header", ["row": row, "title": h.title, "count": h.count ?? -1, "date": date, "card": desc])
    if O.dryRun { return .skippedDry("date=\(date) count=\(h.count ?? -1)") }

    let stage = O.inbox + "/row_\(row)"
    try? FileManager.default.removeItem(atPath: stage)
    try? FileManager.default.createDirectory(atPath: stage, withIntermediateDirectories: true)
    clickAt(h.saveCenter)
    var sheet: AXUIElement?
    for _ in 0..<15 { usleep(400_000); if let s = findSheet() { sheet = s; break } }
    guard sheet != nil else { return .failed("save panel did not appear") }
    if O.probePanel {
        for w in axChildren(axApp, kAXWindowsAttribute) { dumpTree(w, 0, 7) }
        pressKey(53, pid: pid)
        return .failed("probe only")
    }
    guard choosePanelFolder(stage) else {
        pressKey(53, pid: pid)   // Esc cancel
        return .failed("could not set panel folder to \(stage)")
    }
    // wait for files
    var last = -1, stableSince = Date(), start = Date()
    let timeout = Double(max(120, target * 4))
    while true {
        if stopRequested { break }
        let n = filesIn(stage).count
        if n != last { last = n; stableSince = Date() }
        if target > 0 && n >= target && Date().timeIntervalSince(stableSince) > 2 { break }
        if target == 0 && n > 0 && Date().timeIntervalSince(stableSince) > 30 { break }
        if n > 0 && Date().timeIntervalSince(stableSince) > 45 { break }
        if Date().timeIntervalSince(start) > timeout { break }
        usleep(500_000)
    }
    let n = filesIn(stage).count
    if n == 0 { return .failed("no files arrived in \(stage)") }
    // atomic move
    let ctype = O.chatTypes[chat] ?? "Friends"
    let chatRoot = O.rootBase + "/" + ctype + "/" + safeName(chat)
    var dest = chatRoot + "/" + folder
    try? FileManager.default.createDirectory(atPath: chatRoot, withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: dest) { dest += " (#\(row))" }
    do { try FileManager.default.moveItem(atPath: stage, toPath: dest) } catch { return .failed("move failed: \(error)") }
    let key = ctype + "/" + safeName(chat) + "/" + (dest as NSString).lastPathComponent
    let complete = (target > 0 && n == target) || (target == 0)
    sqlExec("UPDATE albums SET downloaded_count=\(n), local_source_dir=\(q(dest)), album_date=\(q(date)), status=\(q(complete ? "downloaded" : "download_incomplete")), expected_line_count=CASE WHEN COALESCE(expected_line_count,0)=0 THEN \(n) ELSE expected_line_count END, error_message=\(complete ? "NULL" : q("count \(n) != \(target)")), updated_at=\(q(isoNow())) WHERE line_row_index=\(row);")
    log("downloaded", ["row": row, "title": title, "files": n, "target": target, "dest": dest, "complete": complete, "date": date])
    return complete ? .done : .failed("count \(n) != \(target)")
}

// MARK: main loop
var q0 = "SELECT line_row_index, chat_name, album_title, expected_line_count, COALESCE(downloaded_count,0) AS dc, COALESCE(local_source_dir,'') AS dir FROM albums WHERE chat_name IN (\(O.chats.map { q($0) }.joined(separator: ","))) AND priority=\(q(O.priority)) AND status\(O.retryFailed ? " IN ('pending_download','download_incomplete')" : "='pending_download'")"
if !O.retryFailed && O.onlyRow == nil { q0 += " AND COALESCE(error_message,'')=''" }
if let r = O.onlyRow { q0 += " AND line_row_index=\(r)" }
q0 += " ORDER BY line_row_index"
var todo = sqlQuery(q0).filter { r in
    // resume: skip rows already downloaded with files on disk
    let dir = r["dir"] as? String ?? ""
    let exp = (r["expected_line_count"] as? Int) ?? 0
    let dc = (r["dc"] as? Int) ?? 0
    return !(dc > 0 && dc >= exp && !dir.isEmpty && FileManager.default.fileExists(atPath: dir))
}
if !O.dryRun || O.onlyRow == nil { if O.dryRun { todo = Array(todo.prefix(O.batchSize)) } }
else { }
let batch = Array(todo.prefix(O.batchSize))
log("plan", ["todo": todo.count, "batch": batch.count, "rows": batch.compactMap { $0["line_row_index"] as? Int }])

var okRows: [Int] = [], badRows: [String: String] = [:]
for (i, r) in batch.enumerated() {
    if stopRequested { log("stopped"); break }
    let chat = r["chat_name"] as? String ?? ""
    guard let row = r["line_row_index"] as? Int, let title = r["album_title"] as? String else { continue }
    let exp = r["expected_line_count"] as? Int
    let folder = safeName(title.isEmpty ? "#row_\(row)" : title)
    var outcome: Outcome = .failed("not run")
    for attempt in 1...O.maxRetries {
        outcome = processAlbum(row: row, chat: chat, title: title, expected: exp, folder: folder)
        if case .failed(let why) = outcome, !stopRequested {
            log("retry", ["row": row, "attempt": attempt, "why": why])
            if why.hasPrefix("count") { break }
            usleep(1_500_000); continue
        }
        break
    }
    switch outcome {
    case .done: okRows.append(row)
    case .skippedDry(let s): okRows.append(row); log("dry_ok", ["row": row, "title": title, "info": s])
    case .mismatch(let s):
        badRows["\(row)"] = "mismatch: " + s; log("mismatch", ["row": row, "title": title, "why": s])
        if !O.dryRun { sqlExec("UPDATE albums SET error_message=\(q("mismatch: " + s)) WHERE line_row_index=\(row);") }
    case .failed(let s):
        badRows["\(row)"] = "failed: " + s; log("failed", ["row": row, "title": title, "why": s])
        if !O.dryRun && !s.hasPrefix("probe") && !s.hasPrefix("count") { sqlExec("UPDATE albums SET error_message=\(q(s)) WHERE line_row_index=\(row);") }
    }
    writeStatus(["done": okRows, "bad": badRows, "index": i + 1, "batch": batch.count, "remaining_total": todo.count - okRows.count])
}
_ = setScrollOffset(scrollBar, pixels: 0)
log("batch_end", ["ok": okRows, "bad": badRows])
