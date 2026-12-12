import SwiftUI

enum Theme {
    enum Colors {
        static let ink = Color(red: 0.042, green: 0.055, blue: 0.093)
        static let canvas = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.042, green: 0.055, blue: 0.093, alpha: 1)
                : UIColor(red: 0.953, green: 0.963, blue: 0.979, alpha: 1)
        })
        static let panel = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.07) : .white
        })
        static let highlight = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1, green: 0.84, blue: 0.53, alpha: 1)
                : UIColor(red: 0.66, green: 0.245, blue: 0.025, alpha: 1)
        })
        static let sunriseOrange = Color(red: 1, green: 0.65, blue: 0.31)
        static let morningGold = Color(red: 1, green: 0.84, blue: 0.53)
        static let background = Color(uiColor: .systemBackground)
        static let surface = Color(uiColor: .secondarySystemBackground)
        static let textPrimary = Color.primary
        static let textSecondary = Color.secondary
        static let textTertiary = Color(uiColor: .tertiaryLabel)
        static let warning = Color.orange
        static let primary = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 1, green: 0.72, blue: 0.4, alpha: 1)
                : UIColor(red: 0.70, green: 0.28, blue: 0.04, alpha: 1)
        })
    }

    enum Gradients {
        static let warmGlow = LinearGradient(
            colors: [Color(red: 1, green: 0.49, blue: 0.28), Colors.sunriseOrange, Colors.morningGold],
            startPoint: .leading, endPoint: .trailing
        )

        static let appBackground = LinearGradient(
            colors: [Colors.sunriseOrange.opacity(0.11), Color.clear, Color.clear],
            startPoint: .topLeading, endPoint: .bottomTrailing
        )
    }

    // MARK: - Typography

    enum Typography {
        static let largeTitle = Font.system(size: 34, weight: .bold)
        static let title1 = Font.system(.title, weight: .bold)
        static let title2 = Font.system(.title2, weight: .bold)
        static let title3 = Font.system(.title3, weight: .semibold)
        static let headline = Font.system(.headline)
        static let body = Font.system(.body)
        static let bodyBold = Font.system(.body, weight: .semibold)
        static let callout = Font.system(.callout)
        static let subheadline = Font.system(.subheadline)
        static let footnote = Font.system(.footnote)
        static let caption1 = Font.system(size: 12, weight: .regular)
        static let caption2 = Font.system(size: 11, weight: .regular)
        static let caption = Font.system(.caption)
    }

    // MARK: - Spacing

    enum Spacing {
        static let xxSmall: CGFloat = 4
        static let xSmall: CGFloat = 8
        static let small: CGFloat = 12
        static let medium: CGFloat = 16
        static let large: CGFloat = 20
        static let xLarge: CGFloat = 24
        static let xxLarge: CGFloat = 32
        static let xxxLarge: CGFloat = 48
    }

    // MARK: - Radius

    enum Radius {
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let large: CGFloat = 16
        static let xLarge: CGFloat = 24
        static let circle: CGFloat = 9999
    }
}

struct MorningSky: View {
    var body: some View {
        Color.clear
            .overlay {
                Image("MorningLake")
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
            .overlay {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0.61),
                    .init(color: Theme.Colors.canvas.opacity(0.55), location: 0.75),
                    .init(color: Theme.Colors.canvas, location: 0.94)
                ], startPoint: .top, endPoint: .bottom)
            }
            .accessibilityHidden(true)
    }
}

struct WakeTime: View {
    let date: Date
    let size: CGFloat

    var body: some View {
        Text(formattedTime)
            .font(.system(size: size, weight: .medium, design: .rounded))
            .tracking(-size * 0.045)
            .lineLimit(1)
            .minimumScaleFactor(0.48)
            .contentTransition(.numericText())
    }

    // Keep the locale's hour cycle, separator and day-period placement.
    private var formattedTime: AttributedString {
        var time = date.formatted(.dateTime.hour().minute().attributedStyle)
        for run in time.runs where run.dateField == .amPM {
            time[run.range].font = .system(size: size * 0.36, weight: .semibold, design: .rounded)
            time[run.range].tracking = 0
        }
        return time
    }
}

/// Each illuminated bar represents one planned HomeKit scene.
struct LightRamp: View {
    let steps: [WakeAlarmStep]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            guard !steps.isEmpty else { return }
            let pitch = size.width / CGFloat(steps.count)
            let width = min(12, pitch * 0.68)
            for (index, step) in steps.enumerated() {
                let level = CGFloat(step.brightness) / 100
                let height = max(3, size.height * level)
                let x = pitch * (CGFloat(index) + 0.5) - width / 2
                let rect = CGRect(x: x, y: size.height - height, width: width, height: height)
                let color = colorScheme == .dark
                    ? Color(red: 1, green: 0.47 + 0.42 * level, blue: 0.26 + 0.35 * level)
                    : Color(red: 0.87 + 0.12 * level, green: 0.28 + 0.28 * level, blue: 0.08)
                context.fill(Path(roundedRect: rect, cornerRadius: width / 2),
                             with: .color(color.opacity(0.65 + 0.35 * level)))
            }
        }
        .accessibilityHidden(true)
    }
}
