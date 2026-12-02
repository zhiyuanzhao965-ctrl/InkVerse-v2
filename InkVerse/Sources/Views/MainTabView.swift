import SwiftUI

struct MainTabView: View {
    @Environment(LibraryStore.self) private var store
    @State private var selectedTab: Int = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                BookshelfView()
                    .tabItem {
                        Label("书库", systemImage: "books.vertical.fill")
                    }
                    .tag(0)

                DiscoverView()
                    .tabItem {
                        Label("发现", systemImage: "safari.fill")
                    }
                    .tag(1)

                CloudView()
                    .tabItem {
                        Label("云端", systemImage: "icloud.fill")
                    }
                    .tag(2)

                SettingsView()
                    .tabItem {
                        Label("设置", systemImage: "gearshape.fill")
                    }
                    .tag(3)
            }

            if let toast = store.toastMessage {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.black.opacity(0.82), in: Capsule())
                    .padding(.bottom, 92)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.spring(duration: 0.25), value: toast)
            }
        }
    }
}
