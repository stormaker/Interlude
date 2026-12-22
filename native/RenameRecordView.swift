import SwiftUI

struct RenameRecordView: View {
    @ObservedObject var model: InterludeModel
    let record: FocusRecord
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name: String
    @ViewState private var error: String? = nil
    @ViewState private var saving = false
    @FocusState private var focused: Bool

    init(model: InterludeModel, record: FocusRecord) {
        self.model = model
        self.record = record
        _name = ViewState(wrappedValue: record.task)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(model.tr("修改專注名稱")).font(.system(size: 18, weight: .medium))
            TextField(model.tr("為這段專注命名"), text: $name)
                .font(.system(size: 14)).textFieldStyle(.roundedBorder).focused($focused)
                .disabled(saving)
            if let error { Text(model.message(error)).font(.system(size: 12)).foregroundStyle(.red) }
            HStack {
                Button(model.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Spacer()
                Button(model.tr(saving ? "儲存中…" : "儲存")) { save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24).frame(width: 340)
        .tint(model.skin.color)
        .preferredColorScheme(model.theme == "night" ? .dark : .light)
        .onAppear { focused = true }
        .interactiveDismissDisabled(saving)
    }
    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 80 else { error = "名稱請輸入 1–80 個字。"; return }
        saving = true
        error = nil
        model.call("rename", ["id": record.id, "name": trimmed, "expected_name": record.task]) { response in
            saving = false
            if let failure = response["error"] as? String { error = failure }
            else { dismiss() }
        }
    }
}
