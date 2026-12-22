import SwiftUI
import UIKit

// MARK: - 车辆健康

struct HealthView: View {
    @EnvironmentObject private var state: AppState

    private var v: VehicleSnapshot? { state.vehicle }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                banner
                faultCard
                tyreCard
                batteryCard
                Spacer(minLength: 24)
            }
            .padding(16)
        }
        .refreshable { await state.refreshVehicle() }
        .screenBackground()
        .navigationTitle("车辆健康")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SpacerButton(busy: state.syncing) {
                    Task { await state.refreshVehicle() }
                }
            }
        }
    }

    // MARK: - 报警位概览（对应官方「报警位 · 20 项全部正常」）

    private var banner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill((v?.healthy ?? true) ? Theme.energy : Theme.warn)
                    .frame(width: 8, height: 8)
                Text(alarmTitle)
                    .font(Theme.headline(17))
                    .foregroundStyle(Theme.text)
                Spacer()
            }
            Text(syncLine)
                .font(Theme.caption(10))
                .foregroundStyle(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var alarmTitle: String {
        guard let v else { return "报警位 · 还没有同步" }
        if v.healthy { return "报警位 · 全部正常" }
        return "报警位 · 有告警（等级 \(v.maxAlarmLevel)）"
    }

    private var syncLine: String {
        guard let d = state.lastSync else { return "下拉刷新同步车况" }
        return "同步于 " + d.formatted(date: .omitted, time: .shortened)
    }

    // MARK: - 故障码

    private var faultCard: some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 0) {
                Text("故障码").font(Theme.headline(14)).foregroundStyle(Theme.textSecondary)
                    .padding(.bottom, 4)
                row("动力电池", faultText)
                row("驱动电机", faultText)
                row("发动机", faultText)
                row("其他", faultText)
                Text("car/data 没有分系统的 DTC 字段，这里按服务端 maxAlarmLevel 判断：0 = 正常。")
                    .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                    .padding(.top, 6)
            }
        }
    }

    private var faultText: String {
        guard let v else { return "—" }
        return v.maxAlarmLevel == 0 ? "正常" : "告警 Lv\(v.maxAlarmLevel)"
    }

    // MARK: - 胎压

    private var tyreCard: some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("胎压").font(Theme.headline(14)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    if v?.tyreAlarm == true {
                        Text("偏低").font(Theme.caption(11)).foregroundStyle(Theme.danger)
                    }
                }
                .padding(.bottom, 4)
                tyreRow("左前", 0)
                tyreRow("右前", 1)
                tyreRow("左后", 2)
                tyreRow("右后", 3)
                Text("单位 kPa，低于 200 判为偏低（与 APK 阈值一致）")
                    .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                    .padding(.top, 6)
            }
        }
    }

    private func tyreRow(_ name: String, _ idx: Int) -> some View {
        let p = (v?.tyrePressures.count ?? 0) > idx ? v!.tyrePressures[idx] : 0
        return HStack {
            Text(name).font(Theme.body(15)).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(p > 0 ? "\(Int(p)) kPa" : "—")
                .font(Theme.body(15))
                .foregroundStyle(p > 0 && p < 200 ? Theme.danger : Theme.text)
        }
        .padding(.vertical, 8)
    }

    // MARK: - 动力电池组

    private var batteryCard: some View {
        ZoomCard {
            VStack(alignment: .leading, spacing: 0) {
                Text("动力电池组").font(Theme.headline(14)).foregroundStyle(Theme.textSecondary)
                    .padding(.bottom, 4)
                if let v {
                    row("单体压差", v.cellVoltages.isEmpty ? "—" : "\(v.cellDeltaMV) mV")
                    row("单体电压", v.cellVoltageText + (v.cellVoltages.isEmpty ? "" : "（\(v.cellVoltages.count) 串）"))
                    row("电芯温度", v.probeTempText)
                    row("绝缘电阻", v.insulation > 0 ? String(format: "%.0f kΩ", v.insulation) : "—")
                    row("总电压", v.packVoltage > 0 ? String(format: "%.1f V", v.packVoltage) : "—")
                    row("总电流", v.packCurrent > 0 ? String(format: "%.1f A", v.packCurrent) : "—")
                    row("低压蓄电池", v.lowVoltageBattery > 0 ? String(format: "%.1f V", v.lowVoltageBattery) : "—")
                } else {
                    Text("还没有同步车况").font(Theme.body(14)).foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(Theme.body(15)).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value).font(Theme.body(15)).foregroundStyle(Theme.text)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 8)
    }
}

