import CoreGraphics

enum UILayout {
    enum Settings {
        static let minWidth: CGFloat = 640
        static let horizontalPadding: CGFloat = 20
        static let sectionVerticalPadding: CGFloat = 14
        // Budget for the widest accessory group and the space before it.
        static let optionAccessorySpace: CGFloat = 228
        static let optionTextWidth = minWidth - 2 * horizontalPadding - optionAccessorySpace
        static let controlSpacing: CGFloat = 8
        static let cardCornerRadius: CGFloat = 12
        static let tileCornerRadius: CGFloat = 8
        static let tileHeight: CGFloat = 32
    }

    enum Onboarding {
        static let width: CGFloat = 520
        static let padding: CGFloat = 24
        static let permissionIconWidth: CGFloat = 30
        static let permissionColumnSpacing: CGFloat = 12
        // The divider starts 2pt inside the text column.
        static let permissionDividerInset = permissionIconWidth + permissionColumnSpacing + 2
    }

    enum Pill {
        static let shadowRoom: CGFloat = 18
        static let screenInset: CGFloat = 20
    }
}
