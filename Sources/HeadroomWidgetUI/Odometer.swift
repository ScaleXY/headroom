import HeadroomKit
import SwiftUI

/// A mechanical odometer: each digit on its own drum, the neighbors just showing above and below.
struct Odometer: View {
    /// "12.4M": digits roll, everything else sits between the drums.
    var text: String
    var height: CGFloat
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: height * 0.08) {
            Each(text) { _, ch in
                if let d = ch.wholeNumberValue {
                    drum(d)
                } else if ch == "." || ch == "," {
                    Circle().fill(p.ink(0.8)).square(height * 0.12)
                        .frame(height: height, alignment: .bottom).padding(.bottom, height * 0.2)
                } else {
                    Text(String(ch)).set(.number(height * 0.62, .bold), p.muted).frame(height: height).padding(.leading, height * 0.06)
                }
            }
        }
    }

    private func drum(_ d: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: height * 0.16)
        let rim = p.pick(0x0B0C0F, 0xD9DADF), shade = black(p.dark ? 0.55 : 0.18)
        return ZStack {
            shape.fill(LinearGradient([rim, p.pick(0x26282E, 0xFFFFFF), rim]))
            VStack(spacing: height * 0.18) {
                Each([d + 9, d, d + 1]) { i, n in
                    Text("\(n % 10)").set(.number(height * 0.62), p.ink).frame(height: height * 0.62).opacity(i == 1 ? 1 : 0.28)
                }
            }
            // The drum's curve: shade toward the edges.
            shape.fill(LinearGradient(stops: [.init(color: shade, location: 0), .init(color: .clear, location: 0.3),
                                              .init(color: .clear, location: 0.7), .init(color: shade, location: 1)],
                                      startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(p.wash(0.08, 0.08), lineWidth: 0.6)
        }
        .frame(width: height * 0.66, height: height)
        .clipShape(shape)
        .shadow(color: black(p.dark ? 0.4 : 0.1), radius: 1.5, y: 1)
    }
}

/// Tokens per hour across the last day, the current hour lit.
struct HourBars: View {
    var tokens: [Int64]
    var provider: Provider
    @Environment(\.palette) private var p

    var body: some View {
        let top = Double(max(tokens.max() ?? 0, 1)), gap: CGFloat = 2
        GeometryReader { g in
            let n = CGFloat(max(tokens.count, 1)), w = (g.size.width - gap * (n - 1)) / n
            HStack(alignment: .bottom, spacing: gap) {
                Each(tokens) { i, count in
                    let tone = p.providerTone(provider, i == tokens.count - 1 ? ProviderTone.output : ProviderTone.newInput)
                    RoundedRectangle(cornerRadius: min(2, w / 2)).fill(count == 0 ? p.meterEmpty : tone)
                        .frame(width: w, height: max(2, g.size.height * Double(count) / top))
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .bottomLeading)
        }
    }
}

/// Finished windows as a row of bars, each as tall as its share used.
public struct HistoryBars: View {
    var bars: [(share: Double, color: Color)], width: CGFloat, height: CGFloat, radius: CGFloat, least: CGFloat
    public init(_ bars: [(share: Double, color: Color)], width: CGFloat, height: CGFloat, radius: CGFloat = 2, least: CGFloat = 3) {
        self.bars = bars; self.width = width; self.height = height; self.radius = radius; self.least = least
    }

    public var body: some View {
        Each(bars) { _, bar in
            RoundedRectangle(cornerRadius: radius).fill(bar.color).frame(width: width, height: max(least, height * bar.share))
        }
    }
}
