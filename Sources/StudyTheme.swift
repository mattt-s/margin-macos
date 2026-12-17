import SwiftUI

extension Color {
  private static func studyColor(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
      return NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
                     blue: CGFloat(value & 255) / 255, alpha: 1)
    })
  }
  static let studyBlue = studyColor(0x265ED9, 0x8DB7FF)
  static let studyInk = studyColor(0x1A2940, 0xE3ECFA)
  static let studyMuted = studyColor(0x64748B, 0xADBCD3)
  static let studyPaper = studyColor(0xFFFFFF, 0x191E26)
  static let studyPanel = studyColor(0xEAF2FF, 0x233450)
  static let studyLine = studyColor(0xDAE3EF, 0x384961)
  static let studySoft = studyColor(0xF4F7FC, 0x222D3B)
  static let studyFill = Color(red: 0.15, green: 0.37, blue: 0.85)
}

struct StudyButton: ButtonStyle {
  var primary = false
  var height: CGFloat = 36
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 14, weight: .medium)).lineLimit(1)
      .padding(.horizontal, 13).frame(height: height)
      .foregroundStyle(primary ? Color.white : .studyInk)
      .background(primary ? Color.studyFill : .studyPaper, in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(primary ? .clear : Color.studyLine))
      .opacity(!enabled ? 0.55 : configuration.isPressed ? 0.72 : 1)
      .contentShape(Rectangle())
  }
}

struct StudyLandscape: View {
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    ZStack(alignment: .bottom) {
      LinearGradient(colors: [.studyPanel, .studySoft], startPoint: .top, endPoint: .bottom)
      Canvas { context, size in
        context.scaleBy(x: size.width / 244, y: size.height / 210)
        context.fill(Path(ellipseIn: CGRect(x: 155, y: 18, width: 47, height: 47)),
                     with: .color(Color(red: 1, green: 0.98, blue: 0.91)))
        var seed: UInt64 = 19
        func random() -> CGFloat {
          seed = seed &* 6364136223846793005 &+ 1
          return CGFloat(seed >> 33) / 2147483648
        }
        for j in 0..<5 {
          var path = Path()
          path.move(to: CGPoint(x: 0, y: 215))
          var drift: CGFloat = 0
          for i in 0...245 {
            let x = CGFloat(i), t = CGFloat(j)
            drift = drift * 0.94 + (random() - 0.5) * 2
            let base = 55 + t * 32 + sin(x / 51 + 4 * t) * 23
            let y = base + cos(x / 24 + t * 6) * 6 + drift + (j == 4 ? (x - 90) * 0.4 : 0)
            path.addLine(to: CGPoint(x: x, y: y))
            if j >= 2 && random() > 0.5 {
              path.addLine(to: CGPoint(x: x + 0.6, y: y - random() * CGFloat(j - 1) * 4 - 3))
              path.addLine(to: CGPoint(x: x + 1.6, y: y))
            }
          }
          path.addLine(to: CGPoint(x: 245, y: 215))
          path.closeSubpath()
          let blue = Color(red: 0.22, green: 0.45, blue: 0.72)
          context.fill(path, with: .linearGradient(Gradient(colors: [blue.opacity(0.19 + Double(j) * 0.13),
            .studyPanel.opacity(0.52)]), startPoint: CGPoint(x: 0, y: 32 + j * 32), endPoint: CGPoint(x: 0, y: 240)))
        }
        for point in [CGPoint(x: 69,y: 24), CGPoint(x: 89,y: 13), CGPoint(x: 106,y: 22)] {
          var bird = Path()
          bird.move(to: CGPoint(x: point.x - 6, y: point.y - 2))
          bird.addQuadCurve(to: point, control: CGPoint(x: point.x - 3, y: point.y - 2))
          bird.addQuadCurve(to: CGPoint(x: point.x + 6, y: point.y - 3), control: CGPoint(x: point.x + 2, y: point.y - 3))
          context.stroke(bird, with: .color(.studyMuted), lineWidth: 1.1)
        }
      }.frame(height: 210).opacity(scheme == .dark ? 0.46 : 1)
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct StudyDayRow: View {
  let date: String
  let weekday: String
  let selected: Bool
  let removeTitle: String
  let open: () -> Void
  let remove: () -> Void
  @State private var hover = false

  var body: some View {
    // The padding and height live inside each button so the whole highlighted card is clickable.
    HStack(spacing: 0) {
      Button(action: open) {
        HStack(spacing: 12) {
          Image(systemName: "calendar")
          Text(date).fontWeight(selected ? .semibold : .regular)
          Spacer(minLength: 0)
          if !hover { Text(weekday).font(.system(size: 12)) }
        }.padding(.leading, 12).padding(.trailing, hover ? 8 : 12)
          .frame(maxHeight: .infinity).contentShape(Rectangle())
      }
      if hover {
        Button(role: .destructive, action: remove) {
          Image(systemName: "trash").padding(.trailing, 12).frame(maxHeight: .infinity).contentShape(Rectangle())
        }.help(removeTitle)
      }
    }.buttonStyle(.plain).font(.system(size: 14))
      .foregroundStyle(selected ? Color.studyBlue : .studyInk)
      .frame(height: 36)
      .background(selected ? Color.studyBlue.opacity(0.12) : hover ? Color.studyPaper.opacity(0.6) : .clear,
                  in: RoundedRectangle(cornerRadius: 10))
      .onHover { hover = $0 }
      .contextMenu { Button(removeTitle, role: .destructive, action: remove) }
  }
}
