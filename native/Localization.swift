import Foundation

/// UI language only. Brand names and user-created session titles never pass through conversion.
enum AppLanguage: String, CaseIterable, Identifiable {
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"

    static let simplified = AppLanguage.simplifiedChinese
    static let traditional = AppLanguage.traditionalChinese

    var id: String { rawValue }
    var selfDisplayName: String {
        switch self {
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        }
    }
    var displayName: String { selfDisplayName }
    var locale: Locale {
        switch self {
        case .simplifiedChinese: return Locale(identifier: "zh_Hans_CN")
        case .traditionalChinese: return Locale(identifier: "zh_Hant_TW")
        case .english: return Locale(identifier: "en_US")
        }
    }
}

struct AppText {
    private static let catalogs: [AppLanguage: [String: String]] = {
        var result: [AppLanguage: [String: String]] = [:]
        for language in AppLanguage.allCases {
            let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Resources/Localization/\(language.rawValue).json")
            let candidates = [
                Bundle.main.url(forResource: language.rawValue, withExtension: "json", subdirectory: "Localization"),
                source
            ].compactMap { $0 }
            for url in candidates {
                if let data = try? Data(contentsOf: url),
                   let table = try? JSONDecoder().decode([String: String].self, from: data) {
                    result[language] = table
                    break
                }
            }
        }
        return result
    }()

    static func text(_ key: String, language: AppLanguage, _ arguments: String...) -> String {
        render(key, language: language, arguments: arguments)
    }

    /// Replace only catalog placeholders, never format specifiers in user-supplied names or paths.
    static func render(_ key: String, language: AppLanguage, arguments: [String] = []) -> String {
        let template = catalogs[language]?[key] ?? key
        let pieces = template.components(separatedBy: "%@")
        guard pieces.count > 1 else { return template }
        var rendered = pieces[0]
        for index in 1..<pieces.count {
            rendered += index - 1 < arguments.count ? arguments[index - 1] : "%@"
            rendered += pieces[index]
        }
        return rendered
    }

    /// Translate known engine/UI messages without modifying opaque OS details, paths, IDs, or names.
    static func translateMessage(_ raw: String, language: AppLanguage) -> String {
        if catalogs[language]?[raw] != nil { return text(raw, language: language) }
        // Previously displayed messages can outlive a language switch; canonicalize only
        // exact catalog values, never opaque user names or path suffixes.
        for sourceLanguage in AppLanguage.allCases {
            if let key = catalogs[sourceLanguage]?.first(where: { $0.value == raw })?.key {
                return text(key, language: language)
            }
        }
        let prefixes = [
            "系統尚未允許通知，請在系統設定中開啟。\n",
            "系統通知未送達，已開啟計時視窗。請檢查通知許可權。\n",
            "紀錄已匯出至 ",
            "同步檔案過大：",
            "同步檔案無效：",
            "同步紀錄無效：",
            "紀錄衝突，雙方已保留，請檢查 ",
            "同步衝突，雙方已保留：",
            "同步目錄不支援安全釋出：",
            "紀錄檔案損壞，原檔案已保留：",
            "未知操作：",
            "備份作業失敗："
        ]
        for prefix in prefixes {
            let aliases = [prefix] + AppLanguage.allCases.map {
                text(prefix + "%@", language: $0).components(separatedBy: "%@")[0]
            }
            for alias in aliases where !alias.isEmpty && raw.hasPrefix(alias) {
                let untouchedSuffix = String(raw.dropFirst(alias.count))
                return text(prefix + "%@", language: language, untouchedSuffix)
            }
        }
        return raw
    }

    /// Catalog test gate: each language must contain every key and preserve every placeholder.
    static func validationIssues() -> [String] {
        var issues: [String] = []
        guard let reference = catalogs[.traditionalChinese], !reference.isEmpty else {
            return ["Missing Traditional Chinese catalog"]
        }
        let requiredKeys = Set(reference.keys)
        for language in AppLanguage.allCases {
            guard let catalog = catalogs[language] else {
                issues.append("Missing catalog: \(language.rawValue)")
                continue
            }
            if Set(catalog.keys) != requiredKeys {
                issues.append("Catalog key mismatch: \(language.rawValue)")
            }
            for key in requiredKeys {
                guard let value = catalog[key], !value.isEmpty else {
                    issues.append("Missing value: \(language.rawValue) / \(key)")
                    continue
                }
                if key.components(separatedBy: "%@").count != value.components(separatedBy: "%@").count {
                    issues.append("Placeholder mismatch: \(language.rawValue) / \(key)")
                }
            }
            if catalog["時中"] != "時中" || catalog["Interlude · 時中"] != "Interlude · 時中" {
                issues.append("Brand name changed: \(language.rawValue)")
            }
        }
        return issues
    }

    static var catalogKeyCount: Int { catalogs[.traditionalChinese]?.count ?? 0 }
}
