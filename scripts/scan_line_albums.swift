import ApplicationServices
import Cocoa
import CoreGraphics
import Foundation
import Vision

// MARK: - CLI Options

struct Options {
    var outputPath: String = FileManager.default.currentDirectoryPath + "/data/all-albums-inventory.json"
    var probeOnly: Bool = false
    var delayMs: Int = 250
    var showHelp: Bool = false
    var bundleId: String = ProcessInfo.processInfo.environment["LINE_BUNDLE_ID"] ?? "jp.naver.line.mac"
}

func printUsage() {
    let usage = """
    Usage: scan-line-albums [options]

    Read-only scanner for macOS LINE Desktop's "All albums" window.
    Sweeps the full 3-column grid using pixel-exact AXScrollBar offsets and
    AXColumn grid geometry, running offline Apple Vision OCR (zh-Hant, en-US)
    on the bottom metadata strip (y=0.71..0.98) of each card in RAM.

    Options:
      --output <path>      Output JSON path (default: data/all-albums-inventory.json)
      --probe-only         Scan only the top visible row without scrolling
      --delay-ms <N>       Settle delay after each scroll in ms (default: 250)
      --bundle-id <id>     App bundle id to drive (env LINE_BUNDLE_ID, default jp.naver.line.mac)
      -h, --help           Show this help message and exit
    """
    print(usage)
}

func parseArgs() -> Options {
    var opts = Options()
    let args = CommandLine.arguments
    var i = 1
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-h", "--help":
            opts.showHelp = true
            return opts
        case "--bundle-id":
            i += 1
            guard i < args.count else {
                fputs("Error: --bundle-id requires a value\n", stderr)
                exit(2)
            }
            opts.bundleId = args[i]
        case "--probe-only":
            opts.probeOnly = true
        case "--output":
            i += 1
            guard i < args.count else {
                fputs("Error: --output requires a path\n", stderr)
                exit(2)
            }
            opts.outputPath = (args[i] as NSString).expandingTildeInPath
        case "--delay-ms":
            i += 1
            guard i < args.count, let val = Int(args[i]), val >= 50 else {
                fputs("Error: --delay-ms requires an integer >= 50\n", stderr)
                exit(2)
            }
            opts.delayMs = val
        default:
            fputs("Error: unknown argument '\(arg)'\n", stderr)
            exit(2)
        }
        i += 1
    }
    return opts
}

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

// MARK: - Main Execution

func pickLineApp(bundleId: String) -> NSRunningApplication? {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        .sorted { ($0.isActive ? 0 : 1, $0.processIdentifier) < ($1.isActive ? 0 : 1, $1.processIdentifier) }
    guard let app = apps.first else { return nil }
    print("Driving bundle=\(bundleId) pid=\(app.processIdentifier) (\(apps.count) matching process(es))")
    return app
}
let defaultBundleId = "jp.naver.line.mac"

let opts = parseArgs()
if opts.showHelp {
    printUsage()
    exit(0)
}

let axTrusted = AXIsProcessTrusted()
let screenTrusted = CGPreflightScreenCaptureAccess()
print("Permissions -> Accessibility: \(axTrusted), ScreenRecording: \(screenTrusted)")

if !axTrusted || !screenTrusted {
    fputs("""
    Missing macOS permissions:
      - Accessibility:    \(axTrusted ? "OK" : "MISSING")
      - Screen Recording: \(screenTrusted ? "OK" : "MISSING")
    """, stderr)
    exit(2)
}

guard let lineApp = pickLineApp(bundleId: opts.bundleId) else {
    fputs("Error: app with bundle id \(opts.bundleId) is not running.\n", stderr)
    exit(1)
}
let pid = lineApp.processIdentifier

guard let grid = findAllAlbumsWindow(pid: pid) else {
    fputs("Error: Could not find LINE 'All albums' window.\n", stderr)
    exit(1)
}
guard let cgWinID = findCGWindowID(pid: pid, frame: grid.frame) else {
    fputs("Error: Could not match CGWindowID for LINE 'All albums' window.\n", stderr)
    exit(1)
}
guard let scrollBar = grid.scrollBar else {
    fputs("Error: Could not find AXScrollBar in All albums window.\n", stderr)
    exit(1)
}

let listFrame = axRect(grid.list)
print("Connected to LINE 'All albums' (pid=\(pid), cgWinID=\(cgWinID), window=\(Int(grid.frame.width))x\(Int(grid.frame.height)), list=\(Int(listFrame.width))x\(Int(listFrame.height)))")

// Reset scroll offset to 0 cleanly before measuring grid
let initialOffset = Int((axDouble(scrollBar, kAXValueAttribute) ?? 0.0).rounded())
if initialOffset > 0 {
    _ = setScrollOffset(scrollBar, pixels: 0)
    usleep(useconds_t(opts.delayMs * 1000))
}

