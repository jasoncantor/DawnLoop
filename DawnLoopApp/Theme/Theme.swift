import SwiftUI

enum Theme {
    // MARK: - Colors
    
    enum Colors {
        /// Deep dawn purple - primary accent
        static let dawnPurple = Color(red: 0.39, green: 0.29, blue: 0.64)
        
        /// Warm sunrise orange
        static let sunriseOrange = Color(red: 0.96, green: 0.55, blue: 0.29)
        
        /// Golden morning yellow
        static let morningGold = Color(red: 0.98, green: 0.78, blue: 0.35)
        
        /// Soft dawn pink
        static let dawnPink = Color(red: 0.94, green: 0.64, blue: 0.68)
        
        /// Sky gradient start (dawn blue)
        static let skyStart = Color(red: 0.25, green: 0.32, blue: 0.71)
        
        /// Sky gradient mid (morning teal)
        static let skyMid = Color(red: 0.35, green: 0.56, blue: 0.75)
        
        /// Sky gradient end (daylight)
        static let skyEnd = Color(red: 0.68, green: 0.85, blue: 0.90)
        
        /// Background - follows the system surface in light and dark mode
        static let background = Color(uiColor: .systemBackground)

        /// Card/elevated surface
        static let surface = Color(uiColor: .secondarySystemBackground)

        /// More elevated card surface for dense dashboard content
        static let elevatedSurface = Color(uiColor: .tertiarySystemBackground)

        /// Subtle separator/border color for custom cards
        static let hairline = Color(uiColor: .separator).opacity(0.24)

        /// Success/healthy status color
        static let success = Color(red: 0.16, green: 0.62, blue: 0.39)

        /// Calm secondary accent for Home/status metadata
        static let morningTeal = Color(red: 0.16, green: 0.55, blue: 0.61)

        /// Primary text that adapts to the current color scheme
        static let textPrimary = Color.primary

        /// Secondary/muted text
        static let textSecondary = Color.secondary

        /// Tertiary/placeholder text
        static let textTertiary = Color(uiColor: .tertiaryLabel)
        
