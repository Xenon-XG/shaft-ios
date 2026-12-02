import SwiftUI
import UIKit

enum ShaftTheme {
  static let background = dynamic(light: 0xFFFFFF, dark: 0x181217)
  static let surface = dynamic(light: 0xFFFFFF, dark: 0x251D23)
  static let placeholder = dynamic(light: 0xFFF0F5, dark: 0x38232D)
  static let muted = dynamic(light: 0x735E68, dark: 0xC5AEB9)
  static let accent = dynamic(light: 0xB12663, dark: 0xFFA5C9)
  static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x371323)
  static let border = dynamic(light: 0xEAD6DF, dark: 0x4D3641)
  static let cover = dynamic(light: 0xFFE2ED, dark: 0x452235)
  static let coverInk = dynamic(light: 0x701B42, dark: 0xFFE3EF)

  static func dynamic(light: UInt32, dark: UInt32) -> Color {
    Color(uiColor: UIColor { traits in
      let hex = traits.userInterfaceStyle == .dark ? dark : light
      return UIColor(
        red: CGFloat((hex >> 16) & 255) / 255,
        green: CGFloat((hex >> 8) & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: 1)
    })
  }
}
