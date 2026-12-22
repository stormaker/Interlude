import SwiftUI

struct RestReminderView: View {
    @ObservedObject var model: InterludeModel
    private var breakMinutes: Int { (model.settings["break_minutes"] as? NSNumber)?.intValue ?? 5 }
    private var completedMinutes: Int { ((model.timer["active_seconds"] as? NSNumber)?.intValue ?? 0) / 60 }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Interlude").font(.system(size: 16, weight: .semibold))
                Text("時中").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            }.padding(23)
            Spacer()
            IconParkIcon(name: "Sport", size: 48)
                .foregroundStyle(model.skin.color).padding(.bottom, 25)
            Text(model.tr("起身，走兩步。"))
                .font(.system(size: 21, weight: .medium)).padding(.bottom, 13)
            Text(model.recordPendingSave ? model.tr("專注已完成，紀錄待儲存") : model.tr("已紀錄 %@ 分鐘專注", String(completedMinutes)))
                .font(.system(size: 14)).foregroundStyle(.secondary)
            Text(model.tr("抬頭遠眺，活動一下肩頸。"))
                .font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 8)
            Spacer()
            if let error = model.errorMessage {
                Text(model.message(error)).font(.system(size: 12)).foregroundStyle(.red)
                    .multilineTextAlignment(.center).padding(.horizontal, 24).padding(.bottom, 12)
            }
            Button { model.takeBreak() } label: {
                Text(model.tr("開始休息 %@ 分鐘", String(breakMinutes))).font(.system(size: 14, weight: .medium))
                    .frame(width: 220, height: 38)
            }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.startingBreak)
            Button(model.tr("稍後")) { model.restPromptID = nil }
                .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(.secondary).padding(.top, 20)
            Spacer().frame(height: 68)
        }
        .frame(width: 370, height: 590)
        .overlay(alignment: .topLeading) { PanelDragRegion().frame(width: 350, height: 62) }
        .background(model.skin.color.opacity(0.045))
        .background(GlassSurface(level: model.glassLevel, dark: model.theme == "night"))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .preferredColorScheme(model.theme == "night" ? .dark : .light)
        .tint(model.skin.color)
    }
}
