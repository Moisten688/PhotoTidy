import SwiftUI

/// 主 Tab 导航。
struct MainTabView: View {
    @StateObject private var vm: AppViewModel
    @ObservedObject private var reviewStore: ReviewStore
    @State private var selectedTab = 0

    init() {
        let v = AppViewModel()
        _vm = StateObject(wrappedValue: v)
        _reviewStore = ObservedObject(wrappedValue: v.reviewStore)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView(vm: vm) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    selectedTab = 1
                }
            }
            .tag(0)
            .tabItem { Label("图库", systemImage: "photo.stack") }

            SmartView(vm: vm)
                .tag(1)
                .tabItem { Label("智能分组", systemImage: "sparkles") }

            ReviewView(vm: vm)
                .tag(2)
                .tabItem { Label("待清理", systemImage: "trash.slash") }
                .badge(reviewStore.pending.count)

            SettingsView(vm: vm)
                .tag(3)
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }
        }
        .tint(.blue)
        .environmentObject(reviewStore)
    }
}
