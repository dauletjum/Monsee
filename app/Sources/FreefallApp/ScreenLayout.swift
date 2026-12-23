import Foundation
import FreefallCore

/// Groups OCR lines by where they sit on the screen.
/// The question may name a side, but the layout is found from the text boxes themselves.
enum ScreenLayout {
    enum Kind: Equatable {
        case labels, cards, prose, mixed
    }

    enum Side: Equatable {
        case left, right, top, bottom
    }

    struct Block: Equatable {
        var lines: [ScreenText]
        var kind: Kind
        var minX: Int
        var minY: Int
        var maxX: Int
        var maxY: Int

        var midX: Int { (minX + maxX) / 2 }
        var midY: Int { (minY + maxY) / 2 }
    }

    static func contentLines(_ lines: [ScreenText], height: Int) -> [ScreenText] {
        let menuBottom = max(28, Int(Double(height) * 0.045))
        return lines.filter { line in
            guard line.rect.count >= 4 else { return false }
            return line.rect[1] >= menuBottom
        }
    }

    static func blocks(from lines: [ScreenText], width: Int, height: Int) -> [Block] {
        guard width > 0, height > 0 else { return [] }
        let content = contentLines(lines, height: height)
        return columns(content, width: width).compactMap { column in
            let ordered = column.sorted { ($0.rect[1], $0.rect[0]) < ($1.rect[1], $1.rect[0]) }
            guard let first = ordered.first, first.rect.count >= 4 else { return nil }
            var minX = first.rect[0], minY = first.rect[1]
            var maxX = first.rect[0] + first.rect[2], maxY = first.rect[1] + first.rect[3]
            for line in ordered where line.rect.count >= 4 {
                minX = min(minX, line.rect[0])
                minY = min(minY, line.rect[1])
                maxX = max(maxX, line.rect[0] + line.rect[2])
                maxY = max(maxY, line.rect[1] + line.rect[3])
            }
            return Block(lines: ordered, kind: kind(of: ordered), minX: minX, minY: minY, maxX: maxX, maxY: maxY)
        }
    }

