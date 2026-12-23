import SwiftUI

/// 设置页（Apple 设计风格：图标徽章 + 清晰参数说明 + 缓存管理）。
struct SettingsView: View {
    @ObservedObject var vm: AppViewModel
    @State private var cacheToast: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("分组偏好") {
                    HStack(spacing: 12) {
                        badge("mappin.and.ellipse", color: .teal)
                        Picker("地点粒度", selection: $vm.locationGranularity) {
                            ForEach(LocationGroupingService.Granularity.allCases) { g in
                                Text(g.rawValue).tag(g)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            badge("rectangle.on.rectangle", color: .orange)
                            Text("相似度阈值")
                            Spacer()
                            Text("\(vm.similarityThreshold, specifier: "%.2f")")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $vm.similarityThreshold, in: 0.1...0.6, step: 0.05)
                            .tint(.blue)
                        Text("数值越小聚合越严格，仅非常接近的照片会归为一组")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                Section("存储空间成就") {
                    HStack(spacing: 12) {
                        badge("externaldrive.fill.badge.checkmark", color: .green)
                        Text("累计节省空间")
                        Spacer()
                        Text(vm.cleanupStats.formattedTotalSaved)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.green)
                    }
                    HStack(spacing: 12) {
                        badge("trash.slash.fill", color: .mint)
                        Text("已累计清理项目")
                        Spacer()
                        Text("\(vm.cleanupStats.totalDeletedCount) 项")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Section("缓存与数据") {
                    Button(role: .destructive) {
                        Task {
                            await vm.locationService.clearCache()
                            showToast("已清除地点缓存")
                        }
                    } label: {
                        Label("清除地点解析缓存", systemImage: "location.slash")
                    }

                    Button(role: .destructive) {
                        vm.clearSavedResults()
                        showToast("已清除保存的分组结果")
                    } label: {
                        Label("清除已保存的分组结果", systemImage: "trash")
                    }

                    if vm.cleanupStats.totalSavedBytes > 0 || vm.cleanupStats.totalDeletedCount > 0 {
                        Button(role: .destructive) {
                            vm.cleanupStats.reset()
                            showToast("已重置空间节省统计")
                        } label: {
                            Label("重置空间节省统计", systemImage: "arrow.counterclockwise")
                        }
                    }
                }

                Section("隐私与安全") {
                    HStack(spacing: 12) {
                        badge("lock.shield.fill", color: .blue)
                        Text("人脸与图像分析均在本地完成，照片不会上传")
                            .font(.subheadline)
                    }
                    HStack(spacing: 12) {
                        badge("clock.arrow.circlepath", color: .green)
                        Text("删除的照片进入系统「最近删除」，30 天内可恢复")
                            .font(.subheadline)
                    }
                }

                Section("关于拾光") {
                    LabeledContent("版本", value: "1.0.0")
                    LabeledContent("整理维度", value: "地点 / 人物 / 相似照片 / 相似视频")
                }
            }
            .navigationTitle("设置")
            .overlay(alignment: .top) {
                if let toast = cacheToast {
                    FloatingToastPill(text: toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
    }

    private func badge(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func showToast(_ text: String) {
        withAnimation { cacheToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if cacheToast == text {
                withAnimation { cacheToast = nil }
            }
        }
    }
}