/// 右上角圆形刷新按钮，忙时转圈
struct SpacerButton: View {
    var busy: Bool
    let action: () -> Void

    var body: some View {
        Button {
            guard !busy else { return }
            action()
        } label: {
            ZStack {
                if busy {
                    ProgressView().progressViewStyle(.circular)
                        .tint(Theme.accent).scaleEffect(0.8)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .frame(width: 30, height: 30)
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}

// MARK: - 会员日

struct MemberDayView: View {
    @EnvironmentObject private var state: AppState
    @State private var items: [CommunityService.Activity] = []
    @State private var loading = false
    @State private var detail: CommunityService.Activity?
    @State private var loadError: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if loading {
                    ProgressView().tint(Theme.accent).padding(.top, 40)
                } else if let loadError {
                    Text(loadError).font(Theme.caption(12)).foregroundStyle(Theme.danger)
                } else if items.isEmpty {
                    Text("暂时没有会员日活动").font(Theme.body(14)).foregroundStyle(Theme.textTertiary)
                        .padding(.top, 40)
                } else {
                    ForEach(items) { a in
                        Button { detail = a } label: {
                            ZoomCard {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(a.name).font(Theme.headline(15)).foregroundStyle(Theme.text)
                                    if !a.period.isEmpty {
                                        Text(a.period).font(Theme.caption(11))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 30)
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("会员日")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(item: $detail) { a in
            ActivityDetailView(activity: a).environmentObject(state)
        }
    }

    private func load() async {
        loading = true; defer { loading = false }
        do { items = try await state.community.activities() }
        catch let e { loadError = "加载失败：\(e.localizedDescription)" }
    }
}

/// 报名字段：key 是提交时的字段名，title 是展示名
struct ActivityField: Identifiable {
    let id: String
    let title: String
}

struct ActivityDetailView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let activity: CommunityService.Activity
    @State private var raw: JSONObject = [:]
    @State private var loading = true
    @State private var fields: [ActivityField] = []
    @State private var values: [String: String] = [:]
    @State private var enrolling = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(activity.name).font(Theme.title(20)).foregroundStyle(Theme.text)
                    if !activity.period.isEmpty {
                        Text(activity.period).font(Theme.caption(12)).foregroundStyle(Theme.textTertiary)
                    }
                    if loading {
                        ProgressView().tint(Theme.accent)
                    } else if raw.isEmpty {
                        Text("详情为空").font(Theme.body(14)).foregroundStyle(Theme.textTertiary)
                    } else {
                        ForEach(raw.keys.sorted(), id: \.self) { k in
                            if let s = raw.str(k), !s.isEmpty {
                                HStack(alignment: .top, spacing: 10) {
                                    Text(k).font(Theme.caption(11))
                                        .foregroundStyle(Theme.textTertiary)
                                        .frame(width: 96, alignment: .leading)
                                    Text(s).font(Theme.body(13)).foregroundStyle(Theme.text)
                                }
                            }
                        }
                    }
                    Text("报名字段随活动变化（fieldName/id/jsonName/jsonFlag/fieldValue），APK 也是运行时取表单。下面能自动识别就给你填，识别不到就到官方 App 报名。")
                        .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                        .padding(.top, 8)

                    if !fields.isEmpty {
                        ZoomCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("报名信息").font(Theme.headline(15)).foregroundStyle(Theme.text)
                                ForEach(fields) { f in
                                    HStack(spacing: 8) {
                                        Text(f.title).font(Theme.caption(12))
                                            .foregroundStyle(Theme.textSecondary)
                                            .frame(width: 88, alignment: .leading)
                                        TextField(f.title, text: Binding(
                                            get: { values[f.id] ?? "" },
                                            set: { values[f.id] = $0 }
                                        ))
                                        .font(Theme.body(13))
                                        .foregroundStyle(Theme.text)
                                        .padding(.horizontal, 10)
                                        .frame(height: 38)
                                        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.cardHi))
                                    }
                                }
                                Button(enrolling ? "提交中…" : "提交报名") { enroll() }
                                    .buttonStyle(ZoomPrimaryButtonStyle())
                                    .disabled(enrolling || fields.contains { (values[$0.id] ?? "").isEmpty })
                            }
                        }
                    }
                    Spacer(minLength: 20)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("活动详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
            .task {
                raw = (try? await state.community.activityDetail(id: activity.id)) ?? [:]
                parseFields()
                loading = false
            }
        }
    }

    /// 从详情里抠出报名表单：找 fieldList / formFields / entryFields 这类数组
    private func parseFields() {
        let candidates = ["fieldList", "formFields", "entryFields", "fields", "activityFields"]
        var rows: [JSONObject] = []
        for k in candidates {
            if let arr = raw[k] as? [JSONObject], !arr.isEmpty { rows = arr; break }
            if let d = raw[k] as? JSONObject, let arr = d["records"] as? [JSONObject], !arr.isEmpty {
                rows = arr; break
            }
        }
        var list: [ActivityField] = []
        for row in rows {
            let key = row.str("jsonName") ?? row.str("fieldName") ?? row.str("name") ?? ""
            guard !key.isEmpty else { continue }
            let title = row.str("fieldTitle") ?? row.str("label") ?? row.str("showName") ?? key
            let preset = row.str("fieldValue") ?? row.str("defaultValue") ?? ""
            if !preset.isEmpty { values[key] = preset }
            list.append(ActivityField(id: key, title: title))
        }
        fields = list
    }

    private func enroll() {
        enrolling = true
        Task { @MainActor in
            defer { enrolling = false }
            do {
                let msg = try await state.community.enroll(activityId: activity.id, fields: values)
                state.show(msg, ok: true)
            } catch {
                state.show("报名失败：\(error.localizedDescription)", ok: false)
            }
        }
    }
}

// MARK: - OTA

struct OtaView: View {
    @EnvironmentObject private var state: AppState
    @State private var loading = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ZoomCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("当前版本").font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                        Text(state.ota?.currentVersion ?? "-")
                            .font(Theme.number(20)).foregroundStyle(Theme.text)
                        Divider().overlay(Theme.stroke)
                        HStack {
                            Text("状态").font(Theme.caption(12)).foregroundStyle(Theme.textTertiary)
                            Spacer()
                            Text(statusText).font(Theme.caption(13))
                                .foregroundStyle((state.ota?.status ?? 0) == 1 ? Theme.warn : Theme.energy)
                        }
                        HStack {
                            Text("包大小").font(Theme.caption(12)).foregroundStyle(Theme.textTertiary)
                            Spacer()
                            Text(state.ota?.fileSize ?? "-").font(Theme.caption(13)).foregroundStyle(Theme.text)
                        }
                    }
                }
                if (state.ota?.status ?? 0) == 1 || (state.ota?.progress ?? -1) >= 0 {
                    ZoomCard {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("升级进度").font(Theme.headline(15)).foregroundStyle(Theme.text)
                                Spacer()
                                if state.ota?.taskId.isEmpty == false {
                                    Button("刷新") {
                                        Task { await state.refreshOtaProgress() }
                                    }
                                    .font(Theme.caption(11))
                                    .foregroundStyle(Theme.accent)
                                }
                            }
                            if let p = state.ota?.progress, p >= 0 {
                                ProgressView(value: Double(min(100, p)), total: 100)
                                    .tint(Theme.energy)
                                Text("\(p)%").font(Theme.number(18)).foregroundStyle(Theme.text)
                            } else {
                                Text(state.ota?.taskId.isEmpty == false
                                     ? "还没有拿到进度，点刷新查一次（需车机正在下载）"
                                     : "云端没有升级任务号，查不到进度")
                                    .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                            }
                            Text("升级包要在车机上完成下载与安装（车辆需驻车、电量充足）。云端只能查进度，不能代替车机安装。")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                Button(loading ? "检查中…" : "检查更新") {
                    loading = true
                    Task { await state.loadOta(); loading = false }
                }
                .buttonStyle(ZoomPrimaryButtonStyle())
                Spacer(minLength: 30)
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("系统升级")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var statusText: String {
        switch state.ota?.status ?? 0 {
        case 1: return "有新版本"
        case 2: return "下载中"
        case 3: return "升级中"
        default: return "已是最新"
        }
    }
}