    /// Split the screen into columns wherever neighbouring text leaves a wide empty gap.
    static func columns(_ lines: [ScreenText], width: Int) -> [[ScreenText]] {
        let sorted = lines.filter { $0.rect.count >= 4 }.sorted {
            ($0.rect[0] + $0.rect[2] / 2) < ($1.rect[0] + $1.rect[2] / 2)
        }
        guard !sorted.isEmpty else { return [] }
        // Wide enough to keep a badge with its name, narrow enough to leave the chat in the next column.
        let gap = max(28, width / 40)
        var groups: [[ScreenText]] = []
        var current: [ScreenText] = []
        var columnRight = -1
        for line in sorted {
            // A new column starts after empty space, not merely because a long line's centre moved.
            if columnRight >= 0, line.rect[0] > columnRight + gap, !current.isEmpty {
                groups.append(current)
                current = []
                columnRight = -1
            }
            current.append(line)
            columnRight = max(columnRight, line.rect[0] + line.rect[2])
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    static func kind(of lines: [ScreenText]) -> Kind {
        let texts = lines.map(\.text)
        guard !texts.isEmpty else { return .mixed }
        let meta = texts.filter(ScreenDescribe.isFeedMeta).count
        let short = texts.filter { text in
            let words = text.split(separator: " ")
            return text.count <= 34 && words.count <= 4
        }.count
        if meta >= 2, lines.count >= 4 { return .cards }
        if short * 2 >= texts.count, texts.count >= 3 { return .labels }
        if texts.contains(where: { $0.count >= 42 }) || texts.count >= 3 { return .prose }
        return .mixed
    }

    static func sideHint(in request: String) -> Side? {
        let t = request.lowercased()
        if ["слева", "левой", " left", "on the left"].contains(where: { t.contains($0) }) || t.hasPrefix("left") { return .left }
        if ["справа", "правой", " right", "on the right"].contains(where: { t.contains($0) }) || t.hasPrefix("right") { return .right }
        if ["сверху", "верхн", " at the top", "on the top"].contains(where: { t.contains($0) }) { return .top }
        if ["снизу", "нижн", " at the bottom", "on the bottom"].contains(where: { t.contains($0) }) { return .bottom }
        return nil
    }

    static func onSide(_ block: Block, side: Side, width: Int, height: Int) -> Bool {
        switch side {
        case .left: return block.midX < width / 2
        case .right: return block.midX >= width / 2
        case .top: return block.midY < height / 2
        case .bottom: return block.midY >= height / 2
        }
    }

    /// Pick the block that answers the question. A named side narrows the search; it is not required.
    static func choose(blocks: [Block], request: String, width: Int, height: Int) -> Block? {
        guard !blocks.isEmpty else { return nil }
        let asked = request.lowercased()
        var pool = blocks
        if let side = sideHint(in: asked) {
            let matched = blocks.filter { onSide($0, side: side, width: width, height: height) }
            if !matched.isEmpty { pool = matched }
        }
        if ScreenDescribe.wantsNames(asked) {
            return pool.filter { $0.kind == .labels || $0.kind == .mixed }.max(by: { labelScore($0) < labelScore($1) })
                ?? pool.max(by: { labelScore($0) < labelScore($1) })
        }
        if ScreenDescribe.wantsFeed(asked) {
            return pool.filter { $0.kind == .cards }.max(by: { $0.lines.count < $1.lines.count })
                ?? pool.max(by: { $0.lines.count < $1.lines.count })
        }
        if asked.contains("комментар") || asked.contains("comment") {
            return pool.max(by: { averageLength($0) < averageLength($1) })
        }
        if wantsProse(asked) {
            return pool.filter { $0.kind == .prose || $0.kind == .cards }.max(by: { proseScore($0) < proseScore($1) })
                ?? pool.max(by: { proseScore($0) < proseScore($1) })
        }
        if let keyed = bestKeywordMatch(pool, request: asked) { return keyed }
        if ScreenDescribe.wantsList(asked) {
            return pool.max(by: { $0.lines.count < $1.lines.count })
        }
        return pool.max(by: { proseScore($0) < proseScore($1) })
    }

    struct Target: Equatable {
        var text: String
        var x: Int
        var y: Int
    }

    /// The Nth repeating row in the list the request is about. `-1` means the last row.
    static func listTarget(lines: [ScreenText], request: String, width: Int, height: Int, index: Int) -> Target? {
        let blocks = blocks(from: lines, width: width, height: height)
        guard let block = choose(blocks: blocks, request: request, width: width, height: height) else { return nil }
        let rows = repeatingRows(block.lines, width: width, height: height)
        guard !rows.isEmpty else { return nil }
        let row: [ScreenText]
        if index == -1 { row = rows[rows.count - 1] }
        else if index >= 1, index <= rows.count { row = rows[index - 1] }
        else { return nil }
        guard let line = row.first(where: { ScreenDescribe.isShortLabel($0.text) }) ?? row.first, line.rect.count >= 4 else { return nil }
        return Target(text: line.text, x: line.rect[0] + line.rect[2] / 2, y: line.rect[1] + line.rect[3] / 2)
    }

    /// A click on the visible label the request names, such as a link. Nil when no label matches.
    static func namedTarget(lines: [ScreenText], request: String, width: Int, height: Int) -> Target? {
        guard ScreenDescribe.isActionRequest(request) else { return nil }
        let stop: Set<String> = [
            "открой", "открыть", "нажми", "нажать", "ссылку", "ссылка", "кнопку", "пожалуйста",
            "слушай", "браузере", "браузер", "снизу", "сверху", "слева", "справа", "главное",
            "open", "click", "press", "link", "button", "please", "the", "this", "that",
            "select", "choose", "navigate", "member", "name", "user", "with", "discord",
            "пользовател", "участник", "именем", "найди", "найти", "дискорд", "контакт",
            "беседу", "открой", "чат", "дискорде",
        ]
        let words = request.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) }
        guard !words.isEmpty else { return nil }
        let hits = lines.filter { line in
            guard line.rect.count >= 4 else { return false }
            let text = line.text.lowercased()
            if isSearchPrompt(text) { return false }
            return words.contains { matchesName(text, word: $0) }
        }
        guard !hits.isEmpty else { return nil }
        // Prefer the line that matches the most of the requested name.
        // "Discord" alone must not beat "Someone of the Cosmos".
        let bestScore = hits.map { line in words.filter { matchesName(line.text.lowercased(), word: $0) }.count }.max() ?? 0
        let strongest = hits.filter { line in words.filter { matchesName(line.text.lowercased(), word: $0) }.count == bestScore }
        let asked = request.lowercased()
        let pool: [ScreenText]
        if asked.contains("снизу") || asked.contains("нижн") || asked.contains("bottom") {
            let low = strongest.filter { $0.rect[1] > height / 2 }
            pool = low.isEmpty ? strongest : low
        } else if asked.contains("сверху") || asked.contains("верхн") || asked.contains("top") {
            let high = strongest.filter { $0.rect[1] < height / 2 }
            pool = high.isEmpty ? strongest : high
        } else {
            pool = strongest
        }
        guard let line = pool.max(by: { $0.text.count < $1.text.count }) else { return nil }
        return Target(text: line.text, x: line.rect[0] + line.rect[2] / 2, y: line.rect[1] + line.rect[3] / 2)
    }