        /// Primary accent color (dawn purple)
        static let primary = Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.79, green: 0.73, blue: 1, alpha: 1)
                : UIColor(red: 0.32, green: 0.23, blue: 0.58, alpha: 1)
        })
        
        /// Warning/error color (sunrise orange)
        static let warning = sunriseOrange
    }
    
    // MARK: - Gradients
    
    enum Gradients {
        /// Full sunrise gradient from night through dawn to day
        static let sunrise = LinearGradient(
            colors: [
                Colors.background,
                Colors.dawnPurple,
                Colors.sunriseOrange,
                Colors.morningGold,
                Colors.skyEnd
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        
        /// Dawn sky gradient (pre-sunrise)
        static let dawnSky = LinearGradient(
            colors: [
                Colors.skyStart,
                Colors.skyMid,
                Colors.skyEnd
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        
        /// Warm glow gradient for accents
        static let warmGlow = LinearGradient(
            colors: [
                Colors.dawnPink,
                Colors.sunriseOrange,
                Colors.morningGold
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        
        /// Primary button gradient
        static let primaryButton = LinearGradient(
            colors: [
                Color(red: 0.23, green: 0.17, blue: 0.42),
                Colors.dawnPurple
            ],
            startPoint: .leading,
            endPoint: .trailing
        )

        /// App background wash that stays quiet behind cards and forms
        static let appBackground = LinearGradient(
            colors: [
                Colors.dawnPink.opacity(0.13),
                Colors.dawnPurple.opacity(0.06),
                Colors.dawnPurple.opacity(0.09)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        /// Compact dashboard accent - a true dawn sky, deep purple into sunrise
        static let dashboard = LinearGradient(
            colors: [
                Colors.dawnPurple,
                Colors.dawnPurple.opacity(0.92),
                Colors.dawnPink.opacity(0.95),
                Colors.sunriseOrange
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        /// Soft radial sun glow for hero artwork and card decoration
        static let sunGlow = RadialGradient(
            colors: [
                Colors.morningGold.opacity(0.55),
                Colors.sunriseOrange.opacity(0.25),
                Color.clear
            ],
            center: .center,
            startRadius: 0,
            endRadius: 160
        )
    }
    
    // MARK: - Typography
    
    enum Typography {
        static let largeTitle = Font.system(size: 34, weight: .bold, design: .rounded)
        static let title1 = Font.system(.title, design: .rounded, weight: .bold)
        static let title2 = Font.system(.title2, design: .rounded, weight: .bold)
        static let title3 = Font.system(.title3, design: .rounded, weight: .semibold)
        static let headline = Font.system(.headline, design: .rounded)
        static let body = Font.system(.body, design: .rounded)
        static let bodyBold = Font.system(.body, design: .rounded, weight: .semibold)
        static let callout = Font.system(.callout, design: .rounded)
        static let subheadline = Font.system(.subheadline, design: .rounded)
        static let footnote = Font.system(.footnote, design: .rounded)
        static let caption1 = Font.system(size: 12, weight: .regular, design: .rounded)
        static let caption2 = Font.system(size: 11, weight: .regular, design: .rounded)
        static let caption = Font.system(.caption, design: .rounded)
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

/// Scales from the full welcome illustration to a compact alarm header.
struct DawnBanner: View {
    var body: some View {
        DawnLandscape()
            .overlay(LinearGradient(
                stops: [
                    .init(color: Color(red: 0.12, green: 0.09, blue: 0.25).opacity(0.94), location: 0),
                    .init(color: .black.opacity(0.47), location: 0.56),
                    .init(color: .clear, location: 0.85)
                ],
                startPoint: .leading, endPoint: .trailing
            ))
            .accessibilityHidden(true)
    }
}

struct DawnLandscape: View {
    var sunPosition: CGFloat = 0.78
    var altitude: CGFloat = 0.48

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let height = size.height
            let bounds = CGRect(origin: .zero, size: size)
            let night = Color(red: 0.16, green: 0.12, blue: 0.30)
            let rose = Color(red: 0.95, green: 0.53, blue: 0.49)
            let sky = Gradient(colors: [night, Theme.Colors.dawnPurple, rose, Theme.Colors.morningGold])
            context.fill(Path(bounds), with: .linearGradient(
                sky, startPoint: .zero, endPoint: CGPoint(x: width * 0.22, y: height * 0.74)
            ))

            for index in 1...25 {
                let x = width * CGFloat((index * 37) % 101) / 101
                let y = height * CGFloat((index * 17) % 32) / 100
                let diameter: CGFloat = index.isMultiple(of: 4) ? 2.4 : 1.2
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: diameter, height: diameter)),
                             with: .color(.white.opacity(0.65)))
            }

            let center = CGPoint(x: width * sunPosition, y: height * altitude)
            let radius = min(width * 0.13, height * 0.23)
            let sunlight = Color(red: 1, green: 0.91, blue: 0.68)
            context.fill(Path(bounds), with: .radialGradient(
                Gradient(colors: [sunlight, .orange.opacity(0.35), .clear]),
                center: center, startRadius: radius * 0.9, endRadius: radius * 3.4
            ))
            for scale: CGFloat in [1.65, 1.32, 1] {
                let r = radius * scale
                let disc = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
                context.fill(Path(ellipseIn: disc), with: .color(sunlight.opacity(scale == 1 ? 1 : 0.15)))
            }

            func ridge(_ start: CGFloat, _ valley: CGFloat, _ end: CGFloat, color: Color) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: height * start))
                path.addCurve(to: CGPoint(x: width, y: height * end),
                              control1: CGPoint(x: width * 0.36, y: height * (start - 0.22)),
                              control2: CGPoint(x: width * 0.56, y: height * valley))
                path.addLine(to: CGPoint(x: width, y: height))
                path.addLine(to: CGPoint(x: 0, y: height))
                path.closeSubpath()
                context.fill(path, with: .color(color))
            }
            ridge(0.62, 0.92, 0.48, color: Color(red: 0.64, green: 0.36, blue: 0.55))
            ridge(0.78, 0.48, 0.85, color: Color(red: 0.39, green: 0.26, blue: 0.50))
            ridge(0.99, 0.99, 0.64, color: Color(red: 0.24, green: 0.18, blue: 0.39))
            ridge(0.79, 1.05, 0.91, color: night)
        }
        .accessibilityHidden(true)
    }
}
