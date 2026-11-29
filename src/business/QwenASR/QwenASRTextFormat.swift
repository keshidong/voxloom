import Foundation

enum QwenASRTextFormat {
    private static let chineseDigitCharacters = "零〇幺一二两兩三四五六七八九"
    private static let chineseIntegerUnits = "十百千万萬亿億"
    private static let chineseIntegerCharacters = chineseDigitCharacters + chineseIntegerUnits
    private static let digitCharacters = "0-9０-９" + chineseDigitCharacters
    private static let integerCharacters = digitCharacters + chineseIntegerUnits
    private static let identifierCharacters = "A-Za-zＡ-Ｚａ-ｚ" + digitCharacters
    private static let wholeIdentifier = try! NSRegularExpression(
        pattern: "\\A\\s*([\(identifierCharacters)\\h]+?)\\s*[。．.!?！？]?\\s*\\z")
    private static let labeledIdentifier = try! NSRegularExpression(
        pattern: "(?:编号|验证码|序列号|邀请码|订单号|识别码)\\h*(?:是|为)?\\h*[:：]?\\h*([\(identifierCharacters)\\h]+)")
    private static let hashNumber = try! NSRegularExpression(
        pattern: "(?:井[号號]|[#＃])\\h*([\(integerCharacters)](?:\\h*[\(integerCharacters)])*)(?![\\p{Latin}\\p{N}_\(integerCharacters)]|[点點.．]\\h*[\(integerCharacters)])")
    private static let buildNumber = try! NSRegularExpression(
        pattern: "(?i)(?<![\\p{Latin}\\p{N}_])build(\\h*([\(chineseIntegerCharacters)]+))(?![\\p{Latin}\\p{N}_\(chineseIntegerCharacters)]|[点點.．]\\h*[\(integerCharacters)])")
    private static let calendarDate = try! NSRegularExpression(
        pattern: "(?<![\(integerCharacters)点點.．])(?:([\(digitCharacters)]{4})\\h*年\\h*)?([\(integerCharacters)]{1,3})\\h*月(?:\\h*([\(integerCharacters)]{1,3})\\h*([日号號]))?")
    private static let percentage = try! NSRegularExpression(
        pattern: "(?:([负負])\\h*)?百分之\\h*([\(integerCharacters)]+)(?:\\h*[点點.．]\\h*([\(digitCharacters)]+))?(?![\(integerCharacters)点點]|[.．]\\h*[\(integerCharacters)])")
    private static let decimal = try! NSRegularExpression(
        pattern: "(?<![A-Za-z\(integerCharacters)点點.．])([\(integerCharacters)]+)\\h*([点點.．])\\h*([\(digitCharacters)](?:\\h*[\(digitCharacters)])*)(?!\\h*[\(digitCharacters)点點]|[.．][\(integerCharacters)])(?:\\h+(?=\\p{Han}))?")
    private static let measurementUnits = [
        "毫秒", "微秒", "秒", "分钟", "分鐘", "小时", "小時",
        "毫米", "厘米", "公分", "千米", "公里", "海里", "英里", "英寸", "英尺", "米",
        "毫克", "千克", "公斤", "克", "斤", "吨", "噸", "磅", "盎司",
        "毫升", "公升", "升", "毫瓦", "千瓦", "瓦", "千帕", "百帕", "帕", "分贝", "分貝",
        "美元", "欧元", "歐元", "日元", "港币", "港幣", "英镑", "英鎊", "块钱", "塊錢", "元(?![组組素]|催化)",
    ].joined(separator: "|")
    private static let countClassifiers = "个個件台臺辆輛人名本张張只隻颗顆份套册冊家杯瓶袋箱盒次遍章节節集页頁条條题題届屆"
    private static let quantity = try! NSRegularExpression(
        pattern: "(?<![\\p{Latin}\(integerCharacters)点點.．#＃])(?:(第)\\h*)?(([\(integerCharacters)]+?)\\h*)(?=(\(measurementUnits)|[\(countClassifiers)]))")
    private static let timeOfDay = ["上午", "下午", "早上", "中午", "傍晚", "晚上", "凌晨", "清晨"]
    private static let ambiguousSpokenSuffix =
        "^(?:刻|十|[百千万萬亿億](?=\\h*[\(integerCharacters)])|分(?!贝|貝|钟|鐘|米|升|克))"
    private static let chineseDigits: [Character: Character] = {
        var result = Dictionary(uniqueKeysWithValues: zip("零一二三四五六七八九", "0123456789"))
        result["〇"] = "0"
        result["幺"] = "1"
        result["两"] = "2"
        result["兩"] = "2"
        return result
    }()