    /// The Discord search field is not the contact the user asked to open.
    static func isSearchPrompt(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("найти или начать") || t.contains("find or start")
    }

    /// Speech may say «космос» while the screen shows «Cosmos».
    static func matchesName(_ text: String, word: String) -> Bool {
        if text.contains(word) { return true }
        let foldedText = latin(text)
        let foldedWord = latin(word)
        guard foldedWord.count >= 4 else { return false }
        return foldedText.contains(foldedWord)
    }

    static func latin(_ text: String) -> String {
        let map: [Character: String] = [
            "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e",
            "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m",
            "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
            "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sch",
            "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
        ]
        var out = ""
        for ch in text.lowercased() {
            if let latin = map[ch] { out += latin }
            else if ch.isLetter || ch.isNumber { out.append(ch) }
        }
        return out.replacingOccurrences(of: "c", with: "k")
    }

    /// Map a point from the OCR picture onto the frame the click command uses.
    static func scale(_ target: Target, fromWidth: Int, fromHeight: Int, toWidth: Int, toHeight: Int) -> Target {
        guard fromWidth > 0, fromHeight > 0, toWidth > 0, toHeight > 0 else { return target }
        return Target(
            text: target.text,
            x: min(toWidth - 1, max(0, target.x * toWidth / fromWidth)),
            y: min(toHeight - 1, max(0, target.y * toHeight / fromHeight))
        )
    }

    /// Rows that share a left edge and a steady vertical step. Menus above the list stay out.
    static func repeatingRows(_ lines: [ScreenText], width: Int = 1280, height: Int = 800) -> [[ScreenText]] {
        let ordered = lines.filter { $0.rect.count >= 4 }.sorted { ($0.rect[1], $0.rect[0]) < ($1.rect[1], $1.rect[0]) }
        let slack = max(6, width / 200)
        var rows: [[ScreenText]] = []
        for line in ordered {
            if var last = rows.last, let anchor = last.first {
                let near = abs(line.rect[0] - anchor.rect[0]) <= slack
                    || (line.rect[0] > anchor.rect[0] && line.rect[0] - (anchor.rect[0] + anchor.rect[2]) <= max(48, width / 20))
                let sameBand = near && abs(line.rect[1] - anchor.rect[1]) <= max(10, anchor.rect[3])
                let previous = last[last.count - 1]
                let gapBelow = line.rect[1] - (previous.rect[1] + previous.rect[3])
                // A status line sits just under the name. The next list item is farther down.
                let subtitle = gapBelow >= -2 && gapBelow <= max(8, previous.rect[3] / 2)
                    && abs(line.rect[0] - anchor.rect[0]) <= slack
                if sameBand || subtitle {
                    last.append(line)
                    rows[rows.count - 1] = last
                    continue
                }
            }
            rows.append([line])
        }
        let items = rows.filter { row in
            row.contains { ScreenDescribe.isShortLabel($0.text) && !ScreenDescribe.isScreenChrome($0.text) && !ScreenDescribe.isFeedMeta($0.text) }
        }
        guard items.count >= 3 else { return items }
        let gapLimit = max(56, height / 18)
        var best: [[ScreenText]] = []
        for cluster in edgeClusters(items, slack: slack) {
            let run = steadyRun(cluster, gapLimit: gapLimit)
            if run.count > best.count { best = run }
        }
        return best.count >= 3 ? best : items
    }

