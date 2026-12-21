import SwiftUI

struct BrandLogo: View {
    var body: some View {
        HStack(spacing: 5) {
            LensMark().aspectRatio(1, contentMode: .fit)
            Text(verbatim: AppInfo.name).font(.headline).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: AppInfo.name))
    }
}

struct LensMark: Shape {
    static let aspectRatio: CGFloat = 1

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: CGRect(x: 1.5, y: 1.5, width: 12, height: 12))
        for (x, y) in [(5, 8), (7.5, 5), (10, 6.5)] as [(CGFloat, CGFloat)] {
            path.move(to: CGPoint(x: x, y: 9.5))
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.move(to: CGPoint(x: 12, y: 12))
        path.addLine(to: CGPoint(x: 16.5, y: 16.5))
        let scale = min(rect.width, rect.height) / 18
        return path.strokedPath(StrokeStyle(lineWidth: 1.65, lineCap: .round))
            .applying(CGAffineTransform(translationX: rect.midX - 9 * scale, y: rect.midY - 9 * scale)
                .scaledBy(x: scale, y: scale))
    }
}