    static func normalized(_ text: String) -> String {
        let source = text as NSString
        let full = NSRange(location: 0, length: source.length)
        if let match = wholeIdentifier.firstMatch(in: text, range: full),
           let formatted = identifier(source.substring(with: match.range(at: 1)), hasLabel: false) {
            return formatted
        }
        let hashNumbers = replacingMatches(of: hashNumber, in: text, replacingGroup: 0) { match, source in
            integer(source.substring(with: match.range(at: 1))).map { "#" + $0 }
        }
        let dates = normalizingCalendarDates(in: hashNumbers)
        let buildNumbers = normalizingBuildNumbers(in: dates)
        let identifiers = replacingMatches(of: labeledIdentifier, in: buildNumbers, replacingGroup: 1) { match, source in
            identifier(source.substring(with: match.range(at: 1)), hasLabel: true)
        }
        let percentages = normalizingPercentages(in: identifiers)
        let decimals = replacingMatches(of: decimal, in: percentages, replacingGroup: 0) { match, source in
            guard let whole = integer(source.substring(with: match.range(at: 1))),
                  let fraction = digits(source.substring(with: match.range(at: 3))) else { return nil }
            let separator = source.substring(with: match.range(at: 2))
            if separator == "点" || separator == "點" {
                let before = source.substring(to: match.range.location).trimmingCharacters(in: .whitespaces)
                let after = source.substring(from: NSMaxRange(match.range)).trimmingCharacters(in: .whitespaces)
                guard !timeOfDay.contains(where: before.hasSuffix),
                      after.range(of: ambiguousSpokenSuffix, options: .regularExpression) == nil,
                      !(whole == "1" && fraction == "1" && after.hasPrefix("滴")) else { return nil }
            }
            return whole + "." + fraction
        }
        return normalizingQuantities(in: decimals)
    }

    private static func normalizingQuantities(in text: String) -> String {
        replacingMatches(of: quantity, in: text, replacingGroup: 2) { match, source in
            let numeral = source.substring(with: match.range(at: 3))
            let unit = source.substring(with: match.range(at: 4))
            if match.range(at: 1).location == NSNotFound, countClassifiers.contains(unit), numeral.count == 1 {
                // 一 can be an indefinite article, and single-digit 人 compounds can be nouns or idioms.
                guard numeral != "一", unit != "人" else { return nil }
            }
            return cardinal(numeral)
        }
    }

    private static func normalizingPercentages(in text: String) -> String {
        replacingMatches(of: percentage, in: text, replacingGroup: 0) { match, source in
            let whole = source.substring(with: match.range(at: 2))
            guard let value = whole == "百" ? "100" : cardinal(whole) else { return nil }
            let sign = match.range(at: 1).location == NSNotFound ? "" : "-"
            let fraction = match.range(at: 3)
            guard fraction.location != NSNotFound else { return sign + value + "%" }
            return digits(source.substring(with: fraction)).map { sign + value + "." + $0 + "%" }
        }
    }