// MARK: - 驾驶指南

struct ManualView: View {
    @EnvironmentObject private var state: AppState
    @State private var docs: [VehicleService.ManualDoc] = []
    @State private var loading = true
    @State private var keyword = ""

    private var filtered: [VehicleService.ManualDoc] {
        keyword.isEmpty ? docs : docs.filter { $0.name.contains(keyword) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                TextField("", text: $keyword, prompt: Text("搜索章节").foregroundColor(Theme.textTertiary))
                    .font(Theme.body(14))
                    .padding(.horizontal, 14).frame(height: 42)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                    .padding(.bottom, 4)

                if loading {
                    ProgressView().tint(Theme.accent).padding(.top, 30)
                } else {
                    ForEach(filtered) { doc in
                        Link(destination: doc.url) {
                            ZoomCard(padding: 14) {
                                HStack {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(Theme.accent)
                                    Text(doc.name).font(Theme.body(14)).foregroundStyle(Theme.text)
                                        .lineLimit(2)
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                                }
                            }
                        }
                    }
                }
                Spacer(minLength: 30)
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("驾驶指南")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            docs = await state.manuals()
            loading = false
        }
    }
}

// MARK: - 行程与月报

struct ReportView: View {
    @EnvironmentObject private var state: AppState
    private var v: VehicleSnapshot? { state.vehicle }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ZoomCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("总里程").font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                        Text(String(format: "%.1f km", v?.odometer ?? 0))
                            .font(Theme.number(28)).foregroundStyle(Theme.text)
                        HStack(spacing: 8) {
                            StatPill(label: "纯电续航", value: "\(v?.evRange ?? 0)km", tint: Theme.energy)
                            StatPill(label: "油续航", value: "\(v?.fuelRange ?? 0)km", tint: Theme.fuel)
                        }
                    }
                }
                ZoomCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("本月用车").font(Theme.headline(15)).foregroundStyle(Theme.text)
                        HStack(spacing: 8) {
                            StatPill(label: "里程",
                                     value: String(format: "%.1f km", state.tripsThisMonth.km),
                                     tint: Theme.energy)
                            StatPill(label: "次数", value: "\(state.tripsThisMonth.count) 次")
                            StatPill(label: "电耗", value: String(format: "%.0f kWh", state.tripsThisMonth.kwh))
                        }
                        if state.trips.isEmpty {
                            Text("行程按每次同步车况的总里程增量本地累积（和 APK 的本地记录同口径），攒到第一条后这里会逐条列出。")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                NavigationLink { TripsView().environmentObject(state) } label: {
                    ZoomCard(padding: 4) {
                        ZoomListRow(icon: "list.bullet.rectangle", title: "行程明细",
                                    subtitle: "逐条里程 · SOC 变化 · 电耗", showsChevron: true)
                    }
                }
                ZoomCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("里程口径提醒").font(Theme.headline(15)).foregroundStyle(Theme.text)
                        Text("实测 status 里 engineRunMileage 反而大于 totalOdometer，两个里程口径不一致；本页统一按 totalOdometer 计。")
                            .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer(minLength: 30)
            }
            .padding(16)
        }
        .screenBackground()
        .navigationTitle("行程与月报")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 设置

