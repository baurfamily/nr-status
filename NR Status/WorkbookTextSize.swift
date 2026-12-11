import SwiftUI

enum WorkbookTextSize {
    static let key = "workbookTextSize"
    static let defaultSize: Double = 13
    static let minimumSize: Double = 9
    static let maximumSize: Double = 24

    static func clamped(_ size: Double) -> Double {
        min(max(size, minimumSize), maximumSize)
    }

    static func increased(_ size: Double) -> Double {
        clamped(size + 1)
    }

    static func decreased(_ size: Double) -> Double {
        clamped(size - 1)
    }
}

private struct WorkbookTextSizeEnvironmentKey: EnvironmentKey {
    static let defaultValue: CGFloat = CGFloat(WorkbookTextSize.defaultSize)
}

extension EnvironmentValues {
    var workbookTextSize: CGFloat {
        get { self[WorkbookTextSizeEnvironmentKey.self] }
        set { self[WorkbookTextSizeEnvironmentKey.self] = newValue }
    }
}
