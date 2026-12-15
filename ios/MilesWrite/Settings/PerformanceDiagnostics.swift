import Charts
import Darwin
import SwiftUI

/// Changed canvas frames, display callbacks and submitted GPU commands have
/// different clocks. None of them measures physical tip-to-display latency.
struct PerformanceDiagnostics: View {
    let board: CanvasController
    let limited: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("localOCR") private var recognition = false
    @Environment(\.scenePhase) private var phase

    private var maxHz: Int { board.meter.screen?.maximumFramesPerSecond ?? board.meter.displayHz }
    private var targetHz: Int { board.meter.targetHz > 0 ? board.meter.targetHz : min(maxHz, limited ? 60 : 120) }

    static func memoryMB() -> Double? {
        var info = task_vm_info_data_t()
        let length = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(length)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: length) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS, info.phys_footprint > 0 else { return nil }
        return Double(info.phys_footprint) / 1_000_000
    }

    private var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: settingText("正常")
        case .fair: settingText("轻微发热")
        case .serious: settingText("较热")
        case .critical: settingText("过热")
        @unknown default: "—"
        }
    }

    private var handwriting: String {
        guard recognition else { return settingText("已关闭") }
        let system: String
        if #available(iOS 27.0, *) { system = "PencilKit" } else { system = "Vision" }
        switch InkOptions.mode {
        case "google": return system + " + ML Kit"
        case "small", "medium": return system + " + PP-OCRv6 " + InkOptions.mode
        case "vision" where system == "PencilKit": return system + " + Vision"
        default: return system
        }
    }

    private var speech: String {
        switch VoiceEngine.current {
        case .apple: "Apple"
        case .xasr: "X-ASR INT8"
        case .automatic: settingText("自动") + " · Apple / X-ASR"
        }
    }

    var body: some View {
        let monitor = board.meter
        let report = SettingsSample(monitor.intervals)
        let callbacks = SettingsSample(monitor.callbacks)
        let input = SettingsSample(monitor.inputSamples)
        let recent = monitor.recentIntervals.map { $0 * 1000 }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2)
        return VStack(alignment: .leading, spacing: 18) {
            TimelineView(.periodic(from: .now, by: 2)) { _ in
                let memory = phase == .active ? Self.memoryMB() : nil
                VStack(alignment: .leading, spacing: 12) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                        metric("画布实时更新", String(monitor.fps), "FPS")
                        metric("帧间隔 P95", report.frames > 0 ? String(format: "%.1f", report.p95 * 1000) : nil, "ms")
                        metric("进程内存", memory.map { String(format: "%.0f", $0) }, "MB")
                        metric("输入处理 P95", input.frames > 0 ? String(format: "%.2f", input.p95 * 1000) : nil, "ms")
                    }
                    LabeledContent(settingText("热状态"), value: thermal)
                    if let timing = board.lastSnapshotMS {
                        LabeledContent("最近完整自动保存 · 准备 / 写入",
                                       value: String(format: "%.2f / %.2f ms", timing.prepare, timing.write))
                    }
                    if let values = UserDefaults.standard.array(forKey: "lastMetricTotals") as? [Double], values.count == 2 {
                        LabeledContent("最近系统报告 · CPU 时间 / 逻辑写入",
                                       value: String(format: "%.1f s / %.1f MB", values[0], values[1]))
                    }
                }
            }
            if !recent.isEmpty {
                graph(recent)
            }
            Divider()
            VStack(spacing: 12) {
                LabeledContent(settingText("笔迹预测"), value: "PencilKit")
                LabeledContent(settingText("屏幕最高刷新率"), value: maxHz > 0 ? "\(maxHz) Hz" : "—")
                if callbacks.frames > 0 {
                    LabeledContent(settingText("活动时系统回调"), value: "\(callbacks.fps) Hz")
                }
                if report.frames > 0 {
                    LabeledContent(settingText("帧间隔 P99"), value: String(format: "%.1f ms", report.p99 * 1000))
                }
                if input.frames > 0 {
                    LabeledContent(settingText("输入处理 P99"), value: String(format: "%.2f ms", input.p99 * 1000))
                }
                LabeledContent(settingText("手写识别路径"), value: handwriting)
                LabeledContent(settingText("语音识别设置"), value: speech)
            }
            Text(settingText("画板静止时显示 0 FPS。均值和百分位数取最近 1,200 个样本，横线为目标帧间隔。输入处理不含屏幕显示延迟。"))
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .accessibilityIdentifier("performance-diagnostics")
    }

    private func metric(_ key: String, _ value: String?, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(settingText(key)).font(.caption).foregroundStyle(.secondary)
            if let value {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: value).font(.title2.weight(.semibold)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.68)
                    Text(verbatim: unit).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(settingText("暂无采样")).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private func graph(_ values: [Double]) -> some View {
        let budget = targetHz > 0 ? 1000 / Double(targetHz) : 0
        let label = settingText("帧间隔")
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(String(format: settingText("最近 %d 帧"), values.count)).font(.subheadline.weight(.medium))
                Spacer()
                if budget > 0 { Text(verbatim: String(format: "%.2f ms", budget)).font(.caption.monospacedDigit()) }
            }
            Chart {
                ForEach(values.indices, id: \.self) { index in
                    let duration = values[index]
                    BarMark(x: .value(settingText("帧"), index + 1), y: .value(label, duration))
                        .cornerRadius(2)
                        .foregroundStyle(budget > 0 && duration > budget * 1.1 ? Color.orange : Color.green)
                        .accessibilityValue(Text(verbatim: String(format: "%.2f ms", duration)))
                }
                if budget > 0 {
                    RuleMark(y: .value(label, budget))
                        .foregroundStyle(.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .chartXScale(domain: 0...61)
            .chartYScale(domain: 0...max(budget * 1.35, (values.max() ?? 0) * 1.1))
            .chartXAxis(.hidden).chartYAxis(.hidden)
            .frame(height: 112)
            .accessibilityLabel(Text(label))
        }
    }
}
