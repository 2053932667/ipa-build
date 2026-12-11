import SwiftUI
import UIKit

/// 「全部车控」里的近场蓝牙卡片。协议层是 APK 的数字钥匙栈，
/// 但 iOS 拿不到车端 MAC，所以这里是「搜索 FFF5 广播 → 手动点选车辆」。
@MainActor
struct BlePanel: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var ble = BleControl.shared
    @State private var showLog = false
    @State private var errorText = ""

    private var hasKey: Bool {
        DkKeyStore.shared.hasMaterial(carId: state.creds.carId)
    }

    var body: some View {
        ZoomCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                header
                stateRow
                actionRow
                if !ble.peers.isEmpty { peerList }
                if ble.ready { quickRow }
                Toggle("云端指令优先走蓝牙", isOn: $state.blePreferred)
                    .font(Theme.caption(11))
                    .tint(Theme.accent)
                if !errorText.isEmpty {
                    Text(errorText)
                        .font(Theme.caption(11))
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                footer
            }
        }
        .sheet(isPresented: $showLog) {
            BleLogSheet().environmentObject(state)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .foregroundStyle(Theme.accent)
            Text("蓝牙近场控车").font(Theme.headline(16)).foregroundStyle(Theme.text)
            Spacer()
            Text(ble.ready ? "已认证" : "数字钥匙")
                .font(Theme.caption(10))
                .foregroundStyle(ble.ready ? Theme.energy : Theme.textTertiary)
        }
    }

    private var stateRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(ble.ready ? Theme.energy : (isFailed ? Theme.danger : Theme.textTertiary))
                    .frame(width: 7, height: 7)
                Text(ble.linkState.text).font(Theme.body(13)).foregroundStyle(Theme.text)
                Spacer()
                if !ble.keyMac.isEmpty {
                    Text(ble.keyMac).font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                }
            }
            Text(ble.authText).font(Theme.caption(11)).foregroundStyle(Theme.textSecondary)
        }
    }

    private var isFailed: Bool {
        if case .failed = ble.linkState { return true }
        return false
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            BlePillButton(title: hasKey ? "搜索车辆" : "下载钥匙", tint: Theme.accent) {
                Task { await start() }
            }
            // 清后台后连不上时，一键把蓝牙栈整个重建（iOS 的 BLE 栈偶尔会卡在旧连接上）
            BlePillButton(title: "重置蓝牙", tint: Theme.textSecondary, filled: false) {
                ble.resetBluetooth()
            }
            BlePillButton(title: "断开", tint: Theme.textSecondary, filled: false) {
                ble.disconnect()
            }
            BlePillButton(title: "日志", tint: Theme.textSecondary, filled: false) {
                showLog = true
            }
        }
    }

    private var peerList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(ble.peers) { peer in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(peer.name).font(Theme.body(13)).foregroundStyle(Theme.text)
                        Text("\(peer.rssi) dBm").font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    Button("连接") { ble.connect(peer) }
                        .font(Theme.caption(12))
                        .foregroundStyle(Theme.accent)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.cardHi))
    }

    private var quickRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("近场快控（不需要网络）")
                .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
            HStack(spacing: 8) {
                quick((state.vehicle?.doorsLocked == false) ? "锁车" : "解锁",
                      (state.vehicle?.doorsLocked == false) ? "lockCar" : "unlockCar")
                quick("开尾门", "openTrunk")
                quick("寻车", "searchCar")
            }
        }
    }

    private func quick(_ title: String, _ name: String) -> some View {
        Button {
            Task { await state.blePerform(name, label: title) }
        } label: {
            Text(title)
                .font(Theme.caption(12))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.cardHi))
        }
        .disabled(ble.busy)
    }

    private var footer: some View {
        HStack {
            Text(hasKey ? "钥匙在本机 · 离线次数 \(ble.offlineLeft)"
                        : "本机还没有数字钥匙，先下载")
                .font(Theme.caption(10))
                .foregroundStyle(hasKey && ble.offlineLeft <= 10 ? Theme.warn : Theme.textTertiary)
            Spacer()
            if ble.savedPeerAvailable {
                Button("重连上次车辆") { ble.reconnectSaved() }
                    .font(Theme.caption(11))
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    private func start() async {
        errorText = ""
        if !hasKey {
            let err = await ble.prepareKey(token: state.creds.carToken,
                                           carId: state.creds.carId,
                                           userId: state.dkUserId)
            if let err {
                errorText = err
                return
            }
        }
        // 走自动接管：有记忆车辆先直连，没有就扫描，掉线后还会自己重扫
        await ble.autoStart(token: state.creds.carToken,
                            carId: state.creds.carId,
                            userId: state.dkUserId)
    }
}

/// 首页点「连接」弹出的蓝牙面板：复用全部车控那张卡，外面套一层标题和关闭
@MainActor
struct BleSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    BlePanel().environmentObject(state)
                    Text("iOS 拿不到车端 MAC，只能在列表里点选车辆；选过一次会记住，下次进首页自动重连。车机休眠时第一次搜索可能搜不到，解锁车门或上车后重试即可。")
                        .font(Theme.caption(10))
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("蓝牙控车")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }.foregroundStyle(Theme.accent)
                }
            }
        }
    }
}

/// 诊断日志：帧收发 + 状态 + 认证结果，出问题时整段复制给后端排查。
@MainActor
struct BleLogSheet: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var ble = BleControl.shared
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(ble.logText.isEmpty ? "还没有日志。先连接车辆试试。" : ble.logText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .screenBackground()
            .navigationTitle("蓝牙诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清空") { ble.clearLog() }.foregroundStyle(Theme.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(copied ? "已复制" : "复制") {
                        UIPasteboard.general.string = ble.logText
                        copied = true
                    }
                    .foregroundStyle(Theme.accent)
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button("关闭") { dismiss() }
                    .font(Theme.headline(15))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(Theme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .padding(16)
            }
        }
    }
}

/// 轻量胶囊按钮
struct BlePillButton: View {
    let title: String
    var tint: Color = Theme.accent
    var filled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.caption(12))
                .foregroundStyle(filled ? .white : Theme.textSecondary)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(filled ? tint : Theme.cardHi)
                )
        }
    }
}
