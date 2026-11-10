//
//  MiniFinderApp.swift
//  MiniFinder
//
//  Created by jean remy on 17/02/2026.
//

import SwiftUI

@main
struct MiniFinderApp: App {
    @StateObject private var theme = ThemeStore()

    init() {
        // Nettoyage des montages Time Machine laissés par une session
        // précédente (arrêt brutal) : fait au lancement, avant toute navigation.
        TimeMachineBackups.recoverOrphansOnLaunch()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(theme)
                .accentColor(Color(hex: "#D4954A"))
        }
        .defaultSize(width: 1600, height: 850)
        .windowResizability(.contentMinSize)

        Settings {
            TabView {
                ThemeSettingsView()
                    .environmentObject(theme)
                    .tabItem {
                        Label("Thème", systemImage: "paintpalette")
                    }

                PosterSettingsView()
                    .tabItem {
                        Label("Affiches", systemImage: "photo")
                    }
            }
            .frame(width: 460, height: 600)
        }
    }
}
