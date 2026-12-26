import SwiftUI

struct IngestView: View {
    @ObservedObject var model: IngestModel

    private let background = Color(red: 0.075, green: 0.088, blue: 0.112)
    private let sidebar = Color(red: 0.098, green: 0.116, blue: 0.145)
    private let accent = Color(red: 0.46, green: 0.89, blue: 0.76)
    private let subtle = Color.white.opacity(0.075)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sources
                    .frame(width: 224)
                    .background(sidebar)
                Divider()
                VStack(spacing: 0) {
                    ScrollView {
                        form
                            .padding(25)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    footer
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 760, minHeight: 566)
        .background(background)
        .tint(accent)
    }

    private var header: some View {
        HStack(spacing: 13) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Offload Deck")
                    .font(.system(size: 22, weight: .semibold))
                Text("相機素材匯入")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(model.running ? "正在匯入" : "記憶卡監聽中")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 23)
        .padding(.top, 36)
        .padding(.bottom, 19)
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("來源")
                    .font(.headline)
                Spacer()
                Button {
                    model.scanMounted()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("重新掃描記憶卡")
                .help("重新掃描已連接的記憶卡")
                .disabled(model.running)
            }
            .padding(.horizontal, 4)

            if model.scans > 0 {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在掃描來源").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }

            if model.cards.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "sdcard")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text("等待記憶卡")
                        .font(.subheadline.weight(.semibold))
                    Text("插入 Sony 或 DJI Pocket 的記憶卡，也可以手動選擇來源。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(4)
                .padding(.top, 12)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.cards) { card in
                            cardRow(card)
                        }
                    }
                }
            }

            Button {
                model.chooseSource()
            } label: {
                Label("選擇來源", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .disabled(model.running)
        }
        .padding(15)
        .padding(.top, 4)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func cardRow(_ card: CameraCard) -> some View {
        let selected = card.id == model.selectedID
        let cameras = card.detectedCameras.joined(separator: "、")
        return Button {
            model.select(card.id)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: card.manual ? "folder" : "sdcard")
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? accent : .secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(cameras.isEmpty ? "型號待確認" : cameras)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Text(card.name)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(9)
            .background(selected ? accent.opacity(0.12) : subtle, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? accent.opacity(0.30) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.running)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("備份設定")
                .font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: 15) {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("專案名稱").font(.subheadline.weight(.medium))
                        TextField("例如：品牌形象拍攝", text: $model.project)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.large)
                            .accessibilityLabel("專案名稱")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("專案日期").font(.subheadline.weight(.medium))
                        DatePicker("專案日期", selection: $model.date, displayedComponents: .date)
                            .labelsHidden()
                            .controlSize(.large)
                            .environment(\.locale, Locale(identifier: "zh_TW"))
                            .fixedSize()
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("備份目的地").font(.subheadline.weight(.medium))
                    HStack(spacing: 9) {
                        Image(systemName: "externaldrive")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(model.target?.displayPath ?? "選擇外接硬碟或母資料夾")
                            .font(.callout)
                            .foregroundStyle(model.target == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(model.target?.displayPath ?? "選擇外接硬碟或母資料夾")
                        Spacer(minLength: 0)
                        Button(model.target == nil ? "選擇…" : "更改…", action: model.chooseTarget)
                            .accessibilityLabel("選擇備份目的地")
                    }
                    .padding(8)
                    .background(subtle, in: RoundedRectangle(cornerRadius: 7))
                }

                Toggle("建立機身名稱子資料夾", isOn: $model.createCameraFolders)
                    .toggleStyle(.checkbox)
                    .font(.callout)

                Label(model.folder, systemImage: "folder")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(accent)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .accessibilityLabel("專案資料夾 \(model.folder)")
            }
            .disabled(model.running)

            Divider()

            if let card = model.card {
                cameraSettings(card)
                    .disabled(model.running)
            }

            if let issue = model.issue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color(red: 1, green: 0.72, blue: 0.50))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }
            if let completion = model.completion {
                let result = completion.result
                VStack(alignment: .leading, spacing: 9) {
                    Label("匯入完成，完整性驗證通過", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(accent)
                        .font(.subheadline.weight(.semibold))
                    let batch = result.batch > 1 ? " · 批次 \(result.batch)" : ""
                    Text("已複製 \(result.copied) 個 · 已有相同檔案 \(result.duplicates) 個\(batch)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Label("總耗時 \(ImportTiming.display(completion.elapsed))", systemImage: "clock")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                    Button("在 Finder 顯示專案", action: model.openProject)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func cameraSettings(_ card: CameraCard) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("相機與素材").font(.headline)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: card.totalBytes, countStyle: .file))
                    .font(.system(.callout, design: .monospaced).weight(.medium))
            }
            Text(MediaKind.allCases.map { "\($0.rawValue) \(card.count($0))" }.joined(separator: "  ·  "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            if !card.detectedCameras.isEmpty {
                Text(card.detectedCameras.joined(separator: "、"))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(accent)
            }

            if model.createCameraFolders && !card.detectedCameras.isEmpty {
                Toggle("以指定名稱匯入整張卡", isOn: $model.overrideCamera)
                    .toggleStyle(.checkbox)
                    .font(.callout)
            }

            if model.createCameraFolders && (card.hasUnknown || model.overrideCamera) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.overrideCamera ? "相機資料夾名稱" : "未辨識素材的相機資料夾")
                        .font(.subheadline.weight(.medium))
                    HStack(spacing: 8) {
                        TextField("例如：Pocket 3 或 FX3-B", text: $model.camera)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("相機資料夾名稱")
                        Menu("常用型號") {
                            ForEach(CameraNames.presets, id: \.self) { name in
                                Button(name) { model.camera = name }
                            }
                        }
                        .fixedSize()
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 15) {
            if let state = model.progress {
                VStack(alignment: .leading, spacing: 6) {
                    let count = state.count > 0 ? "・\(state.complete) / \(state.count)" : ""
                    HStack {
                        Text(model.cancelling ? "正在取消…" : state.action + count)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Spacer()
                        if let startedAt = model.startedAt {
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Text("已用 \(ImportTiming.display(startedAt.duration(to: .now)))")
                                    .font(.callout)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let fraction = state.fraction {
                        ProgressView(value: min(1, fraction))
                    } else {
                        ProgressView()
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        transferMetrics(state.transfer)
                    }
                    if !state.filename.isEmpty {
                        Text(state.filename).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Button("取消匯入", action: model.cancel)
                    .disabled(model.cancelling)
            } else {
                Label("複製後驗證檔案完整性", systemImage: "checkmark.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: model.begin) {
                    Label("開始匯入", systemImage: "arrow.down.to.line")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canImport)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(minHeight: 65)
    }

    private func transferMetrics(_ transfer: ImportTransfer?) -> some View {
        let isRecent = transfer.map {
            DispatchTime.now().uptimeNanoseconds - $0.sampledAt.uptimeNanoseconds < 3_000_000_000
        } ?? false
        let speed = (isRecent ? transfer?.bytesPerSecond : nil).map {
            ByteCountFormatter.string(fromByteCount: Int64($0.rounded()), countStyle: .file) + "/s"
        }
        let eta = (isRecent ? transfer?.remainingSeconds : nil).map {
            ImportTiming.display(.seconds($0.rounded(.up)))
        }
        let remaining = transfer.map {
            $0.remainingBytes == 0 ? "0 B" :
                ByteCountFormatter.string(fromByteCount: $0.remainingBytes, countStyle: .file)
        }
        return HStack(spacing: 12) {
            metric(transfer?.verifying == true ? "驗證速度" : "傳輸速度", speed)
            Divider().frame(height: 29)
            metric("預估剩餘時間", eta)
            Divider().frame(height: 29)
            metric("剩餘寫入", remaining)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(subtle, in: RoundedRectangle(cornerRadius: 7))
    }

    private func metric(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(value == nil ? .secondary : .primary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