guard let headerImg = captureWindowImage(winID: cgWinID) else {
    fputs("Error: CGWindowListCreateImage returned nil (check Screen Recording permission).\n", stderr)
    exit(2)
}
let headerScale = Double(headerImg.width) / max(1.0, Double(axRect(grid.window).width))
let headerRect = CGRect(x: 0, y: 0, width: Double(headerImg.width), height: min(Double(headerImg.height), 74.0 * headerScale))
let headerOcr: [String] = headerImg.cropping(to: headerRect).map {
    recognizeText(in: $0, mapYToCardFraction: false).map { $0.text }
} ?? []
let expectedTotalAlbums = parseExpectedAlbumTotal(from: headerOcr)

let geom = measureGridGeometry(list: grid.list, expectedTotal: expectedTotalAlbums)
let colsPerRow = geom.colXs.count
let totalVisualRows = opts.probeOnly ? 1 : geom.totalVisualRows
print("Grid geometry -> cols=\(colsPerRow) colXs=\(geom.colXs.map { Int($0) }), card=\(Int(geom.cardW))x\(Int(geom.cardH)), visualRows=\(totalVisualRows), headerExpected=\(expectedTotalAlbums.map(String.init) ?? "unknown")")

var recordsByIndex: [Int: AlbumCardRecord] = [:]

func saveCheckpoint() {
    let sorted = recordsByIndex.keys.sorted().compactMap { recordsByIndex[$0] }
    let detectedRows = expectedTotalAlbums ?? max(axChildren(grid.list, kAXRowsAttribute).count, sorted.count)
    let payload = InventoryPayload(
        scanned_at: isoNow(),
        expected_total_albums: expectedTotalAlbums,
        total_rows_detected: detectedRows,
        cards_scanned: sorted.count,
        header_ocr: headerOcr,
        albums: sorted
    )
    do {
        try atomicWriteJSON(payload, to: opts.outputPath)
    } catch {
        fputs("Warning: failed to write checkpoint: \(error)\n", stderr)
    }
}

var lastCheckpointCount = 0

for visualRow in 0..<totalVisualRows {
    let targetOffset = visualRow * Int(geom.cardH.rounded())
    if visualRow > 0 {
        _ = setScrollOffset(scrollBar, pixels: targetOffset)
        usleep(useconds_t(opts.delayMs * 1000))
    }

    let actualOffset = Int((axDouble(scrollBar, kAXValueAttribute) ?? Double(targetOffset)).rounded())
    let winFrame = axRect(grid.window)
    let curList = axRect(grid.list)
    let rowScreenY = Double(curList.minY) + (Double(visualRow) * geom.cardH - Double(actualOffset))

    guard var img = captureWindowImage(winID: cgWinID) else {
        fputs("Error: CGWindowListCreateImage failed at visualRow \(visualRow).\n", stderr)
        break
    }

    var rowAdded = 0
    for colIdx in 0..<colsPerRow {
        let cardIdx = visualRow * colsPerRow + colIdx
        if let expected = expectedTotalAlbums, cardIdx >= expected {
            continue
        }

        let cardX = geom.colXs[colIdx]
        var lines = cropStripOCR(
            img: img,
            winFrame: winFrame,
            cardX: cardX,
            cardY: rowScreenY,
            cardW: geom.cardW,
            cardH: geom.cardH
        )

        // Lazy-paint retry once if card appears blank when expected to exist
        if lines.isEmpty && (expectedTotalAlbums == nil || cardIdx < expectedTotalAlbums!) {
            usleep(500_000)
            if let retryImg = captureWindowImage(winID: cgWinID) {
                img = retryImg
                lines = cropStripOCR(
                    img: img,
                    winFrame: winFrame,
                    cardX: cardX,
                    cardY: rowScreenY,
                    cardW: geom.cardW,
                    cardH: geom.cardH
                )
            }
        }

        if lines.isEmpty && expectedTotalAlbums == nil {
            continue
        }

        let parsed = parseCardMetadata(lines: lines)
        let rawText = lines.map { $0.text }.joined(separator: " | ")
        recordsByIndex[cardIdx] = AlbumCardRecord(
            row_index: cardIdx,
            frame: FrameRect(x: cardX, y: rowScreenY, w: geom.cardW, h: geom.cardH),
            ocr_lines: lines,
            raw_text: rawText,
            parsed: parsed
        )
        rowAdded += 1

        if opts.probeOnly {
            print("[PROBE idx=\(cardIdx)] title=\(parsed.title ?? "-") count=\(parsed.photo_count.map(String.init) ?? "-") chat=\(parsed.chat_name ?? "-")")
        }
    }

    let expectedStr = expectedTotalAlbums.map(String.init) ?? "?"
    print("[row \(visualRow + 1)/\(totalVisualRows)] offset=\(actualOffset)px +\(rowAdded) cards (scanned=\(recordsByIndex.count)/\(expectedStr))")

    if recordsByIndex.count - lastCheckpointCount >= 18 {
        saveCheckpoint()
        lastCheckpointCount = recordsByIndex.count
    }
}

// Reset scroll back to top cleanly
_ = setScrollOffset(scrollBar, pixels: 0)
saveCheckpoint()
print("Total visual rows: \(totalVisualRows), Expected: \(expectedTotalAlbums.map(String.init) ?? "unknown"), Cards OCR'd: \(recordsByIndex.count), Saved to: \(opts.outputPath)")
