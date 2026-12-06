import Foundation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
@testable import RideIntercom

@MainActor
struct DesignSystemContrastTests {
    private func luminance(_ name: String, style: UIUserInterfaceStyle = .light,
                           contrast: UIAccessibilityContrast = .normal) throws -> Double {
        let traits = UITraitCollection {
            $0.userInterfaceStyle = style
            $0.accessibilityContrast = contrast
        }
        return luminance(of: try #require(UIColor(named: name, in: .main, compatibleWith: traits))
            .resolvedColor(with: traits))
    }

    private func luminance(of color: UIColor) -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        #expect(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        func linear(_ value: CGFloat) -> Double {
            let component = Double(value)
            return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    @Test func lightActionAndVoiceRemainReadableOnWhiteCards() throws {
        #expect(1.05 / (try luminance("AccentColor") + 0.05) >= 4.5)
        #expect(1.05 / (try luminance("VoiceAqua") + 0.05) >= 3)
    }

    private func ratio(_ firstLuminance: Double, _ secondLuminance: Double) -> Double {
        (max(firstLuminance, secondLuminance) + 0.05) / (min(firstLuminance, secondLuminance) + 0.05)
    }

    /// Rows sit where the gradient has ended, on BackgroundBase, so a glance tells rows from the backdrop
    /// (カラーテーマ「面と背景の差」): light at least 1.20, dark at least Apple's grouped cell step (1.23).
    @Test func rowsStandOutFromTheBackgroundUnderThem() throws {
        for contrast in [UIAccessibilityContrast.normal, .high] {
            let light = ratio(try luminance("ContentSurface", contrast: contrast),
                              try luminance("BackgroundBase", contrast: contrast))
            #expect(light >= 1.2)
            let dark = ratio(try luminance("ContentSurface", style: .dark, contrast: contrast),
                             try luminance("BackgroundBase", style: .dark, contrast: contrast))
            #expect(dark >= 1.23)
        }
        // Dark rows are lighter than every part of the backdrop, as white rows are in light.
        #expect(try luminance("ContentSurface", style: .dark) > (try luminance("BackgroundTop", style: .dark)))
    }

    /// The light base may not darken further: section headers and footers sit on it in secondaryLabel.
    @Test func secondaryTextStaysReadableOnTheLightBase() throws {
        let traits = UITraitCollection(userInterfaceStyle: .light)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        #expect(UIColor.secondaryLabel.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue,
                                                                           alpha: &alpha))
        let base = try #require(UIColor(named: "BackgroundBase", in: .main, compatibleWith: traits))
            .resolvedColor(with: traits)
        var baseRed: CGFloat = 0, baseGreen: CGFloat = 0, baseBlue: CGFloat = 0
        #expect(base.getRed(&baseRed, green: &baseGreen, blue: &baseBlue, alpha: nil))
        func over(_ text: CGFloat, _ back: CGFloat) -> CGFloat { text * alpha + back * (1 - alpha) }
        let text = UIColor(red: over(red, baseRed), green: over(green, baseGreen), blue: over(blue, baseBlue),
                           alpha: 1)
        // 3.20 to two places, as the design records it (unrounded 3.197 at #E2EBF5).
        #expect(ratio(luminance(of: text), luminance(of: base)) >= 3.195)
    }

    /// The dark row stops where rideBlue text on it still reads (4.5); a lighter row would fail.
    @Test func darkActionTextStaysReadableOnRows() throws {
        #expect(ratio(try luminance("AccentColor", style: .dark), try luminance("ContentSurface", style: .dark))
            >= 4.5)
    }

    /// The nested surface differs from the row as Apple's nested grouped surface does.
    @Test func nestedPanelsStandApartFromRows() throws {
        #expect(ratio(try luminance("PanelSurface"), try luminance("ContentSurface")) >= 1.1)
        #expect(ratio(try luminance("PanelSurface", style: .dark), try luminance("ContentSurface", style: .dark))
            >= 1.2)
    }

    /// List and Form rows and hand-drawn cards read the same named surfaces.
    @Test func paletteSurfacesUseTheNamedColors() {
        for scheme in [ColorScheme.light, .dark] {
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            #expect(AppColorPalette.cardSurface.resolve(in: environment)
                == Color("ContentSurface").resolve(in: environment))
            #expect(AppColorPalette.panelSurface.resolve(in: environment)
                == Color("PanelSurface").resolve(in: environment))
        }
    }

    /// The top must differ visibly from the base, so glass controls stand out from the backdrop.
    /// The earlier pair differed by 1.01 (light) and 1.03 (dark) and read as one flat color. The light base
    /// darkened to #E2EBF5 for the rows (面と背景の差), which narrows the light change to 1.08 by design.
    @Test func backgroundChangesVisiblyFromTopToBase() throws {
        for (style, minimum) in [(UIUserInterfaceStyle.light, 1.07), (.dark, 1.1)] {
            #expect(
                ratio(try luminance("BackgroundTop", style: style), try luminance("BackgroundBase", style: style))
                    >= minimum)
        }
    }

    @Test func darkActionTextStaysReadableOnTheBackgroundTop() throws {
        #expect(ratio(try luminance("AccentColor", style: .dark), try luminance("BackgroundTop", style: .dark)) >= 4.5)
    }

    @Test func increasedContrastStatusSymbolsReachNonTextContrast() throws {
        for name in ["RideGreen", "VoiceAqua", "Warning", "Danger"] {
            #expect(1.05 / (try luminance(name, contrast: .high) + 0.05) >= 3)
        }
    }
}
#endif
