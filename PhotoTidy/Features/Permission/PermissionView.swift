import SwiftUI
import Photos

/// 权限引导页（Apple 设计风格）。
struct PermissionView: View {
    let status: PHAuthorizationStatus
    let onRequest: () -> Void

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.blue, Color.indigo],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 96, height: 96)
                    .shadow(color: .blue.opacity(0.28), radius: 18, y: 8)

                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 42, weight: .medium))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 10) {
                Text("需要访问你的照片")
                    .font(.title2.weight(.bold))
                Text("帮你按地点、人物与相似度轻松整理相册，\n智能筛选重复照片，安全释放空间。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
            }

            VStack(alignment: .leading, spacing: 14) {
                featureRow(icon: "lock.shield.fill", color: .blue,
                           title: "本地安全分析", subtitle: "人脸与图像特征均在设备本地计算")
                featureRow(icon: "sparkles.rectangle.stack", color: .indigo,
                           title: "智能多维归类", subtitle: "城市、人物、连拍、相似一键整理")
                featureRow(icon: "clock.arrow.circlepath", color: .green,
                           title: "防误删可恢复", subtitle: "删除照片进入系统最近删除保留 30 天")
            }
            .padding(18)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(Color.primary.opacity(0.05), lineWidth: 0.8)
            )

            Spacer()

            Button(action: onRequest) {
                Text("允许访问")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .clipShape(Capsule())
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func featureRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}
