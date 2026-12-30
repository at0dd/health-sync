import Core
import SwiftUI

extension ActivityKind {
    /// Each activity type's colour, used for its icon tile and headline figure, like Apple's Fitness app.
    var color: Color {
        switch self {
        case .cycling: .green
        case .running: .orange
        case .walking: .yellow
        case .hiking: .brown
        case .swimming: .cyan
        case .rowing: .blue
        case .paddling: .teal
        case .strength: .pink
        case .yoga: .mint
        case .hiit: .red
        case .other: .indigo
        }
    }
}
