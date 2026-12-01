import Foundation

// Pure parsing logic. No AX / CGEvent / Vision dependency.
// Canonical source: scripts/ParsingCore.swift. The block between the PARSING_CORE
// markers is copied verbatim into both scripts (tests/test_ocr_parsing_golden.py checks sync).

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
