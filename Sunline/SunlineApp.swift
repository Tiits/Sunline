//
//  SunlineApp.swift
//  Sunline
//
//  Created by Titouan Bregnard on 18.08.2026.
//

import SwiftUI
import CoreData

@main
struct SunlineApp: App {
    let persistenceController = PersistenceController.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
        }
    }
}
