import Foundation
@main enum LocalizationTests {
    static func main() {
        let issues = AppText.validationIssues()
        precondition(issues.isEmpty, issues.joined(separator: "\n"))
        precondition(AppText.catalogKeyCount >= 140)
        precondition(AppLanguage.simplifiedChinese.selfDisplayName == "简体中文")
        precondition(AppLanguage.traditionalChinese.selfDisplayName == "繁體中文")
        precondition(AppLanguage.english.selfDisplayName == "English")
        precondition(AppText.text("專注", language: .simplifiedChinese) == "专注")
        precondition(AppText.text("專注", language: .traditionalChinese) == "專注")
        precondition(AppText.text("專注", language: .english) == "Focus")
        precondition(AppText.text("今日 %@ 輪 · %@ 分鐘", language: .english, "3", "90") == "Today · 3 completed · 90 min")
        let filename = "自訂 %s %@ 名稱.json"
        precondition(AppText.translateMessage("紀錄已匯出至 " + filename, language: .english) == "Records exported to " + filename)
        precondition(AppText.translateMessage("同步檔案過大：/中文/原始.json", language: .english) == "Sync file is too large: /中文/原始.json")
        precondition(AppText.translateMessage("紀錄衝突，雙方已保留，請檢查 任務%@%s", language: .english) == "Record conflict. Both versions were preserved. Check 任務%@%s")
        precondition(AppText.translateMessage("原創任務名稱", language: .english) == "原創任務名稱")
        precondition(AppText.text("時中", language: .simplifiedChinese) == "時中")
        precondition(AppText.translateMessage("已合并到同步文件夹", language: .english) == "Merged into the sync folder")
        precondition(AppText.translateMessage("记录已导出至 中文%@.json", language: .english) == "Records exported to 中文%@.json")
        print("Localization passed: \(AppText.catalogKeyCount) keys × 3 languages; parity, placeholders, brand, user text and path preservation")
    }
}
