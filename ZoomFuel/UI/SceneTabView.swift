import SwiftUI

struct SceneTabView: View {
    @EnvironmentObject private var state: AppState
    @State private var editing: ZoomScene?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("场景").font(Theme.title(24)).foregroundStyle(Theme.text)
                        Text("一条链跑完多步指令，步骤之间自动间隔")
                            .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    Button {
                        editing = ZoomScene(key: "custom-\(Int(Date().timeIntervalSince1970))",
                                            label: "新场景", desc: "自己编排指令与延时", steps: [])
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Theme.cardHi))
                    }
                }

                guardCard

                ForEach(state.scenes) { scene in
                    sceneCard(scene)
                }

                Spacer(minLength: 96)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .sheet(item: $editing) { scene in
            SceneEditorView(scene: scene).environmentObject(state)
        }
    }

    private var guardCard: some View {
        ZoomCard {
            HStack(spacing: 12) {
                Image(systemName: "eye.fill")
                    .font(.system(size: 18))
                    .foregroundStyle((state.vehicle?.sentryOn ?? false) ? Theme.energy : Theme.textTertiary)
                VStack(alignment: .leading, spacing: 2) {
                    Text((state.vehicle?.sentryOn ?? false) ? "哨兵守护中" : "哨兵已关闭")
                        .font(Theme.headline(15)).foregroundStyle(Theme.text)
                    Text("停车守卫 · 灵敏度中")
                        .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                NavigationLink {
                    GuardView().environmentObject(state)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
        }
    }

    private func sceneCard(_ scene: ZoomScene) -> some View {
        let runState = state.sceneRun[scene.key] ?? .idle
        let running: Bool = {
            if case .running = runState { return true }
            return false
        }()

        return ZoomCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(scene.label).font(Theme.headline(16)).foregroundStyle(Theme.text)
                            if scene.builtin {
                                Text("预设")
                                    .font(.system(size: 9))
                                    .foregroundStyle(Theme.textTertiary)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Theme.cardHi))
                            }
                        }
                        Text(scene.desc).font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    Text(runState.text)
                        .font(Theme.caption(11))
                        .foregroundStyle(running ? Theme.warn :
                                            (runState == .done ? Theme.energy : Theme.textTertiary))
                }

                VStack(spacing: 6) {
                    ForEach(Array(scene.steps.indices), id: \.self) { idx in
                        let step = scene.steps[idx]
                        HStack(spacing: 8) {
                            Text("\(idx + 1)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(width: 16)
                            Text(step.title).font(Theme.caption(12)).foregroundStyle(Theme.textSecondary)
                            Spacer()
                            if step.wait > 0 {
                                Text("等 \(step.wait)s")
                                    .font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await state.runScene(scene) }
                    } label: {
                        Text(running ? "执行中…" : "执行")
                    }
                    .buttonStyle(ZoomPrimaryButtonStyle())
                    .disabled(running)

                    Button {
                        editing = scene
                    } label: {
                        Text(scene.builtin ? "另存编辑" : "编辑")
                    }
                    .buttonStyle(ZoomGhostButtonStyle())
                    .frame(width: 96)
                }
            }
        }
    }
}

struct SceneEditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ZoomScene
    @State private var adding = false

    init(scene: ZoomScene) {
        _draft = State(initialValue: scene)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ZoomCard {
                        VStack(spacing: 12) {
                            TextField("场景名称", text: $draft.label)
                                .font(Theme.headline(16))
                                .foregroundStyle(Theme.text)
                            TextField("描述", text: $draft.desc)
                                .font(Theme.body(13))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }

                    SectionHeader(title: "步骤", trailing: "\(draft.steps.count) 步")
                    ForEach($draft.steps) { $step in
                        ZoomCard(padding: 14) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(step.title).font(Theme.headline(14)).foregroundStyle(Theme.text)
                                    Spacer()
                                    Button {
                                        draft.steps.removeAll { $0.id == step.id }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13))
                                            .foregroundStyle(Theme.danger)
                                    }
                                }
                                Text(step.command).font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                                HStack(spacing: 8) {
                                    Text("等待").font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                                    ForEach([0, 3, 10, 30], id: \.self) { s in
                                        Button("\(s)s") { step.wait = s }
                                            .buttonStyle(ZoomChipButtonStyle(active: step.wait == s))
                                            .frame(width: 60)
                                    }
                                }
                                if !step.params.isEmpty {
                                    Text(step.params.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
                                        .font(Theme.caption(10)).foregroundStyle(Theme.textTertiary)
                                }
                            }
                        }
                    }

                    Button("添加步骤") { adding = true }
                        .buttonStyle(ZoomGhostButtonStyle())

                    Button("保存") {
                        if draft.key.hasPrefix("custom") || !draft.builtin {
                            state.saveScene(draft)
                        } else {
                            var copy = draft
                            copy.key = "custom-\(Int(Date().timeIntervalSince1970))"
                            copy.builtin = false
                            state.saveScene(copy)
                        }
                        dismiss()
                    }
                    .buttonStyle(ZoomPrimaryButtonStyle())
                    Spacer(minLength: 30)
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("场景编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }.foregroundStyle(Theme.textSecondary)
                }
            }
            .sheet(isPresented: $adding) {
                StepPicker { cmd, params in
                    draft.steps.append(SceneStep(title: cmd.label, command: cmd.cloud,
                                                 params: params, wait: 3))
                }
            }
        }
    }
}

struct StepPicker: View {
    @Environment(\.dismiss) private var dismiss
    let onPick: (ControlCommand, [String: String]) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(ControlCommand.all.filter { $0.level != .pin && $0.paramHint == nil }) { cmd in
                        Button {
                            onPick(cmd, [:])
                            dismiss()
                        } label: {
                            HStack {
                                Text(cmd.label).font(Theme.body(14)).foregroundStyle(Theme.text)
                                Spacer()
                                Text(cmd.group.rawValue)
                                    .font(Theme.caption(11)).foregroundStyle(Theme.textTertiary)
                            }
                            .padding(.vertical, 12).padding(.horizontal, 14)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                        }
                    }
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("选择指令")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}