struct SettingsView: View {
    @State private var pinInput = ""
    @EnvironmentObject private var state: AppState
    @State private var showLogout = false
    @State private var diag = WidgetBridge.Diagnosis()

    /// 装完能一眼看出是不是新包
    static let buildTag = "r58 · 1222 预约空调参数不丢 + 原文回执"

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private var creds: Credentials { state.creds }

    private var widgetStatusLine: String {
        guard diag.updatedAt > .distantPast else { return "还没有写入过数据" }
        let lock: String
        if diag.locked == true { lock = "已锁" }
        else if diag.locked == false { lock = "未锁" }
        else { lock = "锁状态未知" }
        return "最后写入：\(Self.fmt.string(from: diag.updatedAt))　电量 \(diag.soc)%　\(lock)"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ZoomCard(padding: 4) {
                    VStack(spacing: 0) {
                        ZoomListRow(icon: "iphone", title: "设备号", value: creds.deviceId, showsChevron: false)
                        Divider().overlay(Theme.stroke).padding(.leading, 52)
                        ZoomListRow(icon: "number", title: "carId",
                                    value: String(creds.carId.prefix(8)) + "…", showsChevron: false)
                        Divider().overlay(Theme.stroke).padding(.leading, 52)
                        ZoomListRow(icon: "person", title: "账号", value: creds.phone, showsChevron: false)
                    }
                }

                // 小组件读不到数据时，先看这张卡：App Group 不通 = 系统层面就没共享成功
                ZoomCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("桌面小组件").font(Theme.headline(14)).foregroundStyle(Theme.text)
                            Spacer()
                            Text(diag.groupAvailable ? "App Group 正常" : "App Group 未生效")
                                .font(Theme.caption(11))
                                .foregroundStyle(diag.groupAvailable ? Theme.energy : Theme.danger)
                        }
                        Text(widgetStatusLine)
                            .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                        if !diag.groupAvailable {
                            Text("签名没带上 App Groups 权限（免费账号不支持），小组件读不到车况。要让小组件显示数据必须用付费开发者账号重签。")
                                .font(Theme.caption(11)).foregroundStyle(Theme.danger)
                        } else if !diag.canControl {
                            Text("共享已通，但还没带上控车凭据。回首页下拉同步一次即可。")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                        }
                        HStack(spacing: 10) {
                            Button {
                                state.publishWidgetFromCache()
                                state.reloadWidgets()
                                diag = WidgetBridge.diagnose()
                            } label: {
                                Text("写入并刷新小组件").font(Theme.caption(12))
                            }
                            Button {
                                diag = WidgetBridge.diagnose()
                            } label: {
                                Text("重新检测").font(Theme.caption(12)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }

                ZoomCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("中转服务器").font(Theme.headline(14)).foregroundStyle(Theme.text)
                            Spacer()
                            Text(state.relayLog.isEmpty ? "未推送" : state.relayLog)
                                .font(Theme.caption(11))
                                .foregroundStyle(state.relayLog.contains("连不上") ? Theme.danger : Theme.textSecondary)
                                .lineLimit(1)
                        }
                        Text(Relay.base)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                            .textSelection(.enabled)
                        Text(state.relayLast.map { "上次推送：\(Self.fmt.string(from: $0))" } ?? "桌面小组件从这里取车况，App 每次同步后自动推送")
                            .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                        Text("共享证书没有 App Groups 权限时，小组件就靠这台服务器显示车况和发指令；服务器不可达会自动回落本机直连。")
                            .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                        HStack(spacing: 10) {
                            Button {
                                state.pushRelayNow()
                            } label: {
                                Text("立即推送车况").font(Theme.caption(12))
                            }
                            Button {
                                state.reloadWidgets()
                            } label: {
                                Text("刷新小组件").font(Theme.caption(12)).foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                }

                ZoomCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("设备号说明").font(Theme.headline(14)).foregroundStyle(Theme.text)
                        Text("服务端按 deviceId 认「这台设备是不是常用设备」。Python 脚本那台 PC 的号已经登记过、实车跑通了，所以这里默认沿用同一个号，服务端就不会再把它当新设备来验证/要控车码。")
                            .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                        Button {
                            DeviceIdentity.useParityId()
                            state.resetDeviceId()
                        } label: {
                            Text(creds.deviceId == DeviceIdentity.parityId ? "已与 Python 设备号一致" : "对齐到 Python 设备号")
                                .font(Theme.caption(12))
                                .foregroundStyle(creds.deviceId == DeviceIdentity.parityId ? Theme.textTertiary : Theme.accent)
                        }
                        .disabled(creds.deviceId == DeviceIdentity.parityId)
                    }
                }

