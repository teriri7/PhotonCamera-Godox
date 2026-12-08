import SwiftUI

@main
struct GodoxRawApp: App {
    @StateObject private var radio: GodoxLink
    @StateObject private var camera: RawCamera

    init() {
        let link = GodoxLink()
        _radio = StateObject(wrappedValue: link)
        _camera = StateObject(wrappedValue: RawCamera(radio: link))
    }

    var body: some Scene {
        WindowGroup {
            CameraScreen(camera: camera, radio: radio)
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.57, green: 0.89, blue: 0.77))
        }
    }
}
