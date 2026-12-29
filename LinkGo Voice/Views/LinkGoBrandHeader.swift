import SwiftUI

/// Native SwiftUI rendering of Android's `LinkBrandHeader` + `ic_stat_linkgo.xml`
/// with Link Cyan-Blue (#008ED6), Link Orange (#F48129), and Link Charcoal (#221F20).
struct LinkGoBrandHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color("BrandBackgroundDark"))
                    .frame(width: 34, height: 34)
                LinkGoVectorGlyph()
                    .frame(width: 24, height: 24)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("Link*Go*")
                        .font(.headline.weight(.heavy))
                        .foregroundStyle(Color("LinkOnSurface"))
                    Text("Voice")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(Color("LinkPrimary"))
                }
            }
        }
    }
}

struct LinkGoVectorGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let sx = geo.size.width / 24.0
            let sy = geo.size.height / 24.0
            ZStack {
                // Top & bottom streaks in Link Cyan-Blue (#008ED6)
                Path { p in
                    p.addRoundedRect(in: CGRect(x: 2.0 * sx, y: 7.2 * sy, width: 5.8 * sx, height: 1.4 * sy), cornerSize: CGSize(width: 0.7 * sx, height: 0.7 * sy))
                    p.addRoundedRect(in: CGRect(x: 2.3 * sx, y: 13.2 * sy, width: 3.7 * sx, height: 1.4 * sy), cornerSize: CGSize(width: 0.7 * sx, height: 0.7 * sy))
                }
                .fill(Color("LinkPrimary"))

                // Center streak in Link Orange (#F48129)
                Path { p in
                    p.addRoundedRect(in: CGRect(x: 1.0 * sx, y: 10.2 * sy, width: 5.5 * sx, height: 1.4 * sy), cornerSize: CGSize(width: 0.7 * sx, height: 0.7 * sy))
                }
                .fill(Color("LinkTertiary"))

                // Swoosh arc
                Path { p in
                    p.move(to: CGPoint(x: 8.6 * sx, y: 18.9 * sy))
                    p.addCurve(to: CGPoint(x: 10.6 * sx, y: 11.3 * sy), control1: CGPoint(x: 5.2 * sx, y: 17.4 * sy), control2: CGPoint(x: 6.1 * sx, y: 13.4 * sy))
                    p.addCurve(to: CGPoint(x: 22.3 * sx, y: 8.6 * sy), control1: CGPoint(x: 14.5 * sx, y: 9.5 * sy), control2: CGPoint(x: 18.8 * sx, y: 8.7 * sy))
                    p.addCurve(to: CGPoint(x: 11.4 * sx, y: 12.8 * sy), control1: CGPoint(x: 18.4 * sx, y: 9.6 * sy), control2: CGPoint(x: 14.2 * sx, y: 11.0 * sy))
                    p.addCurve(to: CGPoint(x: 10.2 * sx, y: 18.5 * sy), control1: CGPoint(x: 8.9 * sx, y: 14.4 * sy), control2: CGPoint(x: 8.2 * sx, y: 16.8 * sy))
                    p.closeSubpath()
                }
                .fill(.white)

                Image(systemName: "phone.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 7.5 * sx, height: 7.5 * sy)
                    .foregroundStyle(.white)
                    .position(x: 18.0 * sx, y: 16.5 * sy)
            }
        }
    }
}