                if !state.lastSyncDebug.isEmpty || state.lastSyncFailedAt != nil {
                    ZoomCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("车况同步诊断").font(Theme.headline(14)).foregroundStyle(Theme.text)
                            Text("上次成功：\(state.lastSync.map { Self.fmt.string(from: $0) } ?? "从未")")
                                .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                            if !state.lastSyncDebug.isEmpty {
                                Text(state.lastSyncDebug)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Theme.danger)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text("这段是 NSURLError 的 domain + code；成功刷新一次会自动清空。")
                                .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                            Divider().overlay(Theme.stroke).padding(.vertical, 4)
                            Text("字段自检：\(state.vehicle?.fieldAudit ?? "还没同步过车况")")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Theme.textSecondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

                if !state.lastRawStatus.isEmpty {
                    ZoomCard {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("车况原始数据").font(Theme.headline(14)).foregroundStyle(Theme.text)
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = state.lastRawStatus
                                    state.show("原始 JSON 已复制到剪贴板", ok: true)
                                } label: {
                                    Text("复制全部")
                                        .font(Theme.caption(11))
                                        .foregroundStyle(Theme.accent)
                                }
                                .buttonStyle(.plain)
                            }
                            Text(state.lastRawMeta)
                                .font(Theme.caption(10))
                                .foregroundStyle(Theme.textTertiary)
                            ScrollView {
                                Text(state.lastRawStatus)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(Theme.textSecondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 300)
                            Text("这是 /app-third/api/car/data 的 data 段原文（不含 token），下拉刷新一次就更新。")
                                .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                }

                if !state.lastControlDebug.isEmpty {
                    ZoomCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("最近一次车控原始返回").font(Theme.headline(14)).foregroundStyle(Theme.text)
                            Text(state.lastControlDebug)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Theme.textSecondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text("把这段发给开发者，一眼能看出是设备没登记、控车码没设，还是别的问题。")
                                .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                }

                ZoomCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("控车密码").font(Theme.headline(14)).foregroundStyle(Theme.text)
                            Spacer()
                            Text(PinVault.hasPin ? "已记住 6 位" : "未记住")
                                .font(Theme.caption(12))
                                .foregroundStyle(PinVault.hasPin ? Theme.accent : Theme.textTertiary)
                        }
                        Text("服务端对涉车指令会要控车密码（就是官方 App 里的控车码）。第一次输入成功后本机记住，后面自动带上，不再打断你。密码只存在 Keychain，重装不丢。")
                            .font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
                        HStack(spacing: 8) {
                            TextField("输入 6 位控车码", text: $pinInput)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .font(Theme.caption(13))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(RoundedRectangle(cornerRadius: 9).fill(Theme.cardHi))
                                .foregroundStyle(Theme.text)
                            Button("保存并同步") {
                                let v = pinInput.trimmingCharacters(in: .whitespaces)
                                guard v.count >= 4 else {
                                    state.show("控车码至少 4 位", ok: false)
                                    return
                                }
                                PinVault.save(v)
                                pinInput = ""
                                state.pushRelayNow()
                                state.show("控车码已保存，组件控车时服务端会带上", ok: true)
                            }
                            .font(Theme.caption(12))
                            .foregroundStyle(Theme.accent)
                            .disabled(pinInput.trimmingCharacters(in: .whitespaces).count < 4)
                        }
                        if PinVault.hasPin {
                            Button("清除已记住的控车密码") {
                                PinVault.clear()
                                state.show("已清除，下次需要重新输入", ok: true)
                            }
                            .font(Theme.caption(12))
                            .foregroundStyle(Theme.danger)
                        }
                    }
                }

                Button("退出登录") { showLogout = true }
                    .buttonStyle(ZoomGhostButtonStyle(tint: Theme.danger))

                Text("ZoomFuel \(Self.buildTag)")
                    .font(Theme.caption(11))
                    .foregroundStyle(Theme.textTertiary)

                Spacer(minLength: 30)
            }
            .padding(16)
        }
        .screenBackground()
        .task { diag = WidgetBridge.diagnose() }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .alert("退出登录？", isPresented: $showLogout) {
            Button("退出", role: .destructive) { state.logout() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本地会话会被清空，车辆 token 需要重新登录获取。")
        }
    }
}