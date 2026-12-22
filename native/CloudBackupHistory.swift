import Foundation
import SwiftUI

struct CloudBackupEntry: Identifiable {
    let id: String
    let path: String
    let created: Date
    let count: Int
    init?(_ raw: [String: Any]) {
        guard let id = raw["id"] as? String, let path = raw["path"] as? String,
              let timestamp = raw["created_at"] as? String else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: timestamp) ?? ISO8601DateFormatter().date(from: timestamp) else { return nil }
        self.id = id; self.path = path; created = date
        count = (raw["session_count"] as? NSNumber)?.intValue ?? 0
    }
    func uploadState() -> String {
        do {
            let values = try URL(fileURLWithPath: path).resourceValues(forKeys: [
                .isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey])
            if values.ubiquitousItemUploadingError != nil { return "iCloud 上傳失敗" }
            guard values.isUbiquitousItem == true else { return "已存至同步資料夾" }
            if values.ubiquitousItemIsUploaded == true { return "已上傳 iCloud" }
            if values.ubiquitousItemIsUploading == true { return "正在上傳 iCloud" }
            return "等待 iCloud 上傳"
        } catch { return "無法確認 iCloud 狀態" }
    }
}

struct CloudBackupHistoryView: View {
    @ObservedObject var model: InterludeModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.tr("完整備份"))
            Text(model.tr("每 30 分鐘自動備份，保留最近 5 份。"))
                .font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                Button(model.tr(model.backupPending ? "備份中…" : "立即備份")) { model.backup(force: true) }
                    .disabled(model.backupPending || model.settings["sync_folder"] as? String == nil)
                Button(model.tr("開啟備份資料夾")) { model.revealBackupFolder() }
                    .disabled(model.settings["sync_folder"] as? String == nil)
            }.controlSize(.regular)
            if !model.backupStatus.isEmpty {
                Text(model.message(model.backupStatus)).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if model.backups.isEmpty {
                Text(model.tr("尚無備份")).font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(model.backups.prefix(5)) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(entry.created.formatted(.dateTime.month().day().hour().minute().locale(model.language.locale)))
                            Spacer()
                            Text(model.tr("含 %@ 筆紀錄", String(entry.count))).foregroundStyle(.secondary)
                        }
                        Text(model.tr(model.backupUploadStates[entry.id] ?? "無法確認 iCloud 狀態"))
                            .foregroundStyle(.secondary)
                    }.font(.system(size: 12))
                    Divider().opacity(0.4)
                }
            }
        }.onAppear { model.refreshBackupInventory() }
    }
}