    private static func normalizingCalendarDates(in text: String) -> String {
        replacingMatches(of: calendarDate, in: text, replacingGroup: 0) { match, source in
            let hasYear = match.range(at: 1).location != NSNotFound
            let hasDay = match.range(at: 3).location != NSNotFound
            guard hasYear || hasDay,
                  let month = integer(source.substring(with: match.range(at: 2))),
                  let monthValue = Int(month), (1...12).contains(monthValue) else { return nil }
            var date = ""
            if hasYear, let year = digits(source.substring(with: match.range(at: 1))) {
                date += year + "年"
            }
            date += month + "月"
            if hasDay {
                guard let day = integer(source.substring(with: match.range(at: 3))),
                      let dayValue = Int(day), (1...31).contains(dayValue) else { return nil }
                date += day + source.substring(with: match.range(at: 4))
            }
            return date
        }
    }

    private static func normalizingBuildNumbers(in text: String) -> String {
        replacingMatches(of: buildNumber, in: text, replacingGroup: 1) { match, source in
            integer(source.substring(with: match.range(at: 2))).map { " " + $0 }
        }
    }

    private static func identifier(_ text: String, hasLabel: Bool) -> String? {
        let normalized = text.folding(options: .widthInsensitive, locale: nil)
        let words = normalized.split(whereSeparator: \.isWhitespace)
        let compact = words.joined()
        guard let first = compact.first, let last = compact.last else { return nil }
        if !hasLabel {
            let hasLetters = compact.contains { $0.isASCII && $0.isLetter }
            let hasDigits = compact.contains { digit($0) != nil }
            let isSpelled = words.allSatisfy { word in word.count == 1 || word.contains { digit($0) != nil } }
            let boundedByDigits = digit(first) != nil && digit(last) != nil
            guard hasLetters, hasDigits, isSpelled, words.count > 1 || boundedByDigits else { return nil }
        }
        return compact.map { character in
            digit(character).map(String.init) ?? character.lowercased()
        }.joined()
    }

    private static func digit(_ character: Character) -> Character? {
        if character.isASCII && character.isNumber { return character }
        return chineseDigits[character]
    }

    private static func digits(_ text: String) -> String? {
        let characters = text.folding(options: .widthInsensitive, locale: nil).filter { !$0.isWhitespace }
        let translated = characters.compactMap(digit)
        guard !translated.isEmpty, translated.count == characters.count else { return nil }
        return String(translated)
    }

    private static func integer(_ text: String) -> String? {
        if let direct = digits(text) { return direct }
        let canonical = text.replacingOccurrences(of: "两", with: "二")
            .replacingOccurrences(of: "兩", with: "二")
            .replacingOccurrences(of: "〇", with: "零")
            .replacingOccurrences(of: "萬", with: "万")
            .replacingOccurrences(of: "億", with: "亿")
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "zh_Hans_CN")
        formatter.numberStyle = .spellOut
        formatter.isLenient = false
        // A round trip rejects colloquial whole parts such as 一百二.
        guard let value = formatter.number(from: canonical),
              formatter.string(from: value)?.replacingOccurrences(of: "〇", with: "零") == canonical,
              value.stringValue.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return value.stringValue
    }

    private static func cardinal(_ text: String) -> String? {
        // Adjacent spoken digits can be an approximation, such as 四五 (four or five).
        if text.count > 1, text.contains(where: { chineseDigits[$0] != nil }),
           !text.contains(where: chineseIntegerUnits.contains) { return nil }
        return integer(text)
    }

    private static func replacingMatches(
        of pattern: NSRegularExpression, in text: String, replacingGroup group: Int,
        with replacement: (NSTextCheckingResult, NSString) -> String?
    ) -> String {
        let source = text as NSString
        let range = NSRange(location: 0, length: source.length)
        let output = NSMutableString(string: text)
        for match in pattern.matches(in: text, range: range).reversed() {
            if let value = replacement(match, source) {
                output.replaceCharacters(in: match.range(at: group), with: value)
            }
        }
        return output as String
    }
}
