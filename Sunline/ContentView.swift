//
//  ContentView.swift
//  Sunline
//

import SunlineCore
import SwiftUI

struct ContentView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "sun.horizon")
                .font(.largeTitle)
                .foregroundStyle(.orange)
            Text("Sunline")
                .font(.title.weight(.semibold))
            Text("Sunrise and sunset along your flight path.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}

#Preview {
    ContentView()
}
