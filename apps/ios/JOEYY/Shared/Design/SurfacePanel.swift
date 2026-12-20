import SwiftUI

struct SurfacePanel: ViewModifier {
    func body(content: Content) -> some View {
        content.chunkySurface()
    }
}
