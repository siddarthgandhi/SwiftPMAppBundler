//
//  CounterView.swift
//  SwiftPMAppBundler
//
//  Created by Siddarth Gandhi.
//

import SwiftUI

/// The package's own code: a view the package offers to its users.
public struct CounterView: View {
    @State private var count = 0

    public init() {}

    public var body: some View {
        VStack(spacing: 24) {
            Text("Built from a Swift package")
                .font(.headline)
            Text("Count: \(count)")
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .accessibilityIdentifier("countLabel")
            Button("Increment") { count += 1 }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("incrementButton")
        }
        .padding()
    }
}