    /// Group rows by the left edge of their name. A menu and the list under it land in different groups.
    private static func edgeClusters(_ items: [[ScreenText]], slack: Int) -> [[[ScreenText]]] {
        var clusters: [[[ScreenText]]] = []
        for row in items {
            let edge = labelLine(row).rect[0]
            if let index = clusters.firstIndex(where: { abs(labelLine($0[0]).rect[0] - edge) <= slack }) {
                clusters[index].append(row)
            } else {
                clusters.append([row])
            }
        }
        return clusters
    }

    private static func steadyRun(_ rows: [[ScreenText]], gapLimit: Int) -> [[ScreenText]] {
        guard let first = rows.first else { return [] }
        var best: [[ScreenText]] = []
        var current: [[ScreenText]] = [first]
        for row in rows.dropFirst() {
            let prevLabel = labelLine(current[current.count - 1])
            let hereLabel = labelLine(row)
            let gap = hereLabel.rect[1] - (prevLabel.rect[1] + prevLabel.rect[3])
            if gap >= 0, gap <= gapLimit {
                current.append(row)
            } else {
                if current.count > best.count { best = current }
                current = [row]
            }
        }
        if current.count > best.count { best = current }
        return best
    }

    private static func labelLine(_ row: [ScreenText]) -> ScreenText {
        let labels = row.filter { ScreenDescribe.isShortLabel($0.text) && $0.rect.count >= 4 }
        return labels.min(by: { $0.rect[0] < $1.rect[0] }) ?? row[0]
    }

    static func layoutNote(blocks: [Block], width: Int, height: Int, russian: Bool) -> String {
        guard !blocks.isEmpty else { return "" }
        let parts = blocks.enumerated().map { index, block -> String in
            let place = placeName(block, width: width, height: height, russian: russian)
            let text = block.lines.prefix(18).map(\.text).joined(separator: " | ")
            return russian ? "Блок \(index + 1), \(place): \(text)" : "Block \(index + 1), \(place): \(text)"
        }
        if russian {
            return "\nТекст разложен по блокам экрана. Бери пункты из того блока, о котором спрашивают, и копируй надписи слово в слово:\n" + parts.joined(separator: "\n")
        }
        return "\nScreen text grouped by layout. Take items from the block the question asks about, and copy labels word for word:\n" + parts.joined(separator: "\n")
    }

    private static func wantsProse(_ text: String) -> Bool {
        ["прочитай", "прочти", "комментар", "сообщен", "текст", "read", "comment", "message"].contains { text.contains($0) }
    }

    private static func bestKeywordMatch(_ blocks: [Block], request: String) -> Block? {
        let stop: Set<String> = [
            "назови", "какие", "какой", "какая", "перечисли", "список", "прочитай", "прочти",
            "слева", "справа", "сверху", "снизу", "экран", "сейчас", "пожалуйста", "there",
            "what", "which", "name", "list", "read", "left", "right", "screen", "please",
        ]
        let words = request.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 && !stop.contains($0) }
        guard !words.isEmpty else { return nil }
        let scored = blocks.map { block -> (Block, Int) in
            let hay = block.lines.map(\.text).joined(separator: " ").lowercased()
            let hits = words.filter { hay.contains($0) }.count
            return (block, hits)
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 0 else { return nil }
        return best.0
    }

    private static func labelScore(_ block: Block) -> Int {
        block.lines.filter { ScreenDescribe.isShortLabel($0.text) }.count
    }

    private static func proseScore(_ block: Block) -> Int {
        block.lines.reduce(0) { $0 + $1.text.count }
    }

    private static func averageLength(_ block: Block) -> Int {
        guard !block.lines.isEmpty else { return 0 }
        return proseScore(block) / block.lines.count
    }

    private static func placeName(_ block: Block, width: Int, height: Int, russian: Bool) -> String {
        let horizontal: String
        if block.midX < width / 3 { horizontal = russian ? "слева" : "left" }
        else if block.midX > (width * 2) / 3 { horizontal = russian ? "справа" : "right" }
        else { horizontal = russian ? "в центре" : "center" }
        let vertical: String
        if block.midY < height / 3 { vertical = russian ? "сверху" : "top" }
        else if block.midY > (height * 2) / 3 { vertical = russian ? "снизу" : "bottom" }
        else { vertical = russian ? "посередине" : "middle" }
        return "\(horizontal), \(vertical)"
    }
}
