import SwiftUI

@main
struct BarrelApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var onboarding = OnboardingState.shared
    @StateObject private var language = LanguageStore.shared
    @State private var showOnboarding = !OnboardingState.shared.isCompleted

    var body: some Scene {
        WindowGroup("Barrel") {
            ZStack {
                ContentView()
                    .environmentObject(model)
                    .onAppear {
                        model.start()
                    }

                // 首次启动的新手引导（也用于设置里重新观看），盖在主界面之上
                if showOnboarding {
                    OnboardingView {
                        onboarding.markCompleted()
                        withAnimation(.easeInOut(duration: 0.35)) {
                            showOnboarding = false
                        }
                    }
                    .transition(.opacity)
                    .zIndex(1)
                }
            }
            // 语言切换后强制重建整棵视图树：
            // L() 是直接读单例的普通函数，SwiftUI 无法追踪它对语言的依赖，
            // 用 .id(语言) 让所有文案重新求值，这是最省事也最可靠的做法。
            .id(language.language)
            // 引导期间把窗口撑到足够大，避免内容被挤
            .frame(minWidth: 900, minHeight: 620)
            .onReceive(onboarding.$showRequest) { requested in
                guard requested else { return }
                showOnboarding = true
                onboarding.showRequest = false
            }
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}