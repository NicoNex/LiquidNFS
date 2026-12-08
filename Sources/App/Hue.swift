import NFSKit
import SwiftUI

/// The colours of one share's liquid.
struct Hue: Equatable {
    let deep: SIMD3<Float>, body: SIMD3<Float>, bright: SIMD3<Float>

    static let all = [
        Hue(deep: [0.02, 0.08, 0.22], body: [0.02, 0.32, 0.74], bright: [0.22, 0.76, 1.00]),
        Hue(deep: [0.13, 0.03, 0.24], body: [0.46, 0.14, 0.70], bright: [0.98, 0.48, 0.92]),
        Hue(deep: [0.01, 0.12, 0.13], body: [0.00, 0.42, 0.40], bright: [0.28, 0.94, 0.72]),
        Hue(deep: [0.20, 0.04, 0.06], body: [0.72, 0.20, 0.14], bright: [1.00, 0.64, 0.34]),
    ]

    var deepColor: Color { Self.color(deep) }
    var bodyColor: Color { Self.color(body) }
    var brightColor: Color { Self.color(bright) }
    private static func color(_ v: SIMD3<Float>) -> Color { Color(red: Double(v.x), green: Double(v.y), blue: Double(v.z)) }
}

extension Share {
    var hue: Hue { Hue.all[Int(id.uuid.15) % Hue.all.count] }
}